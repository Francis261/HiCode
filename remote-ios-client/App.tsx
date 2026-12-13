import React, {useCallback, useEffect, useRef, useState} from 'react';
import {
  ActivityIndicator,
  Keyboard,
  KeyboardAvoidingView,
  Platform,
  SafeAreaView,
  StatusBar,
  StyleSheet,
  Text,
  TextInput,
  TouchableOpacity,
  View,
  useWindowDimensions,
} from 'react-native';
import {
  MediaStream,
  RTCPeerConnection,
  RTCSessionDescription,
  RTCView,
} from 'react-native-webrtc';

type SignalMessage =
  | {type: 'offer'; sdp: string}
  | {type: 'answer'; sdp: string}
  | {type: 'ice'; candidate: {candidate: string; sdpMid?: string | null; sdpMLineIndex?: number | null}}
  | {type: 'host-ready'}
  | {type: 'error'; message: string};

const ICE_SERVERS = [{urls: 'stun:stun.l.google.com:19302'}];

export default function App() {
  const {width, height} = useWindowDimensions();
  const [serverUrl, setServerUrl] = useState('wss://YOUR-SIGNALING-HOST/ws');
  const [sessionCode, setSessionCode] = useState('');
  const [viewerToken, setViewerToken] = useState('');
  const [stream, setStream] = useState<MediaStream | null>(null);
  const [status, setStatus] = useState('Not connected');
  const [connecting, setConnecting] = useState(false);
  const [showConnect, setShowConnect] = useState(true);
  const socket = useRef<WebSocket | null>(null);
  const peer = useRef<RTCPeerConnection | null>(null);
  const inputChannel = useRef<any>(null);
  const pendingIce = useRef<any[]>([]);
  const viewSize = useRef({width: 0, height: 0});

  const sendSignal = useCallback((message: object) => {
    if (socket.current?.readyState === WebSocket.OPEN) {
      socket.current.send(JSON.stringify(message));
    }
  }, []);

  const sendInput = useCallback((payload: object) => {
    const channel = inputChannel.current;
    if (channel?.readyState === 'open') {
      channel.send(JSON.stringify(payload));
    }
  }, []);

  const setupPeer = useCallback(() => {
    const pc = new RTCPeerConnection({iceServers: ICE_SERVERS});
    peer.current = pc;
    pc.ontrack = event => {
      const incoming = event.streams?.[0];
      if (incoming) {
        setStream(incoming);
        setStatus('Connected');
        setConnecting(false);
        setShowConnect(false);
      }
    };
    pc.onicecandidate = event => {
      if (event.candidate) {
        sendSignal({type: 'ice', candidate: event.candidate});
      }
    };
    pc.onconnectionstatechange = () => {
      const state = pc.connectionState;
      if (state === 'connected') {
        setStatus('Connected');
        setConnecting(false);
      } else if (state === 'failed' || state === 'disconnected' || state === 'closed') {
        setStatus(state === 'failed' ? 'Connection failed' : 'Disconnected');
      }
    };
    pc.ondatachannel = event => {
      inputChannel.current = event.channel;
      event.channel.onopen = () => setStatus('Connected · touch enabled');
      event.channel.onclose = () => { inputChannel.current = null; };
    };
    return pc;
  }, [sendSignal]);

  const handleSignal = useCallback(async (message: SignalMessage) => {
    const pc = peer.current ?? setupPeer();
    if (message.type === 'offer') {
      await pc.setRemoteDescription(new RTCSessionDescription({type: 'offer', sdp: message.sdp}));
      const answer = await pc.createAnswer();
      await pc.setLocalDescription(answer);
      sendSignal({type: 'answer', sdp: answer.sdp});
      for (const candidate of pendingIce.current) {
        await pc.addIceCandidate(candidate);
      }
      pendingIce.current = [];
    } else if (message.type === 'ice') {
      if (pc.remoteDescription) {
        await pc.addIceCandidate(message.candidate);
      } else {
        pendingIce.current.push(message.candidate);
      }
    } else if (message.type === 'host-ready') {
      setStatus('Host ready · waiting for video');
    } else if (message.type === 'error') {
      setStatus(message.message);
      setConnecting(false);
    }
  }, [sendSignal, setupPeer]);

  const disconnect = useCallback(() => {
    inputChannel.current?.close?.();
    inputChannel.current = null;
    peer.current?.close();
    peer.current = null;
    socket.current?.close();
    socket.current = null;
    setStream(null);
    setConnecting(false);
    setStatus('Disconnected');
    setShowConnect(true);
  }, []);

  const connect = useCallback(() => {
    Keyboard.dismiss();
    if (!sessionCode.trim() || !serverUrl.trim() || !viewerToken.trim()) {
      setStatus('Enter the signaling URL and session code');
      return;
    }
    disconnect();
    setConnecting(true);
    setStatus('Connecting to session…');
    try {
      const url = new URL(serverUrl.trim());
      url.searchParams.set('session', sessionCode.trim());
      url.searchParams.set('role', 'viewer');
      url.searchParams.set('token', viewerToken.trim());
      const ws = new WebSocket(url.toString());
      socket.current = ws;
      ws.onopen = () => {
        setStatus('Waiting for Mac simulator…');
        setupPeer();
      };
      ws.onmessage = event => {
        try {
          void handleSignal(JSON.parse(String(event.data)) as SignalMessage);
        } catch {
          setStatus('Invalid signaling message');
        }
      };
      ws.onerror = () => {
        setStatus('Signaling connection error');
        setConnecting(false);
      };
      ws.onclose = () => {
        if (peer.current?.connectionState !== 'connected') {
          setStatus('Signaling connection closed');
          setConnecting(false);
        }
      };
    } catch {
      setStatus('Invalid signaling URL');
      setConnecting(false);
    }
  }, [disconnect, handleSignal, serverUrl, sessionCode, setupPeer]);

  useEffect(() => disconnect, [disconnect]);

  const sendTouch = (event: any, phase: 'down' | 'move' | 'up') => {
    const {locationX, locationY} = event.nativeEvent;
    const {width: w, height: h} = viewSize.current;
    if (!w || !h) return;
    sendInput({
      type: 'touch',
      phase,
      x: Math.max(0, Math.min(1, locationX / w)),
      y: Math.max(0, Math.min(1, locationY / h)),
      // Host maps normalized coordinates to the simulator's logical display.
      display: {width: w, height: h},
    });
  };

  return (
    <SafeAreaView style={styles.root}>
      <StatusBar hidden />
      <KeyboardAvoidingView style={styles.root} behavior={Platform.OS === 'ios' ? 'padding' : undefined}>
        {stream ? (
          <View
            style={styles.phoneStage}
            onLayout={e => {
              viewSize.current = {width: e.nativeEvent.layout.width, height: e.nativeEvent.layout.height};
            }}
            onStartShouldSetResponder={() => true}
            onMoveShouldSetResponder={() => true}
            onResponderGrant={e => sendTouch(e, 'down')}
            onResponderMove={e => sendTouch(e, 'move')}
            onResponderRelease={e => sendTouch(e, 'up')}
            onResponderTerminate={e => sendTouch(e, 'up')}>
            <RTCView
              streamURL={stream.toURL()}
              style={styles.video}
              objectFit="contain"
              mirror={false}
            />
            <TouchableOpacity style={styles.exitButton} onPress={disconnect}>
              <Text style={styles.exitText}>×</Text>
            </TouchableOpacity>
          </View>
        ) : (
          <View style={styles.connectScreen}>
            <View style={styles.brandMark}><Text style={styles.brandGlyph}>⌁</Text></View>
            <Text style={styles.title}>Remote iOS</Text>
            <Text style={styles.subtitle}>Connect to an iPhone Simulator running on your Mac.</Text>
            <View style={styles.form}>
              <Text style={styles.label}>Signaling server</Text>
              <TextInput
                value={serverUrl}
                onChangeText={setServerUrl}
                autoCapitalize="none"
                keyboardType="url"
                placeholder="wss://your-server/ws"
                placeholderTextColor="#777"
                style={styles.input}
              />
              <Text style={styles.label}>Viewer access token</Text>
              <TextInput
                value={viewerToken}
                onChangeText={setViewerToken}
                autoCapitalize="none"
                autoCorrect={false}
                placeholder="Paste viewer token"
                placeholderTextColor="#777"
                style={styles.input}
              />
              <Text style={styles.label}>Session code</Text>
              <TextInput
                value={sessionCode}
                onChangeText={setSessionCode}
                autoCapitalize="none"
                placeholder="Enter session code"
                placeholderTextColor="#777"
                style={styles.input}
              />
              <TouchableOpacity style={styles.connectButton} onPress={connect} disabled={connecting}>
                {connecting ? <ActivityIndicator color="#101114" /> : <Text style={styles.connectText}>Connect to iPhone</Text>}
              </TouchableOpacity>
              <Text style={styles.status}>{status}</Text>
            </View>
            <Text style={styles.footnote}>The Mac host must be running the companion streaming agent.</Text>
          </View>
        )}
      </KeyboardAvoidingView>
    </SafeAreaView>
  );
}

const styles = StyleSheet.create({
  root: {flex: 1, backgroundColor: '#050608'},
  connectScreen: {flex: 1, justifyContent: 'center', paddingHorizontal: 28},
  brandMark: {width: 54, height: 54, borderRadius: 18, backgroundColor: '#c7f36b', alignItems: 'center', justifyContent: 'center', marginBottom: 24},
  brandGlyph: {fontSize: 34, lineHeight: 40, color: '#101114', fontWeight: '700'},
  title: {fontSize: 32, fontWeight: '700', color: '#f5f5f5', letterSpacing: -0.8},
  subtitle: {fontSize: 15, color: '#999da6', marginTop: 9, lineHeight: 22, maxWidth: 310},
  form: {marginTop: 34},
  label: {fontSize: 12, color: '#aeb2ba', fontWeight: '600', marginBottom: 9, marginTop: 16},
  input: {height: 52, borderRadius: 13, borderWidth: 1, borderColor: '#292d34', backgroundColor: '#111419', paddingHorizontal: 15, color: '#fff', fontSize: 15},
  connectButton: {height: 54, borderRadius: 14, backgroundColor: '#c7f36b', alignItems: 'center', justifyContent: 'center', marginTop: 24},
  connectText: {fontSize: 15, color: '#101114', fontWeight: '700'},
  status: {color: '#aeb2ba', fontSize: 13, marginTop: 16, textAlign: 'center'},
  footnote: {position: 'absolute', bottom: 26, alignSelf: 'center', color: '#696e78', fontSize: 11, textAlign: 'center'},
  phoneStage: {flex: 1, backgroundColor: '#000', alignItems: 'center', justifyContent: 'center'},
  video: {width: '100%', height: '100%'},
  exitButton: {position: 'absolute', top: 16, right: 16, width: 34, height: 34, borderRadius: 17, backgroundColor: 'rgba(0,0,0,0.55)', alignItems: 'center', justifyContent: 'center'},
  exitText: {fontSize: 25, color: '#fff', lineHeight: 29},
});
