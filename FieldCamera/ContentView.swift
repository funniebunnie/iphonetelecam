import SwiftUI

struct ContentView: View {
    @ObservedObject private var model = AppModel.shared
    @ObservedObject private var camera = AppModel.shared.camera
    @ObservedObject private var speech = AppModel.shared.speech
    @ObservedObject private var gimbal = AppModel.shared.gimbal

    @AppStorage("prompterShown") private var prompterShown = true
    @AppStorage("prompterPlacement") private var placement = "left"
    @AppStorage("framingGuides") private var framingGuides = true

    @State private var showScript = false
    @State private var showSettings = false
    @State private var pinchStart: CGFloat?
    @State private var flashOpacity = 0.0

    private let accent = Color(red: 0.81, green: 0.98, blue: 0.40)

    var body: some View {
        GeometryReader { screen in
            let landscape = screen.size.width > screen.size.height
            ZStack {
                preview
                if prompterShown && model.displayMode != .clear {
                    prompterPanel(landscape: landscape)
                        .allowsHitTesting(model.displayMode == .controls)
                }
                if model.displayMode == .controls {
                    if landscape { landscapeControls } else { portraitControls }
                } else {
                    // Intercept even taps on the script. Restoring must never
                    // seek, change framing, zoom or trigger the shutter.
                    Button {
                        model.displayMode = .controls
                    } label: {
                        Color.clear.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .ignoresSafeArea()
                    .accessibilityLabel("Restore camera controls")
                    VStack {
                        Spacer()
                        toast
                    }
                }
                Color.white
                    .opacity(flashOpacity)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(.white)
        .onAppear { camera.start() }
        .onChange(of: camera.photoFlash) { _, _ in
            flashOpacity = 0.7
            withAnimation(.easeOut(duration: 0.3)) { flashOpacity = 0 }
        }
        .sheet(isPresented: $showScript) { ScriptEditor() }
        .sheet(isPresented: $showSettings) { SettingsView() }
    }

    // MARK: Preview

    private var preview: some View {
        GeometryReader { geo in
            // Photos and full-sensor video show the whole frame; normal video fills the screen.
            CameraPreview(camera: camera, fill: !(camera.openGate || camera.mode == .photo))
                .allowsHitTesting(model.displayMode == .controls)
                .onTapGesture { point in
                    guard model.trackingOn, geo.size.width > 0, geo.size.height > 0 else { return }
                    model.target = CGPoint(x: point.x / geo.size.width, y: point.y / geo.size.height)
                }
                .gesture(
                    MagnificationGesture()
                        .onChanged { scale in
                            if pinchStart == nil { pinchStart = camera.zoom }
                            camera.setZoom((pinchStart ?? 1) * scale)
                        }
                        .onEnded { _ in pinchStart = nil }
                )
                .overlay { trackingOverlay(size: geo.size) }
                .overlay { guideOverlay(size: geo.size) }
        }
        .ignoresSafeArea()
    }

    @ViewBuilder
    private func trackingOverlay(size: CGSize) -> some View {
        if model.displayMode == .controls, model.trackingOn {
            ZStack {
                if let face = camera.faceRect {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(accent, lineWidth: 1.5)
                        .frame(width: face.width * size.width, height: face.height * size.height)
                        .position(x: face.midX * size.width, y: face.midY * size.height)
                }
                Image(systemName: "plus")
                    .font(.system(size: 20, weight: .light))
                    .foregroundStyle(Color.green)
                    .position(x: model.target.x * size.width, y: model.target.y * size.height)
            }
            .allowsHitTesting(false)
        }
    }

    /// In full-sensor mode, outlines the 16:9 and 9:16 cuts inside the recorded frame.
    @ViewBuilder
    private func guideOverlay(size: CGSize) -> some View {
        if model.displayMode == .controls, camera.openGate, camera.mode == .video, framingGuides, size.width > 0, size.height > 0 {
            let frame = videoRect(in: size)
            ZStack {
                guide(aspect: 16.0 / 9.0, in: frame, color: .cyan, label: "16:9")
                guide(aspect: 9.0 / 16.0, in: frame, color: .pink, label: "9:16")
            }
            .allowsHitTesting(false)
        }
    }

    /// Where the whole recorded frame sits on screen when it is shown uncropped.
    private func videoRect(in size: CGSize) -> CGRect {
        let landscapeView = size.width > size.height
        let aspect = landscapeView ? camera.videoAspect : 1 / camera.videoAspect
        var width = size.width
        var height = width / aspect
        if height > size.height {
            height = size.height
            width = height * aspect
        }
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    private func guide(aspect: CGFloat, in frame: CGRect, color: Color, label: String) -> some View {
        var width = frame.width
        var height = width / aspect
        if height > frame.height {
            height = frame.height
            width = height * aspect
        }
        return Rectangle()
            .stroke(color.opacity(0.9), lineWidth: 1)
            .frame(width: width, height: height)
            .overlay(alignment: .topLeading) {
                Text(label)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(color)
                    .padding(4)
            }
            .position(x: frame.midX, y: frame.midY)
    }

    private func prompterPanel(landscape: Bool) -> some View {
        GeometryReader { geo in
            // Start below the safe-area inset so the camera cutout never
            // covers the first spoken line. Side preferences are landscape only.
            let side = landscape && placement != "top"
            let alignment: Alignment = !side ? .top : (placement == "left" ? .topLeading : .topTrailing)
            let full = landscape && model.displayMode == .controls
            let left: CGFloat = full ? 62 : 10
            let right: CGFloat = full ? 90 : 10
            let available = max(0, geo.size.width - left - right)
            let width = side ? available * 0.54 : min(available, 480)
            let height = geo.size.height * (landscape ? (side ? 0.58 : 0.38) : 0.24)
            TeleprompterView(centered: !landscape)
                .frame(width: width, height: height)
                .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 18))
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
                .padding(.leading, left)
                .padding(.trailing, right)
                .padding(.top, full ? 54 : 2)
        }
    }

    // MARK: Layouts

    private var portraitControls: some View {
        VStack(spacing: 6) {
            Spacer(minLength: 0)
            toast
            badge
            statusBar
            VStack(spacing: 14) {
                tools(vertical: false)
                zoomPills(vertical: false)
                modeSwitch(vertical: false)
                HStack {
                    destinationChip.frame(maxWidth: .infinity, alignment: .leading)
                    shutter
                    flipButton.frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 4)
            .padding(.bottom, 6)
            .frame(maxWidth: .infinity)
            .background(
                LinearGradient(colors: [Color.black.opacity(0), Color.black.opacity(0.8)],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
            )
        }
        .padding(.top, 4)
    }

    private var landscapeControls: some View {
        ZStack {
            VStack(spacing: 4) {
                statusBar
                Spacer(minLength: 0)
                badge
                toast
            }
            HStack {
                tools(vertical: true)
                Spacer(minLength: 0)
                VStack(spacing: 10) {
                    zoomPills(vertical: true)
                    shutter
                    modeSwitch(vertical: true)
                    flipButton
                }
            }
            .padding(.top, 34)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
    }

    // MARK: Pieces

    private var statusBar: some View {
        HStack(spacing: 4) {
            HStack(spacing: 5) {
                Circle()
                    .fill(gimbal.isReady ? Color.green : Color.orange)
                    .frame(width: 7, height: 7)
                Text(gimbalText).lineLimit(1)
            }
            HStack(spacing: 4) {
                Image(systemName: "mic.fill")
                Text(camera.micName).lineLimit(1)
            }
            .opacity(0.85)
            Spacer(minLength: 4)
            RoutePicker().frame(width: 30, height: 44)
            Menu {
                if prompterShown {
                    Button("Script only", systemImage: "text.aligncenter") {
                        model.displayMode = .scriptOnly
                    }
                }
                Button("Hide everything", systemImage: "eye.slash") {
                    model.displayMode = .clear
                }
                Text("Tap anywhere to restore controls.")
            } label: {
                Image(systemName: "eye.slash")
                    .frame(width: 44, height: 44)
            } primaryAction: {
                model.toggleClearView()
            }
            .accessibilityLabel("Hide everything")
            .accessibilityHint("Tap anywhere to restore. Hold for script only.")
            Button { showScript = true } label: {
                Image(systemName: "doc.text").font(.system(size: 16)).frame(width: 44, height: 44)
            }
            Button { showSettings = true } label: {
                Image(systemName: "gearshape").font(.system(size: 16)).frame(width: 44, height: 44)
            }
        }
        .font(.system(size: 12, weight: .medium))
        .buttonStyle(.plain)
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 2)
        .background(Color.black.opacity(0.4), in: Capsule())
        .padding(.horizontal, 10)
    }

    private var gimbalText: String {
        if gimbal.isReady, let battery = gimbal.battery { return "Gimbal \(battery)%" }
        return gimbal.isReady ? "Gimbal" : gimbal.status
    }

    /// Recording timer while filming, otherwise the current format.
    @ViewBuilder
    private var badge: some View {
        if camera.isRecording {
            HStack(spacing: 6) {
                Circle().fill(Color.white).frame(width: 7, height: 7)
                Text(timeText(camera.elapsed)).font(.system(size: 14, weight: .semibold).monospacedDigit())
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color.red, in: Capsule())
        } else {
            Text(camera.formatLabel)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.8))
                .shadow(color: .black.opacity(0.6), radius: 2)
        }
        if model.trackingOn, !model.trackStatus.isEmpty {
            Text(model.trackStatus)
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.black.opacity(0.6), in: Capsule())
        }
    }

    @ViewBuilder
    private var toast: some View {
        if let message = camera.message ?? speech.problem {
            Text(message)
                .font(.system(size: 13, weight: .medium))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 24)
                .onTapGesture {
                    model.displayMode = .controls
                    camera.message = nil
                    speech.problem = nil
                }
                .task(id: message) {
                    try? await Task.sleep(nanoseconds: 4_500_000_000)
                    if !Task.isCancelled {
                        camera.message = nil
                        speech.problem = nil
                    }
                }
        }
    }

    private func tools(vertical: Bool) -> some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 22))
        return layout {
            tool("Track", "face.dashed", model.trackingOn) { model.trackingOn.toggle() }
            tool("Listen", "waveform", speech.isListening) { speech.toggle() }
            tool("Script", "text.alignleft", prompterShown) { prompterShown.toggle() }
            tool("Lock", camera.isLocked ? "lock.fill" : "lock.open", camera.isLocked) {
                camera.setLocked(!camera.isLocked)
            }
        }
    }

    private func tool(_ title: String, _ icon: String, _ isOn: Bool,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(isOn ? Color.black : Color.white)
                    .frame(width: 40, height: 40)
                    .background(isOn ? accent : Color.black.opacity(0.45), in: Circle())
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(isOn ? accent : Color.white.opacity(0.85))
            }
        }
        .buttonStyle(.plain)
    }

    private func zoomPills(vertical: Bool) -> some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
        return layout {
            if camera.lens == .front {
                pill(String(format: "%.1f×", Double(camera.zoom)), selected: true) { camera.setZoom(1) }
            } else {
                pill(camera.lens == .ultraWide ? String(format: "%.1f×", Double(camera.zoom) * 0.5) : "0.5",
                     selected: camera.lens == .ultraWide) {
                    camera.switchLens(.ultraWide)
                    camera.setZoom(1)
                }
                pill(camera.lens == .wide && camera.zoom < 1.95 ? String(format: "%.1f×", Double(camera.zoom)) : "1",
                     selected: camera.lens == .wide && camera.zoom < 1.95) {
                    camera.switchLens(.wide)
                    camera.setZoom(1)
                }
                pill(camera.lens == .wide && camera.zoom >= 1.95 ? String(format: "%.1f×", Double(camera.zoom)) : "2",
                     selected: camera.lens == .wide && camera.zoom >= 1.95) {
                    camera.switchLens(.wide)
                    camera.setZoom(2)
                }
            }
        }
        .padding(3)
        .background(Color.black.opacity(0.4), in: Capsule())
    }

    private func pill(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: selected ? 12 : 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(selected ? accent : Color.white)
                .frame(width: selected ? 40 : 32, height: selected ? 40 : 32)
                .background(Color.black.opacity(selected ? 0.55 : 0.25), in: Circle())
        }
        .buttonStyle(.plain)
    }

    private func modeSwitch(vertical: Bool) -> some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 18))
        return layout {
            modeLabel("PHOTO", .photo)
            modeLabel("VIDEO", .video)
        }
        .disabled(camera.isRecording)
    }

    private func modeLabel(_ title: String, _ mode: CaptureMode) -> some View {
        Button { camera.setMode(mode) } label: {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(camera.mode == mode ? accent : Color.white.opacity(0.85))
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
    }

    private var shutter: some View {
        Button { camera.shutterPressed() } label: {
            ZStack {
                Circle().stroke(Color.white, lineWidth: 4).frame(width: 66, height: 66)
                if camera.mode == .photo {
                    Circle().fill(Color.white).frame(width: 54, height: 54)
                } else {
                    RoundedRectangle(cornerRadius: camera.isRecording ? 6 : 27)
                        .fill(Color.red)
                        .frame(width: camera.isRecording ? 26 : 54, height: camera.isRecording ? 26 : 54)
                }
            }
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.15), value: camera.isRecording)
    }

    private var flipButton: some View {
        Button {
            camera.switchLens(camera.lens == .front ? .wide : .front)
        } label: {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 17, weight: .medium))
                .frame(width: 44, height: 44)
                .background(Color.black.opacity(0.45), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(camera.isRecording)
        .opacity(camera.isRecording ? 0.4 : 1)
    }

    private var destinationChip: some View {
        let missing = camera.freeSpaceLabel == "not connected"
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Image(systemName: camera.usesExternalFolder ? "externaldrive.fill" : "iphone")
                Text(camera.destinationLabel).lineLimit(1)
            }
            .font(.system(size: 11, weight: .semibold))
            Text(camera.freeSpaceLabel)
                .font(.system(size: 10))
                .opacity(0.8)
        }
        .foregroundStyle(missing ? Color.orange : Color.white)
    }

    private func timeText(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        return String(format: "%02d:%02d:%02d", total / 3600, (total / 60) % 60, total % 60)
    }
}

/// The scrolling script. The current line is bright, spoken lines dim.
struct TeleprompterView: View {
    var centered = false
    @ObservedObject private var prompter = AppModel.shared.prompter
    @AppStorage("prompterFont") private var fontSize = 26.0
    @AppStorage("prompterMirror") private var mirrored = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(prompter.chunks) { chunk in
                        Text(chunk.text)
                            .font(.system(size: fontSize, weight: .semibold))
                            .foregroundStyle(color(for: chunk))
                            .multilineTextAlignment(centered ? .center : .leading)
                            .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
                            .contentShape(Rectangle())
                            .id(chunk.id)
                            .onTapGesture { prompter.position = chunk.range.lowerBound }
                    }
                    Color.clear.frame(height: 400)
                }
                .padding(.horizontal, 12)
                .padding(.top, 5)
            }
            .onAppear { proxy.scrollTo(prompter.currentChunk, anchor: .top) }
            .onChange(of: prompter.currentChunk) { _, newValue in
                withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(newValue, anchor: .top) }
            }
        }
        .scaleEffect(x: mirrored ? -1 : 1, y: 1)
    }

    private func color(for chunk: ScriptChunk) -> Color {
        let current = prompter.currentChunk
        if chunk.id == current { return .white }
        return chunk.id < current ? .white.opacity(0.3) : .white.opacity(0.7)
    }
}
