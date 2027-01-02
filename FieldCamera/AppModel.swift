import SwiftUI
import Combine

/// What a gimbal button can be set to do.
enum GimbalAction: String, CaseIterable, Identifiable {
    case none, shutter, tracking, recenter, mode, flip, listen, script, lock, clearView
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return "Nothing"
        case .shutter: return "Take photo / record"
        case .tracking: return "Face tracking on/off"
        case .recenter: return "Recenter gimbal"
        case .mode: return "Photo / video"
        case .flip: return "Front / back camera"
        case .listen: return "Voice following on/off"
        case .script: return "Show / hide script"
        case .clearView: return "Hide / restore controls"
        case .lock: return "Lock focus and exposure"
        }
    }
}

/// One press of one gimbal control, and what it does unless changed in Settings.
struct GimbalBinding: Identifiable {
    let cmd: UInt8
    let frame: UInt8
    let label: String
    let fallback: GimbalAction
    var id: String { "gimbalMap.\(cmd).\(frame)" }

    var action: GimbalAction {
        guard let saved = UserDefaults.standard.string(forKey: id),
              let action = GimbalAction(rawValue: saved) else { return fallback }
        return action
    }

    static let all: [GimbalBinding] = [
        GimbalBinding(cmd: GimbalCmd.shutter, frame: 0, label: "Shutter, single press", fallback: .shutter),
        GimbalBinding(cmd: GimbalCmd.shutter, frame: 1, label: "Shutter, double press", fallback: .none),
        GimbalBinding(cmd: GimbalCmd.trigger, frame: 0, label: "Trigger, single press", fallback: .tracking),
        GimbalBinding(cmd: GimbalCmd.trigger, frame: 1, label: "Trigger, double press", fallback: .recenter),
        GimbalBinding(cmd: GimbalCmd.trigger, frame: 2, label: "Trigger, triple press", fallback: .none),
        GimbalBinding(cmd: GimbalCmd.switchButton, frame: 0, label: "Switch, single press", fallback: .mode),
        GimbalBinding(cmd: GimbalCmd.switchButton, frame: 1, label: "Switch, double press", fallback: .flip),
        GimbalBinding(cmd: GimbalCmd.mButton, frame: 0, label: "M button, single press", fallback: .none),
        GimbalBinding(cmd: GimbalCmd.mButton, frame: 1, label: "M button, double press", fallback: .none),
    ]
}

/// Wires the camera, teleprompter, speech and gimbal together. Shared between
/// the phone screen and an external display.
final class AppModel: ObservableObject {
    static let shared = AppModel()

    let camera = CameraManager()
    let prompter = Teleprompter()
    let speech = SpeechFollower()
    let gimbal = GimbalClient()

    enum DisplayMode { case controls, scriptOnly, clear }
    @Published var displayMode: DisplayMode = .controls
    func toggleClearView() { displayMode = displayMode == .controls ? .clear : .controls }

    @Published var trackingOn = false {
        didSet { if !trackingOn { stopMotion() } }
    }
    /// Where the face should sit in the frame, each axis 0...1.
    @Published var target = CGPoint(x: 0.5, y: 0.4)
    /// Plain-language line about what tracking is doing right now.
    @Published var trackStatus = ""

    private var trackTimer: Timer?
    private var zoomTimer: Timer?
    private var moving = false

    private init() {
        camera.onAudioSample = { [speech] buffer in speech.append(buffer) }
        speech.onWords = { [prompter] words in prompter.hear(words) }
        gimbal.onEvent = { [weak self] cmd, frame, _ in self?.handleGimbal(cmd: cmd, frame: frame) }
        trackTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.trackTick()
        }
    }

    // MARK: Gimbal buttons

    /// Shows which gimbal control the app thinks was pressed, so the mapping
    /// can be checked by eye.
    private func announce(cmd: UInt8, frame: UInt8) {
        let controls: [UInt8: String] = [
            GimbalCmd.shutter: "Shutter", GimbalCmd.trigger: "Trigger",
            GimbalCmd.switchButton: "Switch", GimbalCmd.mButton: "M button",
            GimbalCmd.unknown163: "Unidentified control (163)",
        ]
        let presses: [UInt8: String] = [0: "single press", 1: "double press", 2: "triple press", 3: "long press"]
        guard UserDefaults.standard.bool(forKey: "showGimbalPresses"),
              let control = controls[cmd], let press = presses[frame] else { return }
        camera.message = "Gimbal: \(control), \(press)"
    }

    private func handleGimbal(cmd: UInt8, frame: UInt8) {
        announce(cmd: cmd, frame: frame)
        if let binding = GimbalBinding.all.first(where: { $0.cmd == cmd && $0.frame == frame }) {
            perform(binding.action)
            return
        }
        switch (cmd, frame) {
        case (GimbalCmd.dial, GimbalEvent.dialCWSingle):
            camera.setZoom(camera.zoom * 1.08)
        case (GimbalCmd.dial, GimbalEvent.dialCCWSingle):
            camera.setZoom(camera.zoom / 1.08)
        case (GimbalCmd.dial, GimbalEvent.dialCWStart):
            startZoomRamp(1.03)
        case (GimbalCmd.dial, GimbalEvent.dialCCWStart):
            startZoomRamp(1 / 1.03)
        case (GimbalCmd.dial, GimbalEvent.dialCWStop), (GimbalCmd.dial, GimbalEvent.dialCCWStop):
            stopZoomRamp()
        default:
            break
        }
    }

    private func perform(_ action: GimbalAction) {
        switch action {
        case .none:
            break
        case .shutter:
            camera.shutterPressed()
        case .tracking:
            trackingOn.toggle()
        case .recenter:
            gimbal.recenter()
        case .mode:
            camera.setMode(camera.mode == .photo ? .video : .photo)
        case .flip:
            camera.switchLens(camera.lens == .front ? .wide : .front)
        case .listen:
            speech.toggle()
        case .script:
            let defaults = UserDefaults.standard
            let shown = (defaults.object(forKey: "prompterShown") as? Bool) ?? true
            defaults.set(!shown, forKey: "prompterShown")
        case .clearView:
            toggleClearView()
        case .lock:
            camera.setLocked(!camera.isLocked)
        }
    }

    private func startZoomRamp(_ step: CGFloat) {
        stopZoomRamp()
        zoomTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.camera.setZoom(self.camera.zoom * step)
        }
        // Safety net in case the "stop" event is lost.
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self, weak timer = zoomTimer] in
            if let timer, timer === self?.zoomTimer { self?.stopZoomRamp() }
        }
    }

    private func stopZoomRamp() {
        zoomTimer?.invalidate()
        zoomTimer = nil
    }

    // MARK: Face tracking

    private func stopMotion() {
        if moving {
            gimbal.joystick(pan: 0, tilt: 0)
            moving = false
        }
    }

    /// Steers the gimbal so the detected face moves toward the target point.
    private func report(_ text: String) {
        if trackStatus != text { trackStatus = text }
    }

    private func trackTick() {
        guard trackingOn else {
            stopMotion()
            return
        }
        guard gimbal.isReady else {
            report("Tracking: gimbal not connected")
            stopMotion()
            return
        }
        guard let face = camera.faceRect, Date().timeIntervalSince(camera.faceSeenAt) < 0.5 else {
            report("Tracking: no face found")
            stopMotion()
            return
        }
        let defaults = UserDefaults.standard
        let storedGain = defaults.double(forKey: "trackGain")
        let gain = storedGain > 0 ? storedGain : 140

        var errorX = Double(face.midX - target.x)
        var errorY = Double(face.midY - target.y)
        if abs(errorX) < 0.05 { errorX = 0 }
        if abs(errorY) < 0.05 { errorY = 0 }

        // Face right of target -> pan right. Face below target -> tilt down.
        var pan = Int(max(-70, min(70, errorX * gain)))
        var tilt = Int(max(-70, min(70, -errorY * gain)))
        if defaults.bool(forKey: "invertPan") { pan = -pan }
        if defaults.bool(forKey: "invertTilt") { tilt = -tilt }

        if pan == 0 && tilt == 0 {
            report("Tracking: face is on target")
            stopMotion()
        } else {
            let sideways = pan == 0 ? "" : (pan > 0 ? "right \(pan)" : "left \(-pan)")
            let vertical = tilt == 0 ? "" : (tilt > 0 ? "up \(tilt)" : "down \(-tilt)")
            report("Tracking: moving " + [sideways, vertical].filter { !$0.isEmpty }.joined(separator: ", "))
            gimbal.joystick(pan: pan, tilt: tilt)
            moving = true
        }
    }
}
