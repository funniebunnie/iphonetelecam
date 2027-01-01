import AVFoundation
import UIKit

enum Lens: String, CaseIterable, Identifiable {
    case ultraWide = "0.5×"
    case wide = "1×"
    case front = "Front"
    var id: String { rawValue }
}

/// Owns the capture session: 4K30 HEVC recording, lens and zoom control,
/// face detection for gimbal tracking, and the audio feed for voice following.
final class CameraManager: NSObject, ObservableObject {
    let session = AVCaptureSession()

    @Published var isRecording = false
    @Published var elapsed: TimeInterval = 0
    @Published var lens: Lens = .wide
    @Published var zoom: CGFloat = 1
    @Published var exposureBias: Float = 0
    @Published var isLocked = false
    @Published var message: String?
    @Published var formatLabel = ""
    @Published var micName = ""
    @Published var destinationLabel = "iPhone"
    @Published var freeSpaceLabel = ""
    /// Largest detected face in preview coordinates, each axis 0...1.
    @Published var faceRect: CGRect?
    private(set) var faceSeenAt = Date.distantPast

    /// Audio buffers for speech recognition. Called on a background queue.
    var onAudioSample: ((CMSampleBuffer) -> Void)?

    private let queue = DispatchQueue(label: "fieldcamera.session")
    private let audioQueue = DispatchQueue(label: "fieldcamera.audio")
    private let movieOutput = AVCaptureMovieFileOutput()
    private let metadataOutput = AVCaptureMetadataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private var videoInput: AVCaptureDeviceInput?
    private weak var previewLayer: AVCaptureVideoPreviewLayer?
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?
    private var elapsedTimer: Timer?
    private var scopedFolder: URL?
    private var configured = false
    private let bookmarkKey = "externalFolderBookmark"

    override init() {
        super.init()
        refreshDestinationLabel()
    }

    // MARK: Session

    func start() {
        AVCaptureDevice.requestAccess(for: .video) { videoOK in
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                guard videoOK else {
                    self.post("Camera access is off. Turn it on in Settings > Field Camera.")
                    return
                }
                self.queue.async {
                    if !self.configured {
                        self.configureSession()
                        self.configured = true
                    }
                    if !self.session.isRunning { self.session.startRunning() }
                    self.refreshMicName()
                }
            }
        }
    }

    func attach(previewLayer: AVCaptureVideoPreviewLayer) {
        self.previewLayer = previewLayer
        setupRotation()
    }

    private func configureSession() {
        session.beginConfiguration()
        installVideoInput(for: .wide)
        if let mic = AVCaptureDevice.default(for: .audio),
           let micInput = try? AVCaptureDeviceInput(device: mic),
           session.canAddInput(micInput) {
            session.addInput(micInput)
        }
        if session.canAddOutput(movieOutput) { session.addOutput(movieOutput) }
        if session.canAddOutput(metadataOutput) {
            session.addOutput(metadataOutput)
            metadataOutput.setMetadataObjectsDelegate(self, queue: .main)
            if metadataOutput.availableMetadataObjectTypes.contains(.face) {
                metadataOutput.metadataObjectTypes = [.face]
            }
        }
        if session.canAddOutput(audioOutput) {
            session.addOutput(audioOutput)
            audioOutput.setSampleBufferDelegate(self, queue: audioQueue)
        } else {
            post("Voice following is unavailable: the audio tap could not be added.")
        }
        session.commitConfiguration()
        applyDeviceAndOutputSettings()
    }

    private func device(for lens: Lens) -> AVCaptureDevice? {
        switch lens {
        case .wide:
            return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        case .ultraWide:
            return AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back)
        case .front:
            return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
        }
    }

    /// Must be called between beginConfiguration and commitConfiguration.
    @discardableResult
    private func installVideoInput(for lens: Lens) -> Bool {
        guard let device = device(for: lens),
              let input = try? AVCaptureDeviceInput(device: device) else {
            post("The \(lens.rawValue) camera is not available on this phone.")
            return false
        }
        let previous = videoInput
        if let previous { session.removeInput(previous) }
        if device.supportsSessionPreset(.hd4K3840x2160) {
            session.sessionPreset = .hd4K3840x2160
        } else if device.supportsSessionPreset(.hd1920x1080) {
            session.sessionPreset = .hd1920x1080
        } else {
            session.sessionPreset = .high
        }
        guard session.canAddInput(input) else {
            if let previous, session.canAddInput(previous) { session.addInput(previous) }
            post("Could not switch to the \(lens.rawValue) camera.")
            return false
        }
        session.addInput(input)
        videoInput = input
        return true
    }

    private func applyDeviceAndOutputSettings() {
        guard let device = videoInput?.device else { return }
        do {
            try device.lockForConfiguration()
            let thirty = CMTime(value: 1, timescale: 30)
            let supports30 = device.activeFormat.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= 30 && $0.maxFrameRate >= 30
            }
            if supports30 {
                device.activeVideoMinFrameDuration = thirty
                device.activeVideoMaxFrameDuration = thirty
            }
            device.unlockForConfiguration()
        } catch {
            post("Could not set 30 fps: \(error.localizedDescription)")
        }
        var codec = "H.264"
        if let connection = movieOutput.connection(with: .video) {
            if movieOutput.availableVideoCodecTypes.contains(.hevc) {
                movieOutput.setOutputSettings([AVVideoCodecKey: AVVideoCodecType.hevc], for: connection)
                codec = "HEVC"
            }
            if connection.isVideoStabilizationSupported {
                connection.preferredVideoStabilizationMode = .auto
            }
        }
        let size = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        let label = "\(size.width)×\(size.height) · 30 fps · \(codec)"
        let currentZoom = device.videoZoomFactor
        DispatchQueue.main.async {
            self.formatLabel = label
            self.zoom = currentZoom
            self.exposureBias = 0
            self.isLocked = false
            self.setupRotation()
        }
    }

    // MARK: Rotation

    private func setupRotation() {
        guard let layer = previewLayer, let device = videoInput?.device else { return }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: layer)
        rotationCoordinator = coordinator
        applyPreviewRotation()
        rotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview,
                                                  options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.applyPreviewRotation() }
        }
    }

    private func applyPreviewRotation() {
        guard let coordinator = rotationCoordinator,
              let connection = previewLayer?.connection else { return }
        let angle = coordinator.videoRotationAngleForHorizonLevelPreview
        if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
    }

    // MARK: Lens, zoom, exposure

    func switchLens(_ newLens: Lens) {
        guard !isRecording, newLens != lens else { return }
        queue.async {
            self.session.beginConfiguration()
            let switched = self.installVideoInput(for: newLens)
            self.session.commitConfiguration()
            guard switched else { return }
            self.applyDeviceAndOutputSettings()
            DispatchQueue.main.async { self.lens = newLens }
        }
    }

    func setZoom(_ factor: CGFloat) {
        queue.async {
            guard let device = self.videoInput?.device else { return }
            let upper = min(device.maxAvailableVideoZoomFactor, 10)
            let clamped = max(device.minAvailableVideoZoomFactor, min(factor, upper))
            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = clamped
                device.unlockForConfiguration()
                DispatchQueue.main.async { self.zoom = clamped }
            } catch {}
        }
    }

    func setExposureBias(_ bias: Float) {
        queue.async {
            guard let device = self.videoInput?.device else { return }
            let clamped = max(device.minExposureTargetBias, min(bias, device.maxExposureTargetBias))
            do {
                try device.lockForConfiguration()
                device.setExposureTargetBias(clamped, completionHandler: nil)
                device.unlockForConfiguration()
                DispatchQueue.main.async { self.exposureBias = clamped }
            } catch {}
        }
    }

    /// Locks or unlocks focus, exposure and white balance together.
    func setLocked(_ locked: Bool) {
        queue.async {
            guard let device = self.videoInput?.device else { return }
            do {
                try device.lockForConfiguration()
                if locked {
                    if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
                    if device.isExposureModeSupported(.locked) { device.exposureMode = .locked }
                    if device.isWhiteBalanceModeSupported(.locked) { device.whiteBalanceMode = .locked }
                } else {
                    if device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }
                    if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                    }
                    if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                        device.whiteBalanceMode = .continuousAutoWhiteBalance
                    }
                }
                device.unlockForConfiguration()
                DispatchQueue.main.async { self.isLocked = locked }
            } catch {}
        }
    }

    // MARK: Recording destination

    var usesExternalFolder: Bool { UserDefaults.standard.data(forKey: bookmarkKey) != nil }

    func setExternalFolder(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            UserDefaults.standard.set(data, forKey: bookmarkKey)
            refreshDestinationLabel()
        } catch {
            post("Could not remember that folder: \(error.localizedDescription)")
        }
    }

    func useInternalStorage() {
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
        refreshDestinationLabel()
    }

    private func internalFolder() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folder = docs.appendingPathComponent("Recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func resolveExternalFolder() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        return try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil,
                        bookmarkDataIsStale: &stale)
    }

    func refreshDestinationLabel() {
        var name = "iPhone"
        var folder = internalFolder()
        var reachable = true
        if usesExternalFolder {
            if let external = resolveExternalFolder() {
                let scoped = external.startAccessingSecurityScopedResource()
                reachable = (try? external.checkResourceIsReachable()) ?? false
                name = external.lastPathComponent
                folder = external
                let free = freeSpaceText(for: folder, reachable: reachable)
                if scoped { external.stopAccessingSecurityScopedResource() }
                publishDestination(name, free)
                return
            }
            name = "Drive"
            reachable = false
        }
        publishDestination(name, freeSpaceText(for: folder, reachable: reachable))
    }

    private func freeSpaceText(for folder: URL, reachable: Bool) -> String {
        guard reachable else { return "not connected" }
        guard let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]),
              let bytes = values.volumeAvailableCapacity else { return "" }
        return String(format: "%.0f GB free", Double(bytes) / 1_000_000_000)
    }

    private func publishDestination(_ name: String, _ free: String) {
        DispatchQueue.main.async {
            self.destinationLabel = name
            self.freeSpaceLabel = free
        }
    }

    // MARK: Recording

    func toggleRecording() {
        if isRecording { stopRecording() } else { startRecording() }
    }

    func startRecording() {
        queue.async {
            guard self.session.isRunning, !self.movieOutput.isRecording else { return }
            var folder = self.internalFolder()
            if self.usesExternalFolder {
                // Never fall back to phone storage silently: a full phone
                // mid-take is worse than a clear error before the take.
                guard let external = self.resolveExternalFolder(),
                      external.startAccessingSecurityScopedResource() else {
                    self.post("The external drive folder can't be opened. Reconnect the drive or pick the folder again in Settings.")
                    return
                }
                guard (try? external.checkResourceIsReachable()) == true else {
                    external.stopAccessingSecurityScopedResource()
                    self.post("The external drive is not connected. Nothing was recorded.")
                    return
                }
                self.scopedFolder = external
                folder = external
            }
            if let connection = self.movieOutput.connection(with: .video),
               let angle = self.rotationCoordinator?.videoRotationAngleForHorizonLevelCapture,
               connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd_HHmmss"
            let url = folder.appendingPathComponent("FC_\(formatter.string(from: Date())).mov")
            self.movieOutput.startRecording(to: url, recordingDelegate: self)
        }
    }

    func stopRecording() {
        queue.async {
            if self.movieOutput.isRecording { self.movieOutput.stopRecording() }
        }
    }

    private func releaseScopedFolder() {
        queue.async {
            self.scopedFolder?.stopAccessingSecurityScopedResource()
            self.scopedFolder = nil
        }
    }

    // MARK: Helpers

    private func refreshMicName() {
        let input = AVAudioSession.sharedInstance().currentRoute.inputs.first?.portName ?? "No microphone"
        DispatchQueue.main.async { self.micName = input }
    }

    private func post(_ text: String) {
        DispatchQueue.main.async { self.message = text }
    }
}

extension CameraManager: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL,
                    from connections: [AVCaptureConnection]) {
        DispatchQueue.main.async {
            self.isRecording = true
            self.elapsed = 0
            self.elapsedTimer?.invalidate()
            self.elapsedTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                guard let self else { return }
                let seconds = self.movieOutput.recordedDuration.seconds
                if seconds.isFinite { self.elapsed = seconds }
            }
            self.refreshMicName()
        }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                    from connections: [AVCaptureConnection], error: Error?) {
        var problem: String?
        if let error = error as NSError? {
            let finished = (error.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool) ?? false
            problem = finished
                ? "Recording stopped early but the file was saved: \(error.localizedDescription)"
                : "Recording failed: \(error.localizedDescription)"
        }
        releaseScopedFolder()
        DispatchQueue.main.async {
            self.isRecording = false
            self.elapsedTimer?.invalidate()
            self.elapsedTimer = nil
            self.message = problem ?? "Saved \(outputFileURL.lastPathComponent) to \(self.destinationLabel)"
            self.refreshDestinationLabel()
        }
    }
}

extension CameraManager: AVCaptureMetadataOutputObjectsDelegate {
    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard let layer = previewLayer, layer.bounds.width > 0, layer.bounds.height > 0 else { return }
        let rects = metadataObjects
            .compactMap { layer.transformedMetadataObject(for: $0)?.bounds }
        guard let biggest = rects.max(by: { $0.width * $0.height < $1.width * $1.height }) else {
            faceRect = nil
            return
        }
        faceRect = CGRect(x: biggest.minX / layer.bounds.width,
                          y: biggest.minY / layer.bounds.height,
                          width: biggest.width / layer.bounds.width,
                          height: biggest.height / layer.bounds.height)
        faceSeenAt = Date()
    }
}

extension CameraManager: AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        onAudioSample?(sampleBuffer)
    }
}
