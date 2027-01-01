@preconcurrency import AVFoundation
import Observation

/// Live input levels from the receiver's own USB audio interface, so you can see your voice
/// coming in. Audio is only measured, never recorded or sent anywhere, and only while running.
@MainActor
@Observable
final class InputLevelMeter {
    /// Whether the user has turned voice levels on.
    nonisolated static let storageKey = "showVoiceLevels"

    enum Access: Equatable {
        case notAsked, granted, denied
    }

    /// Lit segments in the menu bar's small meter when it's full.
    nonisolated static let segmentCount = 8

    /// 0…1 per audio channel. Empty while not running.
    private(set) var levels: [Float] = [] {
        didSet {
            let lit = levels.map { Int(($0 * Float(Self.segmentCount)).rounded()) }
            if lit != segments { segments = lit }
        }
    }
    /// `levels` as lit segments per audio channel. It only changes when the menu bar's meter would
    /// look different, so the menu bar isn't redrawn for nothing.
    private(set) var segments: [Int] = []
    /// Set when the receiver's audio input couldn't be found or opened.
    private(set) var problem: String?
    private(set) var access = InputLevelMeter.currentAccess

    private var capture: Capture?
    private var isStarting = false
    /// How many views are measuring: the window, the menu bar, or both.
    private var users = 0

    #if DEBUG
    /// Debug snapshots only: fixed levels and access, instead of real audio.
    var debugLevels: [Float]? {
        didSet {
            levels = debugLevels ?? []
            access = .granted
        }
    }
    #endif

    private static var currentAccess: Access {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .granted
        case .notDetermined: return .notAsked
        default: return .denied
        }
    }

    /// Picks up a change made in System Settings.
    func refreshAccess() {
        #if DEBUG
        if debugLevels != nil { return }
        #endif
        access = Self.currentAccess
    }

    /// Measures the audio input that belongs to the receiver with this USB ID ("3547:0407") until
    /// the task is cancelled, asking for microphone access first if needed. The input is shared, and
    /// closes when the last one measuring stops.
    func measure(usbID: String, every interval: Duration) async {
        #if DEBUG
        if debugLevels != nil { return }
        #endif
        users += 1
        defer {
            users -= 1
            if users == 0 { stop() }
        }
        if access == .notAsked {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
            refreshAccess()
        }
        while !Task.isCancelled, access == .granted {
            // Sleep and replugging end a capture, so a dead one is replaced.
            if let capture, !capture.isAlive { stop() }
            if capture == nil { await start(usbID: usbID) }
            if let capture { levels = capture.channelPowers().map(Self.normalized) }
            try? await Task.sleep(for: capture == nil ? .seconds(2) : interval)
        }
    }

    private func start(usbID: String) async {
        guard !isStarting else { return }
        guard let device = Self.audioDevice(usbID: usbID) else {
            problem = "The receiver's audio input isn't available"
            return
        }
        isStarting = true
        defer { isStarting = false }
        let capture = Capture(device: device)
        do {
            try await capture.start()
            // Everyone may have stopped measuring while the input was opening.
            guard users > 0 else { return capture.stop() }
            self.capture = capture
            problem = nil
        } catch {
            problem = "Couldn't read the receiver's audio: \(error.localizedDescription)"
        }
    }

    private func stop() {
        capture?.stop()
        capture = nil
        levels = []
        problem = nil
    }

    /// The receiver's audio device. macOS reports USB audio model IDs as "<name>:<vid>:<pid>".
    nonisolated static func audioDevice(usbID: String) -> AVCaptureDevice? {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
            .devices
            .first { $0.modelID.lowercased().hasSuffix(":" + usbID.lowercased()) }
    }

    /// Maps decibels (-60…0 dBFS) to 0…1, the range speech moves through.
    nonisolated static func normalized(_ decibels: Float) -> Float {
        guard decibels.isFinite else { return 0 }
        return min(max((decibels + 60) / 60, 0), 1)
    }
}

/// An AVCaptureSession that only measures levels. Lives off the main actor because starting and
/// stopping a session blocks.
private final class Capture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let output = AVCaptureAudioDataOutput()
    private let queue = DispatchQueue(label: "com.ubiqapps.larkbar.levels")
    private let device: AVCaptureDevice

    init(device: AVCaptureDevice) {
        self.device = device
    }

    func start() async throws {
        let input = try AVCaptureDeviceInput(device: device)
        session.beginConfiguration()
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            throw CocoaError(.featureUnsupported)
        }
        session.addInput(input)
        // The samples themselves are dropped; the connection's channel meters do the measuring.
        output.setSampleBufferDelegate(self, queue: queue)
        session.addOutput(output)
        session.commitConfiguration()
        await withCheckedContinuation { continuation in
            queue.async {
                self.session.startRunning()
                continuation.resume()
            }
        }
    }

    func stop() {
        queue.async { self.session.stopRunning() }
    }

    /// False once the receiver is unplugged or the session has stopped by itself.
    var isAlive: Bool { device.isConnected && session.isRunning }

    /// Average power per channel, in dBFS.
    func channelPowers() -> [Float] {
        output.connections.first?.audioChannels.map(\.averagePowerLevel) ?? []
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {}
}
