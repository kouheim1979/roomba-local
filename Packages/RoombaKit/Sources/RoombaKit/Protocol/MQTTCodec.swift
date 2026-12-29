import Foundation

/// MQTT 3.1.1 のうち、ルンバとの通信に必要な範囲だけを扱う符号化・復号。
///
/// 参照した仕様: OASIS MQTT Version 3.1.1
public enum MQTTCodecError: Error, Equatable, Sendable {
    case malformedRemainingLength
    case packetTooLarge(Int)
    case malformedPacket(type: UInt8)
}

public struct MQTTPublish: Equatable, Sendable {
    public var topic: String
    public var payload: Data
    public var qos: UInt8
    public var packetID: UInt16?

    public init(topic: String, payload: Data, qos: UInt8 = 0, packetID: UInt16? = nil) {
        self.topic = topic
        self.payload = payload
        self.qos = qos
        self.packetID = packetID
    }
}

public enum MQTTIncomingPacket: Equatable, Sendable {
    case connack(returnCode: UInt8)
    case publish(MQTTPublish)
    case suback(packetID: UInt16, returnCodes: [UInt8])
    case pingresp
    case unhandled(type: UInt8)
}

// MARK: - 送信

public enum MQTTEncoder {
    public static func connect(
        clientID: String,
        username: String,
        password: String,
        keepAliveSeconds: UInt16
    ) -> Data {
        let protocolLevel: UInt8 = 4
        // 0x80 ユーザー名あり / 0x40 パスワードあり / 0x02 クリーンセッション
        let flags: UInt8 = 0xC2
        var body = string("MQTT")
        body.append(protocolLevel)
        body.append(flags)
        body += bigEndian(keepAliveSeconds)
        body += string(clientID)
        body += string(username)
        body += string(password)
        return packet(header: 0x10, body: body)
    }

    public static func subscribe(topicFilter: String, packetID: UInt16) -> Data {
        packet(header: 0x82, body: bigEndian(packetID) + string(topicFilter) + [0])
    }

    /// QoS 0 の PUBLISH。
    ///
    /// QoS 0 は送りっぱなしで、再接続後に自動で再送されません。
    /// 「切断後に掃除開始を勝手に再送しない」ための選択でもあります。
    public static func publish(topic: String, payload: Data) -> Data {
        packet(header: 0x30, body: string(topic) + [UInt8](payload))
    }

    public static func puback(packetID: UInt16) -> Data {
        packet(header: 0x40, body: bigEndian(packetID))
    }

    public static func pingreq() -> Data { Data([0xC0, 0x00]) }

    public static func disconnect() -> Data { Data([0xE0, 0x00]) }

    static func packet(header: UInt8, body: [UInt8]) -> Data {
        Data([header] + remainingLength(body.count) + body)
    }

    static func remainingLength(_ value: Int) -> [UInt8] {
        var rest = value
        var bytes: [UInt8] = []
        repeat {
            var byte = UInt8(rest % 128)
            rest /= 128
            if rest > 0 { byte |= 0x80 }
            bytes.append(byte)
        } while rest > 0
        return bytes
    }

    private static func string(_ text: String) -> [UInt8] {
        let bytes = Array(text.utf8.prefix(Int(UInt16.max)))
        return bigEndian(UInt16(bytes.count)) + bytes
    }

    private static func bigEndian(_ value: UInt16) -> [UInt8] {
        [UInt8(value >> 8), UInt8(value & 0xFF)]
    }
}

// MARK: - 受信

/// TCPから届いた断片をためて、1パケットずつ取り出す。
public struct MQTTStreamDecoder: Sendable {
    /// これを超える長さを名乗るパケットは壊れているとみなす。
    public static let maximumPacketSize = 1_048_576

    private var buffer: [UInt8] = []
    private var readIndex = 0

    public init() {}

    public mutating func append(_ data: Data) {
        if readIndex > 0 {
            buffer.removeFirst(readIndex)
            readIndex = 0
        }
        buffer.append(contentsOf: data)
    }

    /// 1パケット分そろっていれば返す。足りなければ nil。
    public mutating func nextPacket() throws -> MQTTIncomingPacket? {
        guard buffer.count - readIndex >= 2 else { return nil }
        let header = buffer[readIndex]

        var length = 0
        var multiplier = 1
        var cursor = readIndex + 1
        while true {
            guard cursor < buffer.count else { return nil }
            let byte = buffer[cursor]
            cursor += 1
            length += Int(byte & 0x7F) * multiplier
            if byte & 0x80 == 0 { break }
            multiplier *= 128
            if multiplier > 128 * 128 * 128 { throw MQTTCodecError.malformedRemainingLength }
        }
        guard length <= Self.maximumPacketSize else {
            throw MQTTCodecError.packetTooLarge(length)
        }
        guard buffer.count - cursor >= length else { return nil }

        let body = Array(buffer[cursor..<(cursor + length)])
        readIndex = cursor + length
        return try Self.parse(header: header, body: body)
    }

    private static func parse(header: UInt8, body: [UInt8]) throws -> MQTTIncomingPacket {
        let type = header >> 4
        func word(at offset: Int) -> UInt16 {
            UInt16(body[offset]) << 8 | UInt16(body[offset + 1])
        }
        switch type {
        case 2:
            guard body.count == 2 else { throw MQTTCodecError.malformedPacket(type: type) }
            return .connack(returnCode: body[1])
        case 3:
            guard body.count >= 2 else { throw MQTTCodecError.malformedPacket(type: type) }
            let topicEnd = 2 + Int(word(at: 0))
            guard body.count >= topicEnd else { throw MQTTCodecError.malformedPacket(type: type) }
            let topic = String(decoding: body[2..<topicEnd], as: UTF8.self)
            let qos = (header >> 1) & 0x03
            guard qos < 3 else { throw MQTTCodecError.malformedPacket(type: type) }
            var payloadStart = topicEnd
            var packetID: UInt16?
            if qos > 0 {
                guard body.count >= topicEnd + 2 else {
                    throw MQTTCodecError.malformedPacket(type: type)
                }
                packetID = word(at: topicEnd)
                payloadStart += 2
            }
            return .publish(
                MQTTPublish(
                    topic: topic,
                    payload: Data(body[payloadStart...]),
                    qos: qos,
                    packetID: packetID
                )
            )
        case 9:
            guard body.count >= 3 else { throw MQTTCodecError.malformedPacket(type: type) }
            return .suback(packetID: word(at: 0), returnCodes: Array(body[2...]))
        case 13:
            return .pingresp
        default:
            return .unhandled(type: type)
        }
    }
}
