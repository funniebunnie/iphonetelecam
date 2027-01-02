import Foundation
import CoreBluetooth
import UIKit

/// Talks to an Insta360 Flow gimbal over Bluetooth LE.
///
/// The gimbal accepts one connection at a time, so the Insta360 app must be
/// closed. Once a gimbal has been found it is remembered, and the app reconnects
/// by itself whenever the gimbal powers on.
final class GimbalClient: NSObject, ObservableObject {
    @Published var status = "Bluetooth starting"
    @Published var isReady = false
    @Published var name: String?
    @Published var battery: Int?
    @Published var modeName = ""
    @Published var flags: [String] = []
    @Published var log: [String] = []

    /// Called on the main queue for every physical-control event: (cmd, frame, payload).
    var onEvent: ((UInt8, UInt8, [UInt8]) -> Void)?

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var characteristic: CBCharacteristic?
    private var heartbeatTimer: Timer?
    private var handshakeSent = false
    private let savedKey = "gimbalPeripheralID"

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
        note(GimbalProtocol.selfTest() ? "Protocol self-test passed" : "PROTOCOL SELF-TEST FAILED")
        // Record when the app leaves the screen: iOS pauses Bluetooth for apps
        // in the background, which makes the gimbal drop the link.
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil,
                           queue: .main) { [weak self] _ in self?.note("App went to the background") }
        center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil,
                           queue: .main) { [weak self] _ in
            self?.resumeConnection()
        }
    }

    // Shortcuts may foreground a running app. Keep an existing link or pending
    // Core Bluetooth connection intact, and resume discovery only when idle.
    private func resumeConnection() {
        note("App came back to the screen")
        guard central.state == .poweredOn, !central.isScanning else { return }
        if let current = peripheral, current.state != .disconnected { return }
        teardown()
        startLooking()
    }

    // MARK: Commands

    func joystick(pan: Int, tilt: Int) { send(GimbalProtocol.joystick(pan: pan, tilt: tilt)) }
    func recenter() { send(GimbalProtocol.recenter()) }
    func vibrate() { send(GimbalProtocol.vibrate()) }

    func forgetAndRescan() {
        UserDefaults.standard.removeObject(forKey: savedKey)
        if let p = peripheral { central.cancelPeripheralConnection(p) }
        teardown()
        peripheral = nil
        startLooking()
    }

    private func send(_ bytes: [UInt8]) {
        guard let p = peripheral, let c = characteristic, p.state == .connected else { return }
        let type: CBCharacteristicWriteType =
            c.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        p.writeValue(Data(bytes), for: c, type: type)
    }

    // MARK: Connection

    private func startLooking() {
        guard central.state == .poweredOn else { return }
        // If iOS itself already holds a link to the gimbal (it is paired in
        // Bluetooth settings), it will not show up in a scan; pick it up directly.
        let held = central.retrieveConnectedPeripherals(
            withServices: [CBUUID(string: GimbalProtocol.serviceID)])
        if let existing = held.first {
            note("Using gimbal already connected to this phone")
            status = "Connecting"
            connect(existing)
            return
        }
        if let saved = UserDefaults.standard.string(forKey: savedKey),
           let id = UUID(uuidString: saved),
           let known = central.retrievePeripherals(withIdentifiers: [id]).first {
            note("Waiting for remembered gimbal")
            status = "Waiting for gimbal"
            connect(known)
            return
        }
        status = "Scanning"
        note("Scanning for a Flow gimbal")
        central.scanForPeripherals(withServices: nil, options: nil)
    }

    private func connect(_ p: CBPeripheral) {
        peripheral = p
        p.delegate = self
        // A pending connection never times out, so this also covers
        // "gimbal is off right now, connect when it powers on".
        central.connect(p, options: nil)
    }

    private func teardown() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        characteristic = nil
        handshakeSent = false
        isReady = false
        battery = nil
        modeName = ""
        flags = []
    }

    private func beginSession() {
        guard !handshakeSent else { return }
        handshakeSent = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.send(GimbalProtocol.shakeHand(step: 0))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            self?.send(GimbalProtocol.shakeHand(step: 1))
        }
        // Some firmware never acknowledges the handshake, so carry on regardless.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.sessionLive(acknowledged: false)
        }
    }

    private func sessionLive(acknowledged: Bool) {
        guard characteristic != nil, heartbeatTimer == nil else { return }
        note(acknowledged ? "Handshake acknowledged" : "No handshake reply; continuing anyway")
        send(GimbalProtocol.enableEvents())
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.send(GimbalProtocol.heartbeat())
        }
        isReady = true
        status = "Connected"
    }

    private func handle(_ packet: GimbalPacket) {
        switch packet.cmd {
        case GimbalCmd.shakeHand:
            sessionLive(acknowledged: true)
        case GimbalCmd.deviceStatus:
            if let level = packet.payload.first { battery = Int(level) }
            readStatus(packet.payload)
        case 160...168:
            // Raw joystick values arrive ten times a second; keep them out of the log.
            if !(packet.cmd == GimbalCmd.joystick && packet.frame == 21) {
                note("Event cmd \(packet.cmd) frame \(packet.frame)")
            }
            onEvent?(packet.cmd, packet.frame, packet.payload)
        default:
            break
        }
    }

    /// Decodes the once-a-second status report so problems like "not balanced"
    /// or "motor stalled" are visible in Settings.
    private func readStatus(_ payload: [UInt8]) {
        let modes = ["Auto", "Follow", "Pitch lock", "FPV", "Lock"]
        if payload.count > 1 {
            let index = Int(payload[1])
            modeName = index < modes.count ? modes[index] : "Mode \(index)"
        }
        let byte2 = ["pan at limit", "motor stalled", "charging", "phone mounted",
                     "too hot", "not balanced", "sport mode", "asleep"]
        let byte3 = ["too cold", "tilt at limit", "landscape", "motion type", "roll mode", "AI tracker"]
        var found: [String] = []
        if payload.count > 2 {
            for (bit, name) in byte2.enumerated() where payload[2] & (1 << UInt8(bit)) != 0 { found.append(name) }
        }
        if payload.count > 3 {
            for (bit, name) in byte3.enumerated() where payload[3] & (1 << UInt8(bit)) != 0 { found.append(name) }
        }
        if found != flags { flags = found }
    }

    private func note(_ text: String) {
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        log.append("\(stamp)  \(text)")
        if log.count > 200 { log.removeFirst(log.count - 200) }
    }
}

extension GimbalClient: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            startLooking()
        case .unauthorized:
            status = "Bluetooth permission needed"
        case .poweredOff:
            status = "Bluetooth is off"
            teardown()
        default:
            status = "Bluetooth unavailable"
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard central.isScanning else { return }
        let advertised = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        guard let found = peripheral.name ?? advertised else { return }
        let lower = found.lowercased()
        guard lower.contains("flow") || lower.contains("insta") else { return }
        note("Found \(found)")
        central.stopScan()
        status = "Connecting"
        connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard self.peripheral === peripheral else { return }
        name = peripheral.name
        note("Connected to \(peripheral.name ?? "gimbal")")
        status = "Starting session"
        UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: savedKey)
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        guard self.peripheral === peripheral else { return }
        note("Connect failed: \(error?.localizedDescription ?? "unknown")")
        teardown()
        central.connect(peripheral, options: nil)
        status = "Waiting for gimbal"
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        guard self.peripheral === peripheral else { return }
        note("Disconnected: \(error?.localizedDescription ?? "no reason given")")
        teardown()
        status = "Waiting for gimbal"
        central.connect(peripheral, options: nil)
    }
}

extension GimbalClient: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        for service in peripheral.services ?? [] {
            note("Service \(service.uuid.uuidString)")
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        for c in service.characteristics ?? [] {
            note("  Characteristic \(c.uuid.uuidString) props \(c.properties.rawValue)")
            if c.uuid == CBUUID(string: GimbalProtocol.characteristicID), characteristic == nil {
                characteristic = c
                peripheral.setNotifyValue(true, for: c)
            }
        }
        if service.uuid == CBUUID(string: GimbalProtocol.serviceID), characteristic == nil {
            note("Control characteristic missing; this model may use a different protocol")
            status = "Gimbal not recognised"
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            note("Subscribe failed: \(error.localizedDescription)")
            return
        }
        beginSession()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard let data = characteristic.value else { return }
        for packet in GimbalProtocol.parse([UInt8](data)) { handle(packet) }
    }
}
