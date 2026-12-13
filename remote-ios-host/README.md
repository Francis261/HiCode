# Remote iOS macOS host agent

This companion agent captures the **iOS Simulator window only** with ScreenCaptureKit, publishes it as a WebRTC video track and accepts normalized touch/pointer events over a WebRTC DataChannel.

## Requirements

- macOS 13+ (ScreenCaptureKit)
- Xcode command line tools
- CocoaPods
- An already booted iOS Simulator with its Simulator window open
- A running Remote iOS signaling service
- Screen Recording and Accessibility permission for the host executable/Terminal

## Dependency setup

GoogleWebRTC is installed with CocoaPods:

```bash
sudo gem install cocoapods
cd remote-ios-host
pod install
```

The GoogleWebRTC pod provides the `WebRTC` framework. Create/open a macOS command-line target named `RemoteIOSHost` in Xcode, add `Sources/main.swift`, set macOS deployment target to 13.0, and link the generated Pods xcconfig/frameworks. Alternatively generate a project using your preferred Xcode project generator.

## Start a session

Start the Go signaling service and create a session using its admin API. Then run the host with:

```bash
export REMOTE_IOS_SIGNALING_URL=wss://your-signaling.example/ws
export REMOTE_IOS_SESSION='<session from API>'
export REMOTE_IOS_HOST_TOKEN='<host_token from API>'
swift Sources/main.swift
```

The app selects the on-screen window owned by `com.apple.iphonesimulator`; it does not capture the full desktop. ScreenCaptureKit prompts for Screen Recording permission. Pointer injection requires Accessibility permission. The host maps normalized viewer coordinates to the Simulator window and posts mouse events.

## Current limitations

- macOS Simulator interaction is mouse/pointer emulation, not a physical iPhone digitizer. Multi-touch gestures, native iOS keyboard semantics, hardware buttons, camera, microphone, and sensors are not implemented.
- The simulator window must remain on-screen and not be minimized.
- This initial host uses a STUN server only. Add TURN credentials to the WebRTC configuration for carrier NATs and restrictive networks.
- Review the GoogleWebRTC pod's current compatibility with your runner's Xcode/macOS version before production use.
- The macOS host is a privileged remote-control process. Run only with session-scoped short-lived tokens, isolate it to a disposable runner, and stop it when the workflow ends.
