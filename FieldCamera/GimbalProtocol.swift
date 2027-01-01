import Foundation

/// Wire protocol for Insta360 Flow gimbals over Bluetooth LE.
///
/// Ported from the MIT-licensed insta360-flow-pro2 project
/// (https://github.com/utkinnyc/insta360-flow-pro2), which was measured on a
/// Flow 2 Pro. Whether the regular Flow 2 speaks the same protocol is untested.
///
/// Frame: A5 | cmd | frame | len | payload[len] | crc_lo | crc_hi
/// The CRC also covers one extra byte (cmd ^ 0xFF) that is not transmitted.
struct GimbalPacket {
    let cmd: UInt8
    let frame: UInt8
    let payload: [UInt8]
}

enum GimbalCmd {
    static let shakeHand: UInt8 = 48
    static let deviceStatus: UInt8 = 52
    static let zoomScale: UInt8 = 53
    static let backCenter: UInt8 = 54
    static let vibration: UInt8 = 55
    static let virtualRC: UInt8 = 102
    static let heartbeat: UInt8 = 176
    static let eventEnable: UInt8 = 177

    // Notifications from the gimbal's physical controls.
    // Names below follow what each control sent on a real Flow 2 (non-Pro).
    static let switchButton: UInt8 = 160
    static let shutter: UInt8 = 161
    static let trigger: UInt8 = 162
    static let unknown163: UInt8 = 163
    static let joystick: UInt8 = 164
    static let touchRing: UInt8 = 165
    static let dial: UInt8 = 166
    static let mButton: UInt8 = 167
}

enum GimbalEvent {
    static let singleClick: UInt8 = 0
    static let doubleClick: UInt8 = 1
    static let tripleClick: UInt8 = 2
    static let longPress: UInt8 = 3
    static let dialCWSingle: UInt8 = 48
    static let dialCWStart: UInt8 = 49
    static let dialCWStop: UInt8 = 50
    static let dialCCWSingle: UInt8 = 51
    static let dialCCWStart: UInt8 = 52
    static let dialCCWStop: UInt8 = 53
}

enum GimbalProtocol {
    static let serviceID = "3366"
    static let characteristicID = "2726"
    static let start: UInt8 = 0xA5

    static func crcUpdate(_ crc: UInt16, _ data: UInt8) -> UInt16 {
        let i2 = UInt16(data ^ UInt8(crc & 0xFF))
        let i3 = (i2 ^ ((i2 << 4) & 0xFF)) & 0xFF
        return ((i3 >> 4) & 0x0F) ^ ((crc >> 8) & 0xFF) ^ (i3 << 8) ^ (i3 << 3)
    }

    static func crc16(_ bytes: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for b in bytes { crc = crcUpdate(crc, b) }
        return crc
    }

    static func pack(_ cmd: UInt8, _ frame: UInt8, _ payload: [UInt8] = []) -> [UInt8] {
        var head: [UInt8] = [start, cmd, frame, UInt8(min(payload.count, 254))]
        head.append(contentsOf: payload)
        let crc = crc16(head + [cmd ^ 0xFF])
        head.append(UInt8(crc & 0xFF))
        head.append(UInt8(crc >> 8))
        return head
    }

    /// Pulls every valid frame out of a notification. Bytes that do not form a
    /// frame with a correct CRC are skipped.
    static func parse(_ bytes: [UInt8]) -> [GimbalPacket] {
        var packets: [GimbalPacket] = []
        var i = 0
        while i + 6 <= bytes.count {
            guard bytes[i] == start else { i += 1; continue }
            let length = Int(bytes[i + 3])
            let total = length + 6
            guard i + total <= bytes.count else { i += 1; continue }
            let cmd = bytes[i + 1]
            let body = Array(bytes[i..<(i + 4 + length)])
            let want = crc16(body + [cmd ^ 0xFF])
            let got = UInt16(bytes[i + 4 + length]) | (UInt16(bytes[i + 5 + length]) << 8)
            if want == got {
                packets.append(GimbalPacket(cmd: cmd, frame: bytes[i + 2],
                                            payload: Array(bytes[(i + 4)..<(i + 4 + length)])))
                i += total
            } else {
                i += 1
            }
        }
        return packets
    }

    // MARK: Frames

    static func shakeHand(step: UInt8) -> [UInt8] {
        // protocol 0x68, phone brand OTHER (0xF0), 9600 bps as u32le
        let payload: [UInt8] = [0x68, 0xF0, 0, 0, 0, 0, 0, 0, 0x80, 0x25, 0, 0]
        return pack(GimbalCmd.shakeHand, step, payload)
    }

    static func heartbeat() -> [UInt8] {
        var payload = [UInt8](repeating: 0, count: 16)
        let ms = UInt64(Date().timeIntervalSince1970 * 1000)
        for n in 0..<8 { payload[n] = UInt8((ms >> (UInt64(n) * 8)) & 0xFF) }
        payload[8] = 0xFF
        return pack(GimbalCmd.heartbeat, 0, payload)
    }

    /// Joystick speeds, -127...127. +pan is right, +tilt is up.
    static func joystick(pan: Int, tilt: Int) -> [UInt8] {
        let x = Int8(max(-127, min(127, pan)))
        let y = Int8(max(-127, min(127, tilt)))
        return pack(GimbalCmd.virtualRC, 90, [UInt8(bitPattern: y), UInt8(bitPattern: x)])
    }

    static func recenter() -> [UInt8] { pack(GimbalCmd.backCenter, 0) }
    static func vibrate() -> [UInt8] { pack(GimbalCmd.vibration, 0) }
    static func enableEvents() -> [UInt8] { pack(GimbalCmd.eventEnable, 0) }

    /// Checks the port against a frame captured from a real gimbal.
    static func selfTest() -> Bool {
        let expected: [UInt8] = [0xA5, 0x30, 0x00, 0x0C, 0x68, 0xF0, 0, 0, 0, 0, 0, 0,
                                 0x80, 0x25, 0, 0, 0xB2, 0xAE]
        return shakeHand(step: 0) == expected && parse(expected).count == 1
    }
}
