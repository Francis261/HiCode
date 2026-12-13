package main

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"log"
	"net/http"
	"os"
	"strings"
	"sync"
	"time"

	"github.com/gorilla/websocket"
)

type claims struct {
	Session string `json:"sid"`
	Role    string `json:"role"`
	Expires int64  `json:"exp"`
}

type session struct {
	mu    sync.Mutex
	host  *websocket.Conn
	viewer *websocket.Conn
	created time.Time
}

type broker struct {
	mu sync.Mutex
	sessions map[string]*session
	secret []byte
	upgrader websocket.Upgrader
}

func main() {
	secret := os.Getenv("REMOTE_IOS_TOKEN_SECRET")
	if len(secret) < 32 {
		log.Fatal("REMOTE_IOS_TOKEN_SECRET must contain at least 32 characters")
	}
	b := &broker{
		sessions: make(map[string]*session),
		secret: []byte(secret),
		upgrader: websocket.Upgrader{
			ReadBufferSize: 4096, WriteBufferSize: 4096,
			CheckOrigin: func(r *http.Request) bool { return true },
		},
	}
	http.HandleFunc("/healthz", func(w http.ResponseWriter, _ *http.Request) { w.Write([]byte("ok")) })
	http.HandleFunc("/v1/sessions", b.createSession)
	http.HandleFunc("/ws", b.websocket)
	go b.reap()
	addr := os.Getenv("LISTEN_ADDR")
	if addr == "" { addr = ":8788" }
	log.Printf("Remote iOS signaling listening on %s", addr)
	log.Fatal(http.ListenAndServe(addr, securityHeaders(http.DefaultServeMux)))
}

func securityHeaders(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Cache-Control", "no-store")
		next.ServeHTTP(w, r)
	})
}

func randomID(n int) (string, error) {
	buf := make([]byte, n)
	if _, err := rand.Read(buf); err != nil { return "", err }
	return hex.EncodeToString(buf), nil
}

func (b *broker) sign(c claims) (string, error) {
	raw, err := json.Marshal(c); if err != nil { return "", err }
	body := base64.RawURLEncoding.EncodeToString(raw)
	mac := hmac.New(sha256.New, b.secret); mac.Write([]byte(body))
	return body + "." + base64.RawURLEncoding.EncodeToString(mac.Sum(nil)), nil
}

func (b *broker) verify(token string) (claims, error) {
	var c claims
	parts := strings.Split(token, ".")
	if len(parts) != 2 { return c, errors.New("invalid token") }
	mac := hmac.New(sha256.New, b.secret); mac.Write([]byte(parts[0]))
	sig, err := base64.RawURLEncoding.DecodeString(parts[1]); if err != nil || !hmac.Equal(sig, mac.Sum(nil)) { return c, errors.New("invalid token signature") }
	raw, err := base64.RawURLEncoding.DecodeString(parts[0]); if err != nil { return c, errors.New("invalid token") }
	if err := json.Unmarshal(raw, &c); err != nil { return c, err }
	if c.Session == "" || (c.Role != "host" && c.Role != "viewer") || c.Expires < time.Now().Unix() { return c, errors.New("expired or invalid token") }
	return c, nil
}

func (b *broker) createSession(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost { http.Error(w, "method not allowed", 405); return }
	// Session creation is protected by a deployment-specific bootstrap secret.
	if r.Header.Get("Authorization") != "Bearer " + os.Getenv("REMOTE_IOS_ADMIN_TOKEN") || os.Getenv("REMOTE_IOS_ADMIN_TOKEN") == "" {
		http.Error(w, "unauthorized", 401); return
	}
	id, err := randomID(16); if err != nil { http.Error(w, "internal error", 500); return }
	host, err := b.sign(claims{Session:id, Role:"host", Expires:time.Now().Add(45*time.Minute).Unix()}); if err != nil { http.Error(w, "internal error", 500); return }
	viewer, err := b.sign(claims{Session:id, Role:"viewer", Expires:time.Now().Add(30*time.Minute).Unix()}); if err != nil { http.Error(w, "internal error", 500); return }
	b.mu.Lock(); b.sessions[id] = &session{created:time.Now()}; b.mu.Unlock()
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(map[string]any{"session":id, "host_token":host, "viewer_token":viewer, "expires_in":1800})
}

func (b *broker) websocket(w http.ResponseWriter, r *http.Request) {
	token := r.URL.Query().Get("token")
	c, err := b.verify(token)
	if err != nil { http.Error(w, "unauthorized", 401); return }
	if r.URL.Query().Get("session") != c.Session || r.URL.Query().Get("role") != c.Role { http.Error(w, "token scope mismatch", 403); return }
	b.mu.Lock(); s := b.sessions[c.Session]; b.mu.Unlock()
	if s == nil { http.Error(w, "unknown session", 404); return }
	conn, err := b.upgrader.Upgrade(w, r, nil); if err != nil { return }
	s.mu.Lock()
	if c.Role == "host" {
		if s.host != nil { s.mu.Unlock(); conn.Close(); return }
		s.host = conn
	} else {
		if s.viewer != nil { s.mu.Unlock(); conn.Close(); return }
		s.viewer = conn
	}
	other := s.viewer; if c.Role == "viewer" { other = s.host }
	s.mu.Unlock()
	if other != nil { sendJSON(other, map[string]string{"type":"peer-joined", "role":c.Role}) }
	defer func() {
		s.mu.Lock()
		if c.Role == "host" && s.host == conn { s.host = nil }
		if c.Role == "viewer" && s.viewer == conn { s.viewer = nil }
		other := s.viewer; if c.Role == "viewer" { other = s.host }
		s.mu.Unlock()
		if other != nil { sendJSON(other, map[string]string{"type":"peer-left", "role":c.Role}) }
		conn.Close()
	}()
	conn.SetReadLimit(1 << 20)
	conn.SetReadDeadline(time.Now().Add(60*time.Second))
	conn.SetPongHandler(func(string) error { conn.SetReadDeadline(time.Now().Add(60*time.Second)); return nil })
	for {
		_, data, err := conn.ReadMessage(); if err != nil { break }
		if len(data) > 1<<20 { break }
		var msg map[string]json.RawMessage
		if json.Unmarshal(data, &msg) != nil { continue }
		var typ string; _ = json.Unmarshal(msg["type"], &typ)
		if typ != "offer" && typ != "answer" && typ != "ice" && typ != "host-ready" && typ != "error" { continue }
		s.mu.Lock()
		target := s.viewer; if c.Role == "viewer" { target = s.host }
		s.mu.Unlock()
		if target != nil { if err := target.WriteMessage(websocket.TextMessage, data); err != nil { break } }
	}
}

func sendJSON(c *websocket.Conn, v any) {
	c.SetWriteDeadline(time.Now().Add(5*time.Second)); _ = c.WriteJSON(v)
}

func (b *broker) reap() {
	t := time.NewTicker(time.Minute); defer t.Stop()
	for range t.C {
		b.mu.Lock()
		for id, s := range b.sessions {
			s.mu.Lock(); empty := s.host == nil && s.viewer == nil; old := time.Since(s.created) > 45*time.Minute; s.mu.Unlock()
			if empty && old { delete(b.sessions, id) }
		}
		b.mu.Unlock()
	}
}
