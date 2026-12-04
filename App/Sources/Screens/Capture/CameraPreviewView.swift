import AVFoundation
import Observation
import os
import SwiftUI
import UIKit
import NomNomDesignSystem

// MARK: - Camera Capture Controller

/// Hardware-aware camera capture controller wrapping `AVCaptureSession` and `AVCapturePhotoOutput`
/// on physical devices, with a lazy Simulator preview fallback strictly in the iOS Simulator.
@Observable
@MainActor
public final class CameraCaptureController {
    public private(set) var isSimulatorFallback: Bool
    public private(set) var isCameraAvailable: Bool
    public private(set) var authorizationStatus: AVAuthorizationStatus
    public private(set) var isSessionRunning: Bool = false
    public private(set) var isSessionInterrupted: Bool = false
    public private(set) var interruptionMessage: String?
    public var isFlashEnabled: Bool = false

    #if targetEnvironment(simulator)
    private var cachedSimulatorSampleJPEG: Data?

    public var simulatorSampleJPEG: Data {
        if let cached = cachedSimulatorSampleJPEG {
            return cached
        }
        let generated = AppPhotoStorage.makeSimulatorSamplePlateJPEG()
        cachedSimulatorSampleJPEG = generated
        return generated
    }
    #endif

    private let engine: CameraSessionEngine
    private let observerLock = OSAllocatedUnfairLock<SessionObserverBox>(uncheckedState: SessionObserverBox())

    public var previewSession: AVCaptureSession {
        engine.session
    }

    public init() {
        self.engine = CameraSessionEngine()

        #if targetEnvironment(simulator)
        self.isSimulatorFallback = true
        self.isCameraAvailable = false
        self.authorizationStatus = .authorized
        #else
        let hasBackCamera = AVCaptureDevice.default(
            .builtInWideAngleCamera,
            for: .video,
            position: .back
        ) != nil
        self.isSimulatorFallback = false
        self.isCameraAvailable = hasBackCamera
        self.authorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
        #endif
    }

    deinit {
        let tokens = observerLock.withLockUnchecked { box -> [NSObjectProtocol] in
            let current = box.tokens
            box.tokens.removeAll()
            return current
        }
        for token in tokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    public func toggleFlash() {
        guard !isSimulatorFallback, isCameraAvailable else { return }
        isFlashEnabled.toggle()
    }

    public func start() async {
        #if targetEnvironment(simulator)
        isSessionRunning = true
        return
        #else
        guard isCameraAvailable else {
            isSessionRunning = false
            return
        }

        registerSessionObservers()

        let currentStatus = AVCaptureDevice.authorizationStatus(for: .video)
        authorizationStatus = currentStatus

        switch currentStatus {
        case .authorized:
            let started = await engine.startSession()
            isSessionRunning = started
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            authorizationStatus = granted ? .authorized : .denied
            if granted {
                let started = await engine.startSession()
                isSessionRunning = started
            }
        case .denied, .restricted:
            isSessionRunning = false
        @unknown default:
            isSessionRunning = false
        }
        #endif
    }

    public func stop() {
        removeSessionObservers()
        isSessionRunning = false
        isSessionInterrupted = false
        interruptionMessage = nil
        #if !targetEnvironment(simulator)
        engine.stopSession()
        #endif
    }

    /// Captures a JPEG photo from `AVCapturePhotoOutput` on real hardware,
    /// returning `nil` if camera access is denied, hardware is unavailable, or capture fails.
    /// In the iOS Simulator, returns a lazily generated sample plate JPEG.
    public func capturePhoto() async -> Data? {
        #if targetEnvironment(simulator)
        return simulatorSampleJPEG
        #else
        guard isCameraAvailable, authorizationStatus == .authorized, !isSessionInterrupted else {
            return nil
        }

        guard let data = await engine.capturePhoto(flashEnabled: isFlashEnabled), !data.isEmpty else {
            return nil
        }

        return data
        #endif
    }

    // MARK: - Session Interruption Observers

    private func registerSessionObservers() {
        let alreadyRegistered = observerLock.withLockUnchecked { !$0.tokens.isEmpty }
        guard !alreadyRegistered else { return }

        let session = engine.session
        let center = NotificationCenter.default

        let interruptedToken = center.addObserver(
            forName: AVCaptureSession.wasInterruptedNotification,
            object: session,
            queue: .main
        ) { [weak self] notification in
            let rawReason = (notification.userInfo?[AVCaptureSessionInterruptionReasonKey] as? NSNumber)?.intValue
            Task { @MainActor [weak self] in
                self?.handleSessionInterrupted(rawReason: rawReason)
            }
        }

        let endedToken = center.addObserver(
            forName: AVCaptureSession.interruptionEndedNotification,
            object: session,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleSessionInterruptionEnded()
            }
        }

        let runtimeErrorToken = center.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: session,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isSessionRunning = false
            }
        }

        observerLock.withLockUnchecked { box in
            box.tokens = [interruptedToken, endedToken, runtimeErrorToken]
        }
    }

    private func removeSessionObservers() {
        let tokens = observerLock.withLockUnchecked { box -> [NSObjectProtocol] in
            let current = box.tokens
            box.tokens.removeAll()
            return current
        }
        for token in tokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    private func handleSessionInterrupted(rawReason: Int?) {
        isSessionInterrupted = true
        isSessionRunning = false

        if let rawReason, let reason = AVCaptureSession.InterruptionReason(rawValue: rawReason) {
            switch reason {
            case .videoDeviceNotAvailableWithMultipleForegroundApps:
                interruptionMessage = "Camera unavailable in Split View"
            case .videoDeviceInUseByAnotherClient:
                interruptionMessage = "Camera is in use by another app"
            case .audioDeviceInUseByAnotherClient:
                interruptionMessage = "Camera paused during audio session"
            case .videoDeviceNotAvailableDueToSystemPressure:
                interruptionMessage = "Camera paused while device cools down"
            default:
                interruptionMessage = "Camera paused"
            }
        } else {
            interruptionMessage = "Camera paused"
        }
    }

    private func handleSessionInterruptionEnded() {
        isSessionInterrupted = false
        interruptionMessage = nil

        guard authorizationStatus == .authorized, isCameraAvailable else { return }
        Task { [weak self] in
            guard let self else { return }
            let started = await self.engine.startSession()
            self.isSessionRunning = started
        }
    }
}

private struct SessionObserverBox {
    var tokens: [NSObjectProtocol] = []
}

// MARK: - Thread-Safe AVFoundation Session Engine

private final class CameraSessionEngine: @unchecked Sendable {
    let session = AVCaptureSession()

    private let sessionQueue = DispatchQueue(
        label: "dev.brianphan.nomnom.camera.session",
        qos: .userInitiated
    )
    private let photoOutput = AVCapturePhotoOutput()
    private var isConfigured = false
    private let activeDelegates = OSAllocatedUnfairLock<[UUID: PhotoCaptureDelegateBox]>(initialState: [:])

    func startSession() async -> Bool {
        await withCheckedContinuation { continuation in
            sessionQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: false)
                    return
                }
                if !self.isConfigured {
                    self.configureSessionLocked()
                }
                guard self.isConfigured else {
                    continuation.resume(returning: false)
                    return
                }
                if !self.session.isRunning {
                    self.session.startRunning()
                }
                continuation.resume(returning: self.session.isRunning)
            }
        }
    }

    func stopSession() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    func capturePhoto(flashEnabled: Bool) async -> Data? {
        await withCheckedContinuation { continuation in
            sessionQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: nil)
                    return
                }
                if !self.isConfigured {
                    self.configureSessionLocked()
                }
                guard self.isConfigured else {
                    continuation.resume(returning: nil)
                    return
                }
                if !self.session.isRunning {
                    self.session.startRunning()
                }
                guard self.session.isRunning,
                      let videoConnection = self.photoOutput.connection(with: .video),
                      videoConnection.isActive,
                      videoConnection.isEnabled
                else {
                    continuation.resume(returning: nil)
                    return
                }

                let settings = AVCapturePhotoSettings(format: [
                    AVVideoCodecKey: AVVideoCodecType.jpeg,
                ])
                let supportedFlash = self.photoOutput.supportedFlashModes
                if flashEnabled && supportedFlash.contains(.on) {
                    settings.flashMode = .on
                } else if supportedFlash.contains(.off) {
                    settings.flashMode = .off
                }

                let delegateId = UUID()
                let box = PhotoCaptureDelegateBox { [weak self] data in
                    self?.activeDelegates.withLock { store in
                        _ = store.removeValue(forKey: delegateId)
                    }
                    continuation.resume(returning: data)
                }

                self.activeDelegates.withLock { store in
                    store[delegateId] = box
                }

                self.photoOutput.capturePhoto(with: settings, delegate: box)
            }
        }
    }

    private func configureSessionLocked() {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        session.sessionPreset = .photo

        guard let device = AVCaptureDevice.default(
            .builtInWideAngleCamera,
            for: .video,
            position: .back
        ),
            let input = try? AVCaptureDeviceInput(device: device),
            session.canAddInput(input)
        else {
            return
        }

        session.addInput(input)

        guard session.canAddOutput(photoOutput) else {
            return
        }
        session.addOutput(photoOutput)
        isConfigured = true
    }
}

private final class PhotoCaptureDelegateBox: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    private let completionLock: OSAllocatedUnfairLock<(@Sendable (Data?) -> Void)?>

    init(completion: @escaping @Sendable (Data?) -> Void) {
        self.completionLock = OSAllocatedUnfairLock(initialState: completion)
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: (any Error)?
    ) {
        let data: Data? = error == nil ? photo.fileDataRepresentation() : nil
        finish(with: data)
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
        error: (any Error)?
    ) {
        // Terminal AVFoundation callback: if capture aborted or errored prior to
        // `didFinishProcessingPhoto`, always resume the continuation with `nil`
        // and remove this delegate so the shutter never wedges.
        finish(with: nil)
    }

    private func finish(with data: Data?) {
        let callback = completionLock.withLock { stored -> (@Sendable (Data?) -> Void)? in
            let current = stored
            stored = nil
            return current
        }
        callback?(data)
    }
}

// MARK: - Camera Preview View

/// Full-bleed camera viewfinder with graceful Simulator and denied-permission fallbacks.
public struct CameraPreviewView: View {
    public let controller: CameraCaptureController

    @Environment(\.openURL) private var openURL

    public init(controller: CameraCaptureController) {
        self.controller = controller
    }

    public var body: some View {
        ZStack {
            NNColor.viewfinder
                .ignoresSafeArea()

            #if targetEnvironment(simulator)
            simulatorFallbackView
            #else
            if !controller.isCameraAvailable {
                cameraUnavailableView
            } else if controller.authorizationStatus == .denied || controller.authorizationStatus == .restricted {
                cameraPermissionDeniedView
            } else {
                AVCameraPreviewRepresentable(
                    session: controller.previewSession,
                    isSessionRunning: controller.isSessionRunning
                )
                .ignoresSafeArea()
                cornerReticleOverlay

                if controller.isSessionInterrupted {
                    interruptionOverlay
                }
            }
            #endif
        }
        .task {
            await controller.start()
        }
        .onDisappear {
            controller.stop()
        }
    }

    #if targetEnvironment(simulator)
    private var simulatorFallbackView: some View {
        ZStack {
            if let uiImage = UIImage(data: controller.simulatorSampleJPEG) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
                    .ignoresSafeArea()
                    .overlay(Color.black.opacity(0.24).ignoresSafeArea())
            }

            cornerReticleOverlay

            VStack {
                Spacer()
                    .frame(height: 140)
                Text("Simulator preview")
                    .nnTextStyle(.caption)
                    .foregroundStyle(NNColor.onPhoto)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().fill(Color.black.opacity(0.35)))
                    .environment(\.colorScheme, .dark)
                Spacer()
            }
        }
    }
    #endif

    private var interruptionOverlay: some View {
        VStack {
            Spacer()
                .frame(height: 140)
            Text(controller.interruptionMessage ?? "Camera paused")
                .nnTextStyle(.caption)
                .foregroundStyle(NNColor.onPhoto)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().fill(Color.black.opacity(0.35)))
                .environment(\.colorScheme, .dark)
            Spacer()
        }
    }

    private var cameraUnavailableView: some View {
        VStack(spacing: NNSpacing.s3) {
            NNIconView(.camera, size: 32, weight: .regular, color: NNColor.onPhoto.opacity(0.7))

            Text("Camera is unavailable")
                .nnTextStyle(.title2)
                .foregroundStyle(NNColor.onPhoto)
                .multilineTextAlignment(.center)

            Text("This device does not have a rear camera available. Choose a photo from your library below.")
                .nnTextStyle(.subhead)
                .foregroundStyle(NNColor.onPhoto.opacity(0.75))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 280)
        }
        .padding(.horizontal, NNSpacing.screenMargin)
    }

    private var cornerReticleOverlay: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width - 64, proxy.size.height * 0.44, 300)
            CornerReticleView(size: max(180, side))
                .position(x: proxy.size.width / 2, y: proxy.size.height * 0.46)
        }
        .allowsHitTesting(false)
    }

    private var cameraPermissionDeniedView: some View {
        VStack(spacing: NNSpacing.s3) {
            NNIconView(.camera, size: 32, weight: .regular, color: NNColor.onPhoto.opacity(0.7))

            Text("Camera access is turned off")
                .nnTextStyle(.title2)
                .foregroundStyle(NNColor.onPhoto)
                .multilineTextAlignment(.center)

            Text("Enable camera access in Settings, or choose a photo from your library below.")
                .nnTextStyle(.subhead)
                .foregroundStyle(NNColor.onPhoto.opacity(0.75))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 280)

            NNButton("Open Settings", variant: .secondary, size: .md) {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    openURL(url)
                }
            }
            .environment(\.colorScheme, .dark)
            .padding(.top, NNSpacing.s2)
        }
        .padding(.horizontal, NNSpacing.screenMargin)
    }
}

// MARK: - Corner Reticle Guides

private struct CornerReticleView: View {
    let size: CGFloat

    var body: some View {
        let arm: CGFloat = 24
        let stroke = NNColor.onPhoto.opacity(0.65)
        ZStack {
            CornerBracket()
                .stroke(stroke, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                .frame(width: arm, height: arm)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            CornerBracket()
                .rotation(.degrees(90))
                .stroke(stroke, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                .frame(width: arm, height: arm)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)

            CornerBracket()
                .rotation(.degrees(180))
                .stroke(stroke, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                .frame(width: arm, height: arm)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)

            CornerBracket()
                .rotation(.degrees(270))
                .stroke(stroke, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                .frame(width: arm, height: arm)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
        .frame(width: size, height: size)
    }
}

private struct CornerBracket: Shape {
    func path(in rect: CGRect) -> Path {
        let radius: CGFloat = 10
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + radius))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + radius, y: rect.minY),
            control: CGPoint(x: rect.minX, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return path
    }
}

// MARK: - UIKit AVCaptureVideoPreviewLayer Wrapper

private struct AVCameraPreviewRepresentable: UIViewRepresentable {
    let session: AVCaptureSession
    let isSessionRunning: Bool

    func makeUIView(context: Context) -> VideoPreviewContainerView {
        let view = VideoPreviewContainerView()
        view.videoPreviewLayer.videoGravity = .resizeAspectFill
        view.videoPreviewLayer.session = session
        view.refreshRotation()
        return view
    }

    func updateUIView(_ uiView: VideoPreviewContainerView, context: Context) {
        if uiView.videoPreviewLayer.session !== session {
            uiView.videoPreviewLayer.session = session
        }
        if isSessionRunning {
            uiView.refreshRotation()
        }
    }
}

private final class VideoPreviewContainerView: UIView {
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var previewRotationObservation: NSKeyValueObservation?
    private var isObservingOrientation = false

    override class var layerClass: AnyClass {
        AVCaptureVideoPreviewLayer.self
    }

    var videoPreviewLayer: AVCaptureVideoPreviewLayer {
        layer as! AVCaptureVideoPreviewLayer
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            startObservingOrientationIfNeeded()
            refreshRotation()
        } else {
            stopObservingOrientation()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        refreshRotation()
    }

    func refreshRotation() {
        configureRotationCoordinatorIfNeeded()
        applyCurrentVideoRotation()
    }

    private func startObservingOrientationIfNeeded() {
        guard !isObservingOrientation else { return }
        isObservingOrientation = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleOrientationDidChange),
            name: UIDevice.orientationDidChangeNotification,
            object: nil
        )
    }

    private func stopObservingOrientation() {
        if isObservingOrientation {
            isObservingOrientation = false
            NotificationCenter.default.removeObserver(
                self,
                name: UIDevice.orientationDidChangeNotification,
                object: nil
            )
        }
        previewRotationObservation?.invalidate()
        previewRotationObservation = nil
        rotationCoordinator = nil
    }

    @objc private func handleOrientationDidChange() {
        applyCurrentVideoRotation()
    }

    private func configureRotationCoordinatorIfNeeded() {
        guard rotationCoordinator == nil else { return }
        let activeDevice = videoPreviewLayer.session?.inputs
            .compactMap { ($0 as? AVCaptureDeviceInput)?.device }
            .first
            ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        guard let device = activeDevice else { return }

        let coordinator = AVCaptureDevice.RotationCoordinator(
            device: device,
            previewLayer: videoPreviewLayer
        )
        rotationCoordinator = coordinator
        previewRotationObservation = coordinator.observe(
            \.videoRotationAngleForHorizonLevelPreview,
            options: [.initial, .new]
        ) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.applyCurrentVideoRotation()
            }
        }
    }

    private func applyCurrentVideoRotation() {
        guard let connection = videoPreviewLayer.connection else { return }
        let angle: CGFloat
        if let coordinator = rotationCoordinator {
            angle = coordinator.videoRotationAngleForHorizonLevelPreview
        } else {
            angle = Self.fallbackRotationAngle(for: window?.windowScene?.interfaceOrientation)
        }
        if connection.isVideoRotationAngleSupported(angle), connection.videoRotationAngle != angle {
            connection.videoRotationAngle = angle
        }
    }

    private static func fallbackRotationAngle(for orientation: UIInterfaceOrientation?) -> CGFloat {
        switch orientation {
        case .portrait:
            90
        case .portraitUpsideDown:
            270
        case .landscapeLeft:
            180
        case .landscapeRight:
            0
        default:
            90
        }
    }
}
