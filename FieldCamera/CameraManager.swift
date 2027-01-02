import AVFoundation
import Photos
import UIKit

enum CaptureMode: String {
    case photo, video
}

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
    @Published var mode: CaptureMode = .video
    /// Flips each time a photo is taken, so the screen can flash.
    @Published var photoFlash = false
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
    /// Full-sensor ("open gate") recording: the tallest frame the camera offers,
    /// so both a 16:9 and a 9:16 cut can be taken from one file.
    @Published var openGate = UserDefaults.standard.bool(forKey: "openGate")
    /// Width divided by height of the recorded frame, in landscape terms.
    @Published var videoAspect: CGFloat = 16.0 / 9.0
    @Published var formatList: [String] = []
    /// Largest detected face in preview coordinates, each axis 0...1.
    @Published var faceRect: CGRect?
    private(set) var faceSeenAt = Date.distantPast

    /// Audio buffers for speech recognition. Called on a background queue.
    var onAudioSample: ((CMSampleBuffer) -> Void)?

    private let queue = DispatchQueue(label: "fieldcamera.session")
    private let audioQueue = DispatchQueue(label: "fieldcamera.audio")
    private let movieOutput = AVCaptureMovieFileOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private var wantsPhoto = false
    private let metadataOutput = AVCaptureMetadataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private var videoInput: AVCaptureDeviceInput?
    private weak var previewLayer: AVCaptureVideoPreviewLayer?
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?
    private var elapsedTimer: Timer?
    private var scopedFolder: URL?
    private var configured = false
    private var wantsOpenGate = UserDefaults.standard.bool(forKey: "openGate")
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
        if session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
            photoOutput.maxPhotoQualityPrioritization = .quality
        }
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
        applyPreset(for: device)
        guard session.canAddInput(input) else {
            if let previous, session.canAddInput(previous) { session.addInput(previous) }
            post("Could not switch to the \(lens.rawValue) camera.")
            return false
        }
        session.addInput(input)
        videoInput = input
        return true
    }

    private func applyPreset(for device: AVCaptureDevice) {
        if wantsPhoto, device.supportsSessionPreset(.photo) {
            // Full-resolution stills; video is not recorded in this mode.
            session.sessionPreset = .photo
        } else if device.supportsSessionPreset(.hd4K3840x2160) {
            session.sessionPreset = .hd4K3840x2160
        } else if device.supportsSessionPreset(.hd1920x1080) {
            session.sessionPreset = .hd1920x1080
        } else {
            session.sessionPreset = .high
        }
    }

    private func dimensions(_ format: AVCaptureDevice.Format) -> CMVideoDimensions {
        CMVideoFormatDescriptionGetDimensions(format.formatDescription)
    }

    private func supports30(_ format: AVCaptureDevice.Format) -> Bool {
        format.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= 30 && $0.maxFrameRate >= 30 }
    }

    private func isEightBit(_ format: AVCaptureDevice.Format) -> Bool {
        let type = CMFormatDescriptionGetMediaSubType(format.formatDescription)
        return type == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            || type == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
    }

    /// The tallest 30 fps format this camera offers: 4:3 on the rear cameras,
    /// possibly square on the front. Returns nil if nothing is taller than 16:9.
    private func openGateFormat(for device: AVCaptureDevice) -> AVCaptureDevice.Format? {
        func squareness(_ format: AVCaptureDevice.Format) -> Double {
            let size = dimensions(format)
            return size.width > 0 ? Double(size.height) / Double(size.width) : 0
        }
        func score(_ format: AVCaptureDevice.Format) -> Double {
            let width = Double(dimensions(format).width)
            // Prefer roughly 4K-wide frames; bigger ones are photo formats that
            // are heavy to encode for long takes. Prefer plain 8-bit SDR.
            let sizeScore = width <= 4100 ? width : width * 0.001
            return sizeScore + (isEightBit(format) ? 0.5 : 0)
        }
        let candidates = device.formats.filter { supports30($0) }
        guard let tallest = candidates.map(squareness).max(), tallest > 0.6 else { return nil }
        let pool = candidates.filter { squareness($0) > tallest - 0.01 }
        return pool.max { score($0) < score($1) }
    }

    private func applyDeviceAndOutputSettings() {
        guard let device = videoInput?.device else { return }
        var gateActive = false
        if wantsOpenGate && !wantsPhoto {
            if let format = openGateFormat(for: device) {
                session.beginConfiguration()
                do {
                    try device.lockForConfiguration()
                    device.activeFormat = format
                    device.unlockForConfiguration()
                    gateActive = true
                } catch {
                    post("Could not switch to full-sensor recording: \(error.localizedDescription)")
                }
                session.commitConfiguration()
            } else {
                post("This camera offers no frame taller than 16:9, so it is recording 16:9.")
            }
        }
        do {
            try device.lockForConfiguration()
            let thirty = CMTime(value: 1, timescale: 30)
            if supports30(device.activeFormat) {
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
        let label = wantsPhoto
            ? "Photo · \(size.width)×\(size.height)"
            : "\(size.width)×\(size.height) · 30 fps · \(codec)" + (gateActive ? " · full sensor" : "")
        let aspect = size.height > 0 ? CGFloat(size.width) / CGFloat(size.height) : 16.0 / 9.0
        let currentZoom = device.videoZoomFactor
        DispatchQueue.main.async {
            self.formatLabel = label
            self.videoAspect = aspect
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

    // MARK: Photo and video modes

    func setMode(_ newMode: CaptureMode) {
        guard !isRecording, newMode != mode else { return }
        mode = newMode
        queue.async {
            self.wantsPhoto = newMode == .photo
            guard let device = self.videoInput?.device else { return }
            self.session.beginConfiguration()
            self.applyPreset(for: device)
            self.session.commitConfiguration()
            self.applyDeviceAndOutputSettings()
        }
    }

    /// The main button: takes a photo in photo mode, starts or stops recording in video mode.
    func shutterPressed() {
        if mode == .photo { capturePhoto() } else { toggleRecording() }
    }

    func capturePhoto() {
        queue.async {
            guard self.session.isRunning else { return }
            if let connection = self.photoOutput.connection(with: .video),
               let angle = self.rotationCoordinator?.videoRotationAngleForHorizonLevelCapture,
               connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
            let settings = AVCapturePhotoSettings()
            settings.photoQualityPrioritization = .quality
            self.photoOutput.capturePhoto(with: settings, delegate: self)
            DispatchQueue.main.async { self.photoFlash.toggle() }
        }
    }

    // MARK: Photos library

    /// On by default. Clips recorded to an external drive are never copied to Photos.
    var savesToPhotos: Bool {
        (UserDefaults.standard.object(forKey: "saveToPhotos") as? Bool) ?? true
    }

    private func addToPhotos(_ change: @escaping (PHAssetCreationRequest) -> Void,
                             done: @escaping (Bool) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                done(false)
                return
            }
            PHPhotoLibrary.shared().performChanges({
                change(PHAssetCreationRequest.forAsset())
            }, completionHandler: { success, _ in done(success) })
        }
    }

    // MARK: Full-sensor mode and format list

    func setOpenGate(_ on: Bool) {
        guard !isRecording else { return }
        UserDefaults.standard.set(on, forKey: "openGate")
        openGate = on
        queue.async {
            self.wantsOpenGate = on
            guard let device = self.videoInput?.device else { return }
            if !on {
                self.session.beginConfiguration()
                self.applyPreset(for: device)
                self.session.commitConfiguration()
            }
            self.applyDeviceAndOutputSettings()
        }
    }

    /// Lists every video format the current camera reports, for checking what
    /// this phone really offers.
    func loadFormatList() {
        queue.async {
            guard let device = self.videoInput?.device else { return }
            var seen = Set<String>()
            var lines: [String] = []
            for format in device.formats {
                let size = self.dimensions(format)
                let maxRate = format.videoSupportedFrameRateRanges.map { $0.maxFrameRate }.max() ?? 0
                let ratio = size.height > 0 ? Double(size.width) / Double(size.height) : 0
                let shape: String
                if abs(ratio - 16.0 / 9.0) < 0.02 { shape = "16:9" }
                else if abs(ratio - 4.0 / 3.0) < 0.02 { shape = "4:3" }
                else if abs(ratio - 1.0) < 0.02 { shape = "1:1" }
                else { shape = String(format: "%.2f:1", ratio) }
                let depth = self.isEightBit(format) ? "8-bit" : "10-bit/other"
                let hdr = format.isVideoHDRSupported ? " HDR" : ""
                let line = "\(size.width)×\(size.height)  \(shape)  up to \(Int(maxRate)) fps  \(depth)\(hdr)"
                if seen.insert(line).inserted { lines.append(line) }
            }
            DispatchQueue.main.async { self.formatList = lines }
        }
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
        DispatchQueue.main.async { [self] in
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
        // Clips kept on the phone go to the Photos library (moved, not copied,
        // so they don't take the space twice).
        let failed = problem?.hasPrefix("Recording failed") ?? false
        if !failed, savesToPhotos, !usesExternalFolder {
            addToPhotos({ request in
                let options = PHAssetResourceCreationOptions()
                options.shouldMoveFile = true
                request.addResource(with: .video, fileURL: outputFileURL, options: options)
            }, done: { saved in
                if saved {
                    self.post("Saved to Photos")
                } else {
                    self.post("Couldn't add to Photos, so the clip is in Files > Field Camera > Recordings.")
                }
            })
        }
    }
}

extension CameraManager: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        guard error == nil, let data = photo.fileDataRepresentation() else {
            post("The photo could not be taken: \(error?.localizedDescription ?? "no image data")")
            return
        }
        addToPhotos({ request in
            request.addResource(with: .photo, data: data, options: nil)
        }, done: { saved in
            if saved {
                self.post("Photo saved to Photos")
                return
            }
            // No Photos permission: keep the picture in the app's folder instead.
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd_HHmmss"
            let url = self.internalFolder().appendingPathComponent("FC_\(formatter.string(from: Date())).heic")
            do {
                try data.write(to: url)
                self.post("Photo saved to Files > Field Camera > Recordings (Photos access is off).")
            } catch {
                self.post("The photo could not be saved: \(error.localizedDescription)")
            }
        })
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
