import SwiftUI

struct ContentView: View {
    @ObservedObject private var model = AppModel.shared
    @ObservedObject private var camera = AppModel.shared.camera
    @ObservedObject private var speech = AppModel.shared.speech
    @ObservedObject private var gimbal = AppModel.shared.gimbal

    @AppStorage("prompterShown") private var prompterShown = true
    @AppStorage("prompterPlacement") private var placement = "top"
    @AppStorage("framingGuides") private var framingGuides = true

    @State private var showScript = false
    @State private var showSettings = false

    var body: some View {
        ZStack {
            GeometryReader { geo in
                CameraPreview(camera: camera, fill: !camera.openGate)
                    .onTapGesture { point in
                        guard model.trackingOn, geo.size.width > 0, geo.size.height > 0 else { return }
                        model.target = CGPoint(x: point.x / geo.size.width, y: point.y / geo.size.height)
                    }
                    .overlay { trackingOverlay(size: geo.size) }
                    .overlay { guideOverlay(size: geo.size) }
            }
            .ignoresSafeArea()

            if prompterShown { prompterPanel }

            VStack(spacing: 8) {
                topBar
                Spacer()
                if let message = camera.message ?? speech.problem {
                    Text(message)
                        .font(.footnote)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.7), in: Capsule())
                        .onTapGesture {
                            camera.message = nil
                            speech.problem = nil
                        }
                }
                bottomBar
            }
            .padding(10)
        }
        .foregroundStyle(.white)
        .onAppear { camera.start() }
        .sheet(isPresented: $showScript) { ScriptEditor() }
        .sheet(isPresented: $showSettings) { SettingsView() }
    }

    // MARK: Overlays

    @ViewBuilder
    private func trackingOverlay(size: CGSize) -> some View {
        if model.trackingOn {
            ZStack {
                if let face = camera.faceRect {
                    Rectangle()
                        .stroke(.yellow, lineWidth: 2)
                        .frame(width: face.width * size.width, height: face.height * size.height)
                        .position(x: face.midX * size.width, y: face.midY * size.height)
                }
                Image(systemName: "plus")
                    .font(.title2)
                    .foregroundStyle(.green)
                    .position(x: model.target.x * size.width, y: model.target.y * size.height)
            }
            .allowsHitTesting(false)
        }
    }

    /// In full-sensor mode, outlines the 16:9 and 9:16 cuts inside the recorded frame.
    @ViewBuilder
    private func guideOverlay(size: CGSize) -> some View {
        if camera.openGate, framingGuides, size.width > 0, size.height > 0 {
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
            .stroke(color.opacity(0.9), lineWidth: 1.5)
            .frame(width: width, height: height)
            .overlay(alignment: .topLeading) {
                Text(label)
                    .font(.caption2.bold())
                    .foregroundStyle(color)
                    .padding(4)
            }
            .position(x: frame.midX, y: frame.midY)
    }

    private var prompterPanel: some View {
        GeometryReader { geo in
            let alignment: Alignment = placement == "left" ? .leading : (placement == "right" ? .trailing : .top)
            let width = placement == "top" ? geo.size.width : geo.size.width * 0.45
            let height = placement == "top" ? geo.size.height * 0.4 : geo.size.height
            ZStack(alignment: alignment) {
                Color.clear
                TeleprompterView()
                    .frame(width: width, height: height)
                    .background(.black.opacity(0.45))
            }
        }
    }

    // MARK: Bars

    private var topBar: some View {
        HStack(spacing: 6) {
            chip(gimbalText, systemImage: "dot.radiowaves.left.and.right", active: gimbal.isReady)
            chip(camera.micName, systemImage: "mic", active: true)
            chip("\(camera.destinationLabel) \(camera.freeSpaceLabel)", systemImage: "externaldrive",
                 active: camera.freeSpaceLabel != "not connected")
            Spacer(minLength: 0)
            RoutePicker().frame(width: 34, height: 34)
            Button { showScript = true } label: { Image(systemName: "text.alignleft").frame(width: 34, height: 34) }
            Button { showSettings = true } label: { Image(systemName: "gearshape").frame(width: 34, height: 34) }
        }
        .font(.caption)
    }

    private var gimbalText: String {
        if gimbal.isReady, let battery = gimbal.battery { return "Gimbal \(battery)%" }
        return gimbal.isReady ? "Gimbal" : gimbal.status
    }

    private func chip(_ text: String, systemImage: String, active: Bool) -> some View {
        Label(text, systemImage: systemImage)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.black.opacity(0.55), in: Capsule())
            .foregroundStyle(active ? Color.white : Color.orange)
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                toggleButton("Track", systemImage: "face.dashed", isOn: model.trackingOn) {
                    model.trackingOn.toggle()
                }
                toggleButton("Listen", systemImage: "waveform", isOn: speech.isListening) {
                    speech.toggle()
                }
                toggleButton("Script", systemImage: "text.below.photo", isOn: prompterShown) {
                    prompterShown.toggle()
                }
                toggleButton("Lock", systemImage: "lock", isOn: camera.isLocked) {
                    camera.setLocked(!camera.isLocked)
                }
                Spacer(minLength: 0)
                Text(camera.formatLabel)
                    .font(.caption2)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.55), in: Capsule())
            }
            HStack {
                Picker("Lens", selection: Binding(get: { camera.lens }, set: { camera.switchLens($0) })) {
                    ForEach(Lens.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 170)
                .disabled(camera.isRecording)

                Spacer(minLength: 0)
                recordButton
                Spacer(minLength: 0)

                HStack(spacing: 4) {
                    Button { camera.setZoom(camera.zoom / 1.25) } label: {
                        Image(systemName: "minus.circle").font(.title2)
                    }
                    Text(String(format: "%.1f×", Double(camera.zoom)))
                        .font(.callout.monospacedDigit())
                        .frame(width: 48)
                    Button { camera.setZoom(camera.zoom * 1.25) } label: {
                        Image(systemName: "plus.circle").font(.title2)
                    }
                }
                .frame(width: 170, alignment: .trailing)
            }
        }
    }

    private var recordButton: some View {
        VStack(spacing: 4) {
            if camera.isRecording {
                Text(timeText(camera.elapsed))
                    .font(.callout.monospacedDigit())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(.red, in: Capsule())
            }
            Button { camera.toggleRecording() } label: {
                ZStack {
                    Circle().stroke(.white, lineWidth: 4).frame(width: 68, height: 68)
                    RoundedRectangle(cornerRadius: camera.isRecording ? 6 : 28)
                        .fill(.red)
                        .frame(width: camera.isRecording ? 28 : 56, height: camera.isRecording ? 28 : 56)
                }
            }
        }
    }

    private func toggleButton(_ title: String, systemImage: String, isOn: Bool,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(isOn ? Color.yellow.opacity(0.9) : Color.black.opacity(0.55), in: Capsule())
                .foregroundStyle(isOn ? Color.black : Color.white)
        }
    }

    private func timeText(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        return String(format: "%02d:%02d:%02d", total / 3600, (total / 60) % 60, total % 60)
    }
}

/// The scrolling script. The current line is bright, spoken lines dim.
struct TeleprompterView: View {
    @ObservedObject private var prompter = AppModel.shared.prompter
    @AppStorage("prompterFont") private var fontSize = 34.0
    @AppStorage("prompterMirror") private var mirrored = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(prompter.chunks) { chunk in
                        Text(chunk.text)
                            .font(.system(size: fontSize, weight: .semibold))
                            .foregroundStyle(color(for: chunk))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .id(chunk.id)
                            .onTapGesture { prompter.position = chunk.range.lowerBound }
                    }
                    Color.clear.frame(height: 400)
                }
                .padding(12)
            }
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
