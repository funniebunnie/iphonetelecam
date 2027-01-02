import SwiftUI
import Combine

/// Wires the camera, teleprompter, speech and gimbal together. Shared between
/// the phone screen and an external display.
final class AppModel: ObservableObject {
    static let shared = AppModel()

    let camera = CameraManager()
    let prompter = Teleprompter()
    let speech = SpeechFollower()
    let gimbal = GimbalClient()

    @Published var trackingOn = false {
        didSet { if !trackingOn { stopMotion() } }
    }
    /// Where the face should sit in the frame, each axis 0...1.
    @Published var target = CGPoint(x: 0.5, y: 0.4)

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
        switch (cmd, frame) {
        case (GimbalCmd.shutter, GimbalEvent.singleClick):
            camera.shutterPressed()
        case (GimbalCmd.trigger, GimbalEvent.singleClick):
            trackingOn.toggle()
        case (GimbalCmd.trigger, GimbalEvent.doubleClick):
            gimbal.recenter()
        case (GimbalCmd.switchButton, GimbalEvent.singleClick):
            camera.setMode(camera.mode == .photo ? .video : .photo)
        case (GimbalCmd.switchButton, GimbalEvent.doubleClick):
            camera.switchLens(camera.lens == .front ? .wide : .front)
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
    private func trackTick() {
        guard trackingOn, gimbal.isReady else {
            stopMotion()
            return
        }
        guard let face = camera.faceRect, Date().timeIntervalSince(camera.faceSeenAt) < 0.5 else {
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
            stopMotion()
        } else {
            gimbal.joystick(pan: pan, tilt: tilt)
            moving = true
        }
    }
}
