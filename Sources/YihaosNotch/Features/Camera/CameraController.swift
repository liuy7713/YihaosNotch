import AppKit
import AVFoundation

/// What setting up the camera needs from AVFoundation, so the decisions in
/// `CaptureSetup` can be tested with a fake.
protocol CaptureBackend: AnyObject {
    var isRunning: Bool { get }
    /// The attached camera is still there: not unplugged, nor behind a closed lid.
    var cameraIsPresent: Bool { get }
    /// Takes a camera that's gone out of the session, so another can be attached.
    func detachCamera()
    /// Finds the camera and adds it to the session. False when there's no camera or
    /// the session refused it (nothing is attached then).
    func attachCamera() -> Bool
    func startRunning()
}

/// Attaches the camera once it has worked, and retries on the next start when it
/// didn't: a refusal (the camera briefly held elsewhere, say) mustn't stick for the
/// rest of the process. A webcam can also be unplugged and another take its place.
/// Capture only starts with a camera attached.
struct CaptureSetup {
    private(set) var configured = false

    /// Returns whether the session is running.
    mutating func start(_ backend: some CaptureBackend) -> Bool {
        if configured, !backend.cameraIsPresent {
            backend.detachCamera()
            configured = false
        }
        if !configured {
            guard backend.attachCamera() else { return false }
            configured = true
        }
        if !backend.isRunning { backend.startRunning() }
        return backend.isRunning
    }
}

/// Tells when any of the mirror's cameras is suspended (the lid closing on it) or comes
/// back. All of them, not just the one in use: a suspended camera can't be used, and
/// coming back is the only thing it may ever say.
@MainActor
final class SuspensionWatch {
    private var observations: [NSKeyValueObservation] = []

    func watch<Camera: NSObject>(_ cameras: [Camera], _ isSuspended: KeyPath<Camera, Bool>,
                                 onChange: @escaping @MainActor @Sendable () -> Void) {
        observations = cameras.map { camera in
            camera.observe(isSuspended, options: [.new]) { _, _ in
                Task { @MainActor in onChange() }
            }
        }
    }

    func stop() { observations = [] }
}

/// Wraps the capture session. All session work happens on a private serial queue,
/// as AVFoundation requires.
final class CaptureSession: @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "com.yihao.YihaosNotch.camera")
    private lazy var backend = LiveCaptureBackend(session: session)
    private var setup = CaptureSetup()

    /// Starts the session and reports on the main actor whether it's running (it may
    /// not be: no camera, or one held exclusively by another app), and whether the
    /// camera's format can do Center Stage.
    func start(completion: @escaping @MainActor @Sendable (_ running: Bool, _ centerStageSupported: Bool) -> Void) {
        queue.async { [self] in
            let running = setup.start(backend)
            let supported = backend.device?.activeFormat.isCenterStageSupported ?? false
            Task { @MainActor in completion(running, supported) }
        }
    }

    func stop() {
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
        }
    }
}

private final class LiveCaptureBackend: CaptureBackend {
    let session: AVCaptureSession
    private(set) var device: AVCaptureDevice?

    init(session: AVCaptureSession) { self.session = session }

    var isRunning: Bool { session.isRunning }

    func startRunning() { session.startRunning() }

    var cameraIsPresent: Bool { device.map(Self.isUsable) ?? false }

    func detachCamera() {
        session.beginConfiguration()
        session.inputs.forEach(session.removeInput)
        session.commitConfiguration()
        device = nil
    }

    /// The built-in camera, or a webcam. Not an iPhone nearby (Continuity Camera): a look
    /// in the mirror shouldn't wake up someone's phone. Looking needs no permission.
    static func findCamera() -> AVCaptureDevice? {
        findCameras().first
    }

    private static func findCameras() -> [AVCaptureDevice] { allCameras().filter(isUsable) }

    /// Those that can't be used just now too.
    static func allCameras() -> [AVCaptureDevice] {
        [AVCaptureDevice.DeviceType.builtInWideAngleCamera, .external].flatMap { type in
            AVCaptureDevice.DiscoverySession(
                deviceTypes: [type], mediaType: .video, position: .unspecified
            ).devices.filter { !$0.isContinuityCamera }
        }
    }

    /// Suspended is a built-in camera behind a closed lid.
    private static func isUsable(_ device: AVCaptureDevice) -> Bool {
        device.isConnected && !device.isSuspended
    }

    func attachCamera() -> Bool {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        for device in Self.findCameras() {
            guard let input = try? AVCaptureDeviceInput(device: device) else { continue }
            // 720p is plenty for a mirror a few hundred points wide, and lighter than
            // `.high`, which every camera has. Asked of the camera: an empty session says
            // yes to anything, and then won't take a webcam that can't.
            session.sessionPreset = device.supportsSessionPreset(.hd1280x720) ? .hd1280x720 : .high
            guard session.canAddInput(input) else { continue }
            session.addInput(input)
            self.device = device
            return true
        }
        return false
    }
}

/// The camera only runs while the mirror is on screen.
@MainActor
@Observable
final class CameraController {
    enum Access { case notDetermined, granted, denied }

    private(set) var access: Access = CameraController.currentAccess()
    /// True once the session is actually running, so the picture can fade in rather
    /// than showing black while the camera warms up.
    private(set) var isLive = false
    /// The camera couldn't be started (missing, or in use elsewhere), so the mirror
    /// says so instead of waiting on a placeholder.
    private(set) var isUnavailable = false
    /// This Mac has no camera now: a desktop without a webcam, or the lid is closed.
    private(set) var isMissing = false
    /// The camera can do Center Stage (follow and frame you as you move), as the
    /// built-in 12 MP Center Stage cameras can.
    private(set) var supportsCenterStage = false
    /// Center Stage is switched on for this app: the user's choice, which Control
    /// Center's Video Effects can change too. (Whether it's framing at this moment
    /// depends on the camera's current format, so it isn't what's shown or saved.)
    private(set) var isCenterStageEnabled = AppSettings.shared.cameraCenterStage
    @ObservationIgnored private let centerStageWatcher = CenterStageWatcher()
    @ObservationIgnored let capture = CaptureSession()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private let suspension = SuspensionWatch()

    init() {
        for (name, live) in [(AVCaptureSession.didStartRunningNotification, true),
                             (AVCaptureSession.didStopRunningNotification, false)] {
            observers.append(NotificationCenter.default.addObserver(
                forName: name, object: capture.session, queue: .main
            ) { _ in
                MainActor.assumeIsolated { self.isLive = live }
            })
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification, object: capture.session, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                self.isLive = false
                self.isUnavailable = true
            }
        })
        // A webcam plugged in or pulled out while the mirror is open, or the lid opened.
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification,
                     NSApplication.didChangeScreenParametersNotification] {
            observers.append(NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    if self.wantsRunning { self.activate() }
                }
            })
        }
    }
    /// True while the mirror is on screen. The permission prompt can outlive the
    /// mirror (the notch closes while you click Allow), so the camera starts only if
    /// the mirror is still showing once access is granted.
    @ObservationIgnored private var wantsRunning = false

    func activate() {
        wantsRunning = true
        // Re-read each time, so access granted later in System Settings is picked up.
        access = Self.currentAccess()
        isUnavailable = false
        // Asking for permission to use a camera that isn't there would make no sense.
        // Watched before looking, so a change in between isn't missed.
        suspension.watch(LiveCaptureBackend.allCameras(), \.isSuspended) { [weak self] in
            if self?.wantsRunning == true { self?.activate() }
        }
        isMissing = Self.findCamera() == nil
        guard !isMissing else {
            capture.stop()
            return
        }
        switch access {
        case .granted:
            startCapture()
        case .notDetermined:
            Task {
                let granted = await AVCaptureDevice.requestAccess(for: .video)
                access = granted ? .granted : .denied
                if granted, wantsRunning { startCapture() }
            }
        case .denied:
            break
        }
    }

    /// A camera the mirror could use now, if there is one.
    static func findCamera() -> AVCaptureDevice? { LiveCaptureBackend.findCamera() }

    private func startCapture() {
        // Before the camera starts, so the first frame is already framed rather than
        // zooming in a moment after the mirror appears. Harmless on cameras without it.
        applyCenterStage()
        capture.start { running, centerStageSupported in
            guard self.wantsRunning else { return }
            self.isUnavailable = !running
            self.supportsCenterStage = centerStageSupported
        }
    }

    // MARK: Center Stage

    /// Turns Center Stage on or off for this app and remembers the choice. It's the
    /// same switch as Video Effects in Control Center ("cooperative" control), so the
    /// two stay in step.
    func setCenterStage(_ enabled: Bool) {
        AppSettings.shared.cameraCenterStage = enabled
        applyCenterStage()
    }

    private func applyCenterStage() {
        AVCaptureDevice.centerStageControlMode = .cooperative
        AVCaptureDevice.isCenterStageEnabled = AppSettings.shared.cameraCenterStage
        isCenterStageEnabled = AVCaptureDevice.isCenterStageEnabled
        // Control Center can switch it while the mirror is open; that's the user's
        // choice too, so it's followed and remembered.
        centerStageWatcher.onChange = { [weak self] enabled in
            guard let self else { return }
            isCenterStageEnabled = enabled
            AppSettings.shared.cameraCenterStage = enabled
        }
    }

    func deactivate() {
        wantsRunning = false
        suspension.stop()
        capture.stop()
    }

    func openPrivacySettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!
        NSWorkspace.shared.open(url)
    }

    private static func currentAccess() -> Access {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: .granted
        case .notDetermined: .notDetermined
        default: .denied
        }
    }
}

/// Observes the class-level `AVCaptureDevice.isCenterStageEnabled` (key
/// "centerStageEnabled"), which Control Center writes in cooperative mode. Swift's
/// block-based KVO only works on instances, so this is the classic kind. `onChange`
/// is only set and called on the main thread.
private final class CenterStageWatcher: NSObject, @unchecked Sendable {
    var onChange: (@MainActor (Bool) -> Void)?
    private let target = AVCaptureDevice.self as AnyObject as! NSObject

    override init() {
        super.init()
        target.addObserver(self, forKeyPath: "centerStageEnabled", options: [.new], context: nil)
    }

    deinit {
        target.removeObserver(self, forKeyPath: "centerStageEnabled")
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                               change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        let enabled = change?[.newKey] as? Bool ?? AVCaptureDevice.isCenterStageEnabled
        // In order, and only when the value differs from what's shown.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.onChange?(enabled) }
        }
    }
}
