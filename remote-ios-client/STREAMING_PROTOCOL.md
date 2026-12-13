# Remote iOS streaming protocol

## Topology

Android React Native viewer <-> WebRTC peer connection <-> macOS simulator host.

A small authenticated WebSocket service exchanges SDP and ICE. Video and input travel peer-to-peer over WebRTC where possible; TURN is required for restrictive NAT/firewall cases.

## Signaling messages

Viewer connects to `wss://<signaling-host>/ws?session=<session-id>&role=viewer&token=<short-lived-token>`.

Host connects with `role=host`. Only one authorized host owns a session. The signaling broker forwards:
- `offer`
- `answer`
- `ice`

Messages must be size-limited, schema-validated and authorized against the session. Reject duplicate hosts and unknown sessions.

## WebRTC

- Host publishes one video track containing only the simulator content.
- Host creates a reliable ordered DataChannel named `simulator-input`.
- Viewer answers the host offer and receives the video track.
- Use STUN for discovery and TURN/TLS as fallback.
- Prefer H.264 where hardware encoder support is available; negotiate a supported codec rather than assuming one.

## Input messages

Coordinates are normalized relative to the rendered phone viewport:
```json
{"type":"touch","phase":"down","x":0.25,"y":0.6}
{"type":"touch","phase":"move","x":0.27,"y":0.62}
{"type":"touch","phase":"up","x":0.27,"y":0.62}
```

The host maps normalized coordinates to the simulator's logical display bounds, accounting for aspect-fit letterboxing, rotation and safe areas. The host must reject out-of-range coordinates and rate-limit input events.

## Security

- Require a short-lived signed join token; do not rely on an unguessable session code alone.
- Never expose the VNC port directly.
- Bind a host identity to each session and allow only authorized viewers.
- Expire sessions and tokens; revoke on workflow cancellation.
- Rate-limit signaling and input messages.
- Use WSS, WebRTC DTLS-SRTP, and TURN credentials with short lifetimes.
- Public simulator access should be treated as remote control of a computer.
