import AppKit
import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit
import WebRTC

final class SimulatorHost: NSObject, SCStreamOutput, RTCPeerConnectionDelegate, RTCDataChannelDelegate {
    private let signalingURL: URL
    private let sessionID: String
    private let token: String
    private let factory: RTCPeerConnectionFactory
    private var socket: URLSessionWebSocketTask?
    private var peer: RTCPeerConnection?
    private var dataChannel: RTCDataChannel?
    private var captureStream: SCStream?
    private var videoSource: RTCVideoSource?
    private var videoCapturer: RTCVideoCapturer?
    private var videoTrack: RTCVideoTrack?
    private var simulatorFrame: CGRect = .zero
    private var lastInputTime = Date.distantPast

    init(signalingURL: URL, sessionID: String, token: String) {
        self.signalingURL = signalingURL
        self.sessionID = sessionID
        self.token = token
        RTCInitializeSSL()
        let encoder = RTCDefaultVideoEncoderFactory()
        let decoder = RTCDefaultVideoDecoderFactory()
        self.factory = RTCPeerConnectionFactory(encoderFactory: encoder, decoderFactory: decoder)
        super.init()
    }

    func start() async throws {
        try await startSimulatorCapture()
        try connectSignaling()
        print("Host ready. Keep this process running; grant Screen Recording and Accessibility permissions when macOS requests them.")
    }

    private func startSimulatorCapture() async throws {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.iphonesimulator")
        guard !apps.isEmpty else { throw HostError.simulatorNotRunning }
        let appID = apps[0].processIdentifier
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.owningApplication?.processID == appID }) else {
            throw HostError.simulatorWindowNotFound
        }
        simulatorFrame = window.frame
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        config.width = max(2, Int(window.frame.width * 2))
        config.height = max(2, Int(window.frame.height * 2))
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.queueDepth = 4
        config.showsCursor = false
        config.capturesAudio = false

        let source = factory.videoSource()
        videoSource = source
        videoCapturer = RTCVideoCapturer(delegate: source)
        let track = factory.videoTrack(with: source, trackId: "simulator-video")
        videoTrack = track

        let stream = SCStream(filter: filter, configuration: config, delegate: nil)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: DispatchQueue(label: "remote-ios.capture"))
        try await stream.startCapture()
        captureStream = stream
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer), let source = videoSource else { return }
        let buffer = RTCCVPixelBuffer(pixelBuffer: pixelBuffer)
        let timestamp = Int64(CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds * 1_000_000_000)
        let frame = RTCVideoFrame(buffer: buffer, rotation: ._0, timeStampNs: timestamp)
        source.capturer(videoCapturer!, didCapture: frame)
    }

    private func connectSignaling() throws {
        var components = URLComponents(url: signalingURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "session", value: sessionID),
            URLQueryItem(name: "role", value: "host"),
            URLQueryItem(name: "token", value: token)
        ]
        guard let url = components.url else { throw HostError.invalidSignalingURL }
        let task = URLSession.shared.webSocketTask(with: url)
        socket = task
        task.resume()
        receiveNextMessage()
    }

    private func receiveNextMessage() {
        socket?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(.string(let text)):
                self.handleSignal(text)
            case .success(.data(let data)):
                if let text = String(data: data, encoding: .utf8) { self.handleSignal(text) }
            case .failure(let error):
                print("Signaling connection closed: \(error)")
                return
            @unknown default:
                break
            }
            self.receiveNextMessage()
        }
    }

    private func handleSignal(_ text: String) {
        guard let data = text.data(using: .utf8),
              let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = message["type"] as? String else { return }
        switch type {
        case "peer-joined":
            createPeerAndOffer()
        case "answer":
            guard let sdp = message["sdp"] as? String else { return }
            let description = RTCSessionDescription(type: .answer, sdp: sdp)
            peer?.setRemoteDescription(description) { error in
                if let error { print("Set remote answer failed: \(error)") }
            }
        case "ice":
            guard let raw = message["candidate"] as? [String: Any],
                  let candidate = raw["candidate"] as? String else { return }
            let mid = raw["sdpMid"] as? String
            let line = (raw["sdpMLineIndex"] as? NSNumber)?.int32Value ?? 0
            peer?.add(RTCIceCandidate(sdp: candidate, sdpMLineIndex: line, sdpMid: mid))
        case "peer-left":
            peer?.close()
            peer = nil
            dataChannel = nil
        default:
            break
        }
    }

    private func createPeerAndOffer() {
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.iceServers = [RTCIceServer(urlStrings: ["stun:stun.l.google.com:19302"])]
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let connection = factory.peerConnection(with: config, constraints: constraints, delegate: self) else {
            print("Could not create WebRTC peer connection"); return
        }
        peer = connection
        if let track = videoTrack {
            connection.add(track, streamIds: ["simulator-stream"])
        }
        let channelConfig = RTCDataChannelConfiguration()
        channelConfig.isOrdered = true
        if let channel = connection.dataChannel(forLabel: "simulator-input", configuration: channelConfig) {
            dataChannel = channel
            channel.delegate = self
        }
        connection.offer(for: constraints) { [weak self] offer, error in
            guard let self, let offer, error == nil else {
                print("Offer creation failed: \(String(describing: error))"); return
            }
            connection.setLocalDescription(offer) { setError in
                if let setError { print("Set local offer failed: \(setError)"); return }
                self.send(["type": "offer", "sdp": offer.sdp])
            }
        }
    }

    private func send(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return }
        socket?.send(.string(text)) { error in if let error { print("Signaling send failed: \(error)") } }
    }

    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        guard buffer.isBinary == false,
              let object = (try? JSONSerialization.jsonObject(with: buffer.data)) as? [String: Any],
              object["type"] as? String == "touch",
              let phase = object["phase"] as? String,
              let x = object["x"] as? Double,
              let y = object["y"] as? Double,
              (0...1).contains(x), (0...1).contains(y) else { return }
        // Bound injected input to 90 events/second per host.
        let now = Date()
        guard now.timeIntervalSince(lastInputTime) >= 1.0 / 90.0 else { return }
        lastInputTime = now
        injectPointer(phase: phase, x: x, y: y)
    }

    private func injectPointer(phase: String, x: Double, y: Double) {
        let point = CGPoint(x: simulatorFrame.minX + simulatorFrame.width * x,
                            y: simulatorFrame.minY + simulatorFrame.height * y)
        let type: CGEventType
        let button: CGMouseButton
        switch phase {
        case "down": type = .leftMouseDown; button = .left
        case "up": type = .leftMouseUp; button = .left
        case "move": type = .leftMouseDragged; button = .left
        default: return
        }
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button) else { return }
        event.post(tap: .cghidEventTap)
    }

    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        print("Input data channel: \(dataChannel.readyState.rawValue)")
    }

    // RTCPeerConnectionDelegate
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) { print("ICE: \(newState.rawValue)") }
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        let mid: Any = candidate.sdpMid as Any? ?? NSNull()
        send(["type":"ice", "candidate":["candidate":candidate.sdp, "sdpMid":mid, "sdpMLineIndex":candidate.sdpMLineIndex]])
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {
        dataChannel.delegate = self
        self.dataChannel = dataChannel
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCPeerConnectionState) { print("Peer: \(stateChanged.rawValue)") }
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCPeerConnectionState, sdp: String?) {}
}

enum HostError: Error {
    case simulatorNotRunning, simulatorWindowNotFound, invalidSignalingURL
}

@main
struct RemoteIOSHostMain {
    static func main() async {
        let env = ProcessInfo.processInfo.environment
        guard let urlString = env["REMOTE_IOS_SIGNALING_URL"], let url = URL(string: urlString),
              let session = env["REMOTE_IOS_SESSION"], let token = env["REMOTE_IOS_HOST_TOKEN"] else {
            fputs("Set REMOTE_IOS_SIGNALING_URL, REMOTE_IOS_SESSION and REMOTE_IOS_HOST_TOKEN.\n", stderr)
            exit(2)
        }
        do {
            let host = SimulatorHost(signalingURL: url, sessionID: session, token: token)
            try await host.start()
            RunLoop.main.run()
        } catch {
            fputs("Remote iOS host failed: \(error)\n", stderr)
            exit(1)
        }
    }
}
