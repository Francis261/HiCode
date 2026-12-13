# Remote iOS — React Native Android client

A full-screen Android client for remotely viewing and interacting with an iOS Simulator hosted on macOS.

## Current implementation

- React Native Android client scaffold.
- WebRTC remote video rendering via `react-native-webrtc`.
- WebSocket signaling client (offer, answer, ICE) with a required session-scoped viewer token.
- WebRTC DataChannel receiver for touch events.
- Normalized touch coordinates (0..1) sent to the host.
- Full-screen viewer UI without desktop/VNC chrome.

## Important: this is the Android viewer foundation, not a complete working streaming service yet

The client expects a companion macOS host agent and a signaling service. Neither is provided by the existing noVNC workflow. The host agent must:
1. Capture only the iOS Simulator display/window using ScreenCaptureKit.
2. Encode and publish that capture as a WebRTC video track.
3. Create a WebRTC DataChannel named `simulator-input`.
4. Receive JSON touch messages and translate them into simulator input.
5. Register with the signaling server using the same session code.

Enter the signaling service WebSocket URL, session ID and the session's `viewer_token` in the Android connection screen. The client appends `session`, `role=viewer` and `token` query parameters. The signaling WebSocket protocol expected by this client is:
- Connect: `/ws?session=<code>&role=viewer`
- Host -> viewer: `{"type":"offer","sdp":"..."}`
- Viewer -> host: `{"type":"answer","sdp":"..."}`
- Either peer -> other: `{"type":"ice","candidate":{...}}`
- Optional host status: `{"type":"host-ready"}` or `{"type":"error","message":"..."}`

Touch DataChannel payload:
```json
{"type":"touch","phase":"down|move|up","x":0.5,"y":0.5,"display":{"width":390,"height":844}}
```

The host must apply authentication and session authorization before exposing a simulator. Do not deploy an unauthenticated signaling endpoint for public use.

## Android development

This uses React Native CLI with a native WebRTC dependency. It is not an Expo Go app; use a native Android build.

Requirements:
- Node.js 18+
- JDK 17
- Android SDK / Android Studio command-line tools
- Android device or emulator

Install and run:
```bash
cd remote-ios-client
npm install
npx react-native doctor
npm run android
```

Build a debug APK:
```bash
cd android
./gradlew assembleDebug
```

The generated APK is at `android/app/build/outputs/apk/debug/app-debug.apk`.

## Next milestone

Implement and integrate:
- Go WebSocket signaling broker with session ownership and short-lived join tokens.
- macOS Swift host agent using ScreenCaptureKit and WebRTC native SDK.
- Simulator-specific input injection and permission checks.
- TURN server for networks where direct peer-to-peer connectivity fails.
- Session lifecycle, reconnection, quality adaptation, and secure access controls.
