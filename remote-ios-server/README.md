# Remote iOS signaling service

Authenticated WebSocket signaling broker for the Remote iOS React Native client and macOS host agent.

## Run locally

```bash
export REMOTE_IOS_TOKEN_SECRET="$(openssl rand -hex 32)"
export REMOTE_IOS_ADMIN_TOKEN="$(openssl rand -hex 32)"
go mod tidy
go run ./cmd/signaling
```

Create a session using the admin token:

```bash
curl -X POST http://localhost:8788/v1/sessions \
  -H "Authorization: Bearer $REMOTE_IOS_ADMIN_TOKEN"
```

Response includes session ID, host token and viewer token. Pass the host token to the Mac agent and viewer token to the Android app. Tokens expire; sessions are in-memory and are lost when the service restarts.

## WebSocket

`/ws?session=<id>&role=host|viewer&token=<signed-token>`

Only one host and one viewer may connect to a session. Tokens are HMAC-SHA256 signed, scoped to one session and role, and expire. The broker forwards only offer, answer, ICE and status messages.

## Production requirements

- Put behind HTTPS/WSS reverse proxy.
- Store sessions in Redis for multiple replicas and restart recovery.
- Add persistent admin authentication, rate limits, audit logs and abuse controls.
- Add TURN (coturn) with short-lived credentials. STUN alone will not work on every mobile carrier/NAT.
- Add per-user quotas and workflow lifecycle callbacks.
- Configure explicit allowed origins if browser clients are added. Native clients don't send browser Origin headers.
- Do not expose this service without TLS and admin token secrets.
