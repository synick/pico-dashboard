import Foundation

/// The van monitor's wire protocol: framing, CRC and property records.
/// A Swift port of backend/simarine/protocol.py; see that file for the
/// layout, which was reverse-engineered by the spymarine project (MIT).
enum PicoProtocol {
    static let udpPort: UInt16 = 43210
    static let tcpPort: UInt16 = 5001

    static let headerLength = 14
    static let headerPrefix: [UInt8] = [0, 0, 0, 0, 0, 0xFF]
    static let requestMagic: [UInt8] = [0x04, 0x8C, 0x55, 0x4B]

    static let msgDeviceCount: UInt8 = 0x02
    static let msgDeviceInfo: UInt8 = 0x41
    static let msgSensorState: UInt8 = 0xB0
    static let msgHistory: UInt8 = 0xC1

    /// A 32-bit value of 0x7FFFFFFF means "not available".
    static let notAvailable: UInt32 = 0x7FFF_FFFF

    struct ProtocolError: Error, CustomStringConvertible {
        var description: String
        init(_ d: String) { description = d }
    }

    static func crc16<S: Sequence>(_ data: S, poly: UInt16 = 0x1189) -> UInt16 where S.Element == UInt8 {
        var crc: UInt16 = 0
        for byte in data {
            for bit in 0..<8 {
                let cMSB = (byte >> (7 - bit)) & 1
                let crcMSB = UInt8((crc >> 15) & 1)
                crc <<= 1
                if cMSB ^ crcMSB != 0 { crc ^= poly }
            }
        }
        return crc
    }

    struct Frame {
        var msgType: UInt8
        var payload: [UInt8]
    }

    /// Total frame length once its header is in, or nil if too short to tell.
    static func expectedLength(_ raw: [UInt8]) -> Int? {
        guard raw.count >= 13 else { return nil }
        return 13 + Int(raw[11]) << 8 + Int(raw[12])
    }

    static func parseFrame(_ raw: [UInt8]) throws -> Frame {
        guard raw.count >= headerLength + 2 else { throw ProtocolError("frame too short (\(raw.count) bytes)") }
        guard Array(raw[0..<6]) == headerPrefix, raw[13] == 0xFF else { throw ProtocolError("bad header") }
        let length = Int(raw[11]) << 8 | Int(raw[12])
        guard raw.count - 13 == length else { throw ProtocolError("length field \(length) != actual \(raw.count - 13)") }
        let crc = crc16(raw[1..<(raw.count - 3)])
        guard raw[raw.count - 2] == UInt8(crc >> 8), raw[raw.count - 1] == UInt8(crc & 0xFF) else {
            throw ProtocolError("CRC mismatch")
        }
        return Frame(msgType: raw[6], payload: Array(raw[headerLength..<(raw.count - 2)]))
    }

    static func makeRequest(_ type: UInt8, _ data: [UInt8] = []) -> [UInt8] {
        let length = 3 + data.count
        var frame = headerPrefix + [type] + requestMagic + [UInt8(length >> 8), UInt8(length & 0xFF), 0xFF] + data
        let crc = crc16(frame[1..<frame.count - 1])
        frame += [UInt8(crc >> 8), UInt8(crc & 0xFF)]
        return frame
    }

    static func deviceCountRequest() -> [UInt8] { makeRequest(msgDeviceCount) }

    static func deviceInfoRequest(_ id: Int) -> [UInt8] {
        makeRequest(msgDeviceInfo, [0x00, 0x01, 0x00, 0x00, 0x00, UInt8(id & 0xFF),
                                    0xFF, 0x01, 0x03, 0x00, 0x00, 0x00, 0x00, 0xFF,
                                    0x00, 0x00, 0x00, 0x00, 0xFF])
    }

    static func parseDeviceCount(_ f: Frame) throws -> Int {
        guard f.msgType == msgDeviceCount, f.payload.count >= 6 else { throw ProtocolError("not a device-count reply") }
        return Int(f.payload[5]) + 1
    }

    /// A 4-byte property value, read several ways (all big-endian).
    struct Value: Equatable {
        var b: (UInt8, UInt8, UInt8, UInt8)
        init(_ bytes: ArraySlice<UInt8>) {
            let a = Array(bytes)
            b = (a[0], a[1], a[2], a[3])
        }
        var first: Int { Int(Int16(bitPattern: UInt16(b.0) << 8 | UInt16(b.1))) }
        var second: Int { Int(Int16(bitPattern: UInt16(b.2) << 8 | UInt16(b.3))) }
        var number: UInt32 { UInt32(b.0) << 24 | UInt32(b.1) << 16 | UInt32(b.2) << 8 | UInt32(b.3) }
        var signed: Int { Int(Int32(bitPattern: number)) }
        var available: Bool { number != PicoProtocol.notAvailable }
        static func == (l: Value, r: Value) -> Bool { l.number == r.number }
    }

    struct Properties {
        var values: [Int: Value] = [:]
        var strings: [Int: String] = [:]
    }

    static func parseProperties(_ data: [UInt8]) throws -> Properties {
        var p = Properties()
        var off = 0
        while off + 2 <= data.count {
            let pid = Int(data[off]), ptype = data[off + 1]
            switch ptype {
            case 1:
                guard off + 6 <= data.count else { throw ProtocolError("short type-1 record at \(off)") }
                p.values[pid] = Value(data[(off + 2)..<(off + 6)])
                off += 7
            case 3:
                guard off + 11 <= data.count else { throw ProtocolError("short type-3 record at \(off)") }
                p.values[pid] = Value(data[(off + 7)..<(off + 11)])
                off += 12
            case 4:
                guard off + 7 <= data.count,
                      let end = data[(off + 7)...].firstIndex(of: 0) else { throw ProtocolError("unterminated string at \(off)") }
                p.strings[pid] = String(decoding: data[(off + 7)..<end], as: UTF8.self)
                off = end + 2
            default:
                throw ProtocolError("unknown property type \(ptype) at \(off)")
            }
        }
        return p
    }
}
