import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var camera = AppModel.shared.camera
    @ObservedObject private var gimbal = AppModel.shared.gimbal
    @ObservedObject private var external = ExternalDisplayState.shared

    @AppStorage("prompterFont") private var fontSize = 26.0
    @AppStorage("prompterPlacement") private var placement = "left"
    @AppStorage("prompterMirror") private var mirrored = false
    @AppStorage("invertPan") private var invertPan = false
    @AppStorage("invertTilt") private var invertTilt = false
    @AppStorage("trackGain") private var trackGain = 140.0
    @AppStorage("externalMode") private var externalMode = "camera"
    @AppStorage("externalTurns") private var externalTurns = 0
    @AppStorage("externalMirror") private var externalMirror = false

    @AppStorage("framingGuides") private var framingGuides = true
    @AppStorage("saveToPhotos") private var saveToPhotos = true
    @AppStorage("showGimbalPresses") private var showGimbalPresses = false

    @State private var pickingFolder = false
    @State private var mapVersion = 0

    var body: some View {
        NavigationStack {
            Form {
                Section("Recording") {
                    LabeledContent("Saving to", value: "\(camera.destinationLabel) \(camera.freeSpaceLabel)")
                    Button("Choose a folder on an external drive") { pickingFolder = true }
                    if camera.usesExternalFolder {
                        Button("Use iPhone storage instead") { camera.useInternalStorage() }
                    }
                    Toggle("Save videos to Photos", isOn: $saveToPhotos)
                        .disabled(camera.usesExternalFolder)
                    LabeledContent("Format", value: camera.formatLabel)
                    Toggle("Record full sensor (for 16:9 and 9:16 from one take)",
                           isOn: Binding(get: { camera.openGate }, set: { camera.setOpenGate($0) }))
                        .disabled(camera.isRecording)
                    Toggle("Show 16:9 and 9:16 guides", isOn: $framingGuides)
                    LabeledContent("Microphone", value: camera.micName)
                    VStack(alignment: .leading) {
                        Text(String(format: "Exposure %+.1f", camera.exposureBias))
                        Slider(value: Binding(get: { Double(camera.exposureBias) },
                                              set: { camera.setExposureBias(Float($0)) }),
                               in: -3...3)
                    }
                }

                Section("Teleprompter") {
                    Picker("Landscape position", selection: $placement) {
                        Text("Top").tag("top")
                        Text("Left").tag("left")
                        Text("Right").tag("right")
                    }
                    VStack(alignment: .leading) {
                        Text("Text size \(Int(fontSize))")
                        Slider(value: $fontSize, in: 18...72)
                    }
                    Toggle("Mirror text", isOn: $mirrored)
                }

                Section("Second screen") {
                    LabeledContent("Status", value: external.isConnected ? "Connected" : "Not connected")
                    Picker("Show", selection: $externalMode) {
                        Text("Camera").tag("camera")
                        Text("Script").tag("script")
                        Text("Camera + script").tag("both")
                    }
                    Stepper("Rotate \(externalTurns * 90)°", value: $externalTurns, in: 0...3)
                    Toggle("Mirror picture", isOn: $externalMirror)
                }

                FlowLaunchSection(recording: camera.isRecording)

                Section("Gimbal") {
                    LabeledContent("Status", value: gimbal.status)
                    if let name = gimbal.name { LabeledContent("Device", value: name) }
                    if gimbal.isReady {
                        LabeledContent("Mode", value: gimbal.modeName)
                        LabeledContent("Reports", value: gimbal.flags.isEmpty ? "nothing unusual" : gimbal.flags.joined(separator: ", "))
                    }
                    Button("Vibrate (connection test)") { gimbal.vibrate() }.disabled(!gimbal.isReady)
                    Button("Recenter") { gimbal.recenter() }.disabled(!gimbal.isReady)
                    Button("Forget gimbal and scan again") { gimbal.forgetAndRescan() }
                    Toggle("Show each button press on screen", isOn: $showGimbalPresses)
                    Toggle("Reverse pan when tracking", isOn: $invertPan)
                    Toggle("Reverse tilt when tracking", isOn: $invertTilt)
                    VStack(alignment: .leading) {
                        Text("Tracking speed \(Int(trackGain))")
                        Slider(value: $trackGain, in: 40...300)
                    }
                }

                Section {
                    ForEach(GimbalBinding.all) { binding in
                        Picker(binding.label, selection: Binding<GimbalAction>(
                            get: {
                                _ = mapVersion
                                return binding.action
                            },
                            set: { newValue in
                                UserDefaults.standard.set(newValue.rawValue, forKey: binding.id)
                                mapVersion += 1
                            })) {
                            ForEach(GimbalAction.allCases) { action in
                                Text(action.title).tag(action)
                            }
                        }
                    }
                } header: {
                    Text("Gimbal buttons")
                } footer: {
                    Text("The zoom wheel always zooms. The gimbal may also do its own thing for some presses, such as the M button changing its mode.")
                }

                Section("Camera formats this phone offers") {
                    Button("List formats for the current lens") { camera.loadFormatList() }
                    ForEach(camera.formatList, id: \.self) { line in
                        Text(line).font(.caption.monospaced())
                    }
                    if !camera.formatList.isEmpty {
                        Button("Copy list") {
                            UIPasteboard.general.string = camera.formatList.joined(separator: "\n")
                        }
                    }
                }

                Section("Gimbal log") {
                    if gimbal.log.isEmpty {
                        Text("Nothing yet").foregroundStyle(.secondary)
                    }
                    ForEach(Array(gimbal.log.suffix(60).enumerated()), id: \.offset) { _, line in
                        Text(line).font(.caption.monospaced())
                    }
                    Button("Copy log") { UIPasteboard.general.string = gimbal.log.joined(separator: "\n") }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { camera.setExternalFolder(url) }
            }
            .onAppear { camera.refreshDestinationLabel() }
        }
    }
}

struct ScriptEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var prompter = AppModel.shared.prompter
    @State private var draft = ""
    @State private var importing = false
    @State private var importProblem: String?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button("Paste") {
                        if let text = UIPasteboard.general.string { draft = text }
                    }
                    Button("Import file") { importing = true }
                    Spacer()
                    Button("Clear", role: .destructive) { draft = "" }
                }
                .buttonStyle(.bordered)
                if let importProblem {
                    Text(importProblem).font(.footnote).foregroundStyle(.orange)
                }
                TextEditor(text: $draft)
                    .font(.body)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.4)))
            }
            .padding()
            .navigationTitle("Script")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Use script") {
                        prompter.script = draft
                        prompter.restart()
                        dismiss()
                    }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .text]) { result in
                guard case .success(let url) = result else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let text = try? String(contentsOf: url, encoding: .utf8) {
                    draft = text
                    importProblem = nil
                } else {
                    importProblem = "That file couldn't be read as plain text. Word and PDF import aren't built yet; paste the text instead."
                }
            }
            .onAppear { draft = prompter.script }
        }
    }
}

/// What the second screen shows: a clean camera feed, the script, or both.
struct ExternalDisplayView: View {
    @ObservedObject private var camera = AppModel.shared.camera
    @AppStorage("externalMode") private var mode = "camera"
    @AppStorage("externalTurns") private var turns = 0
    @AppStorage("externalMirror") private var mirror = false

    var body: some View {
        GeometryReader { geo in
            let sideways = turns % 2 == 1
            let width = sideways ? geo.size.height : geo.size.width
            let height = sideways ? geo.size.width : geo.size.height
            ZStack {
                Color.black
                content
                    .frame(width: width, height: height)
                    .scaleEffect(x: mirror ? -1 : 1, y: 1)
                    .rotationEffect(.degrees(Double(turns) * 90))
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
        .foregroundStyle(.white)
    }

    @ViewBuilder
    private var content: some View {
        switch mode {
        case "script":
            TeleprompterView()
        case "both":
            ZStack(alignment: .top) {
                CameraPreview(camera: camera, isMain: false)
                TeleprompterView()
                    .frame(maxHeight: .infinity, alignment: .top)
                    .background(.black.opacity(0.4))
            }
        default:
            CameraPreview(camera: camera, isMain: false)
        }
    }
}
