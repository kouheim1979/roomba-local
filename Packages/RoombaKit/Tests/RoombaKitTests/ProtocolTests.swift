import Foundation
import Testing
@testable import RoombaKit

@Suite("MQTTの符号化と復号")
struct MQTTCodecTests {
    @Test("長さの表し方が仕様どおり", arguments: [
        (0, [0x00]), (127, [0x7F]), (128, [0x80, 0x01]), (16_383, [0xFF, 0x7F]),
        (16_384, [0x80, 0x80, 0x01]), (2_097_151, [0xFF, 0xFF, 0x7F])
    ] as [(Int, [UInt8])])
    func remainingLength(value: Int, expected: [UInt8]) {
        #expect(MQTTEncoder.remainingLength(value) == expected)
    }

    @Test("CONNECTの並びが仕様どおり")
    func connect() {
        let packet = [UInt8](MQTTEncoder.connect(
            clientID: "AB", username: "AB", password: "pw", keepAliveSeconds: 60
        ))
        #expect(packet == [
            0x10, 22,
            0, 4, 0x4D, 0x51, 0x54, 0x54, 4, 0xC2, 0, 60,
            0, 2, 0x41, 0x42,
            0, 2, 0x41, 0x42,
            0, 2, 0x70, 0x77
        ])
    }

    @Test("1バイトずつ届いても正しく組み立てる")
    func fragmentedInput() throws {
        let payload = Data(repeating: 0x61, count: 300)
        let wire = Data([0x20, 0x02, 0x00, 0x00])
            + MQTTEncoder.publish(topic: "wifistat", payload: payload)
            + Data([0xD0, 0x00])
        var decoder = MQTTStreamDecoder()
        var packets: [MQTTIncomingPacket] = []
        for byte in wire {
            decoder.append(Data([byte]))
            while let packet = try decoder.nextPacket() { packets.append(packet) }
        }
        #expect(packets == [
            .connack(returnCode: 0),
            .publish(MQTTPublish(topic: "wifistat", payload: payload)),
            .pingresp
        ])
    }

    @Test("まとめて届いた複数の電文を順に取り出す")
    func coalescedInput() throws {
        var decoder = MQTTStreamDecoder()
        decoder.append(
            MQTTEncoder.publish(topic: "a", payload: Data("1".utf8))
                + MQTTEncoder.publish(topic: "b", payload: Data("2".utf8))
        )
        let first = try decoder.nextPacket()
        let second = try decoder.nextPacket()
        let third = try decoder.nextPacket()
        #expect(first == .publish(MQTTPublish(topic: "a", payload: Data("1".utf8))))
        #expect(second == .publish(MQTTPublish(topic: "b", payload: Data("2".utf8))))
        #expect(third == nil)
    }

    @Test("QoS1の電文から番号を読み取る")
    func qualityOfServiceOne() throws {
        var decoder = MQTTStreamDecoder()
        decoder.append(Data([0x32, 6, 0, 1, 0x74, 0x12, 0x34, 0x21]))
        let packet = try decoder.nextPacket()
        #expect(packet == .publish(
            MQTTPublish(topic: "t", payload: Data([0x21]), qos: 1, packetID: 0x1234)
        ))
    }

    @Test("壊れた長さは受け付けない")
    func malformedLength() {
        var decoder = MQTTStreamDecoder()
        decoder.append(Data([0x30, 0xFF, 0xFF, 0xFF, 0xFF, 0x01]))
        #expect(throws: MQTTCodecError.malformedRemainingLength) { try decoder.nextPacket() }
    }

    @Test("大きすぎる電文は受け付けない")
    func oversizedPacket() {
        var decoder = MQTTStreamDecoder()
        decoder.append(Data([0x30, 0xFF, 0xFF, 0xFF, 0x7F]))
        #expect(throws: MQTTCodecError.packetTooLarge(268_435_455)) { try decoder.nextPacket() }
    }
}

@Suite("認証情報の受け取り")
struct PasswordExchangeTests {
    private let header: [UInt8] = [0xF0, 0x23]
    private let magic: [UInt8] = [0xEF, 0xCC, 0x3B, 0x29, 0x00]

    @Test("37バイトの返事からパスワードを取り出す")
    func completeReply() {
        let reply = header + magic + Array(TestData.password.utf8)
        #expect(reply.count == 37)
        #expect(PasswordExchange.parse(reply) == .password(TestData.password))
    }

    @Test("先頭2バイトだけ先に届いても待つ")
    func splitReply() {
        #expect(PasswordExchange.parse([]) == .incomplete)
        #expect(PasswordExchange.parse(header) == .incomplete)
        #expect(PasswordExchange.parse(header + magic) == .incomplete)
    }

    @Test("受け渡しモードでない返事を見分ける")
    func unavailable() {
        #expect(PasswordExchange.parse([0xF0, 0x05, 0xEF, 0xCC, 0x3B, 0x29, 0x03]) == .unavailable)
    }

    @Test("末尾のNULを取り除く")
    func trailingNull() {
        let body = magic + Array("abc".utf8) + [0]
        #expect(PasswordExchange.parse([0xF0, UInt8(body.count)] + body) == .password("abc"))
    }

    @Test("別の電文は受け付けない")
    func unrelatedBytes() {
        #expect(PasswordExchange.parse([0x20, 0x02, 0x00, 0x05]) == .malformed)
        #expect(PasswordExchange.parse([0xF0, 0x05, 1, 2, 3, 4, 0]) == .malformed)
    }
}

@Suite("本体の探索")
struct DiscoveryTests {
    @Test("自己紹介を読み取る")
    func validReply() throws {
        let data = Data(#"""
        {"ver":"3","hostname":"Roomba-0123456789ABCDEF","robotname":"テスト用ルンバ","ip":"192.0.2.10",
         "sw":"v2.4.17-138","sku":"R960060","nc":0,"proto":"mqtt","cap":{"pose":1}}
        """#.utf8)
        let robot = try #require(DiscoveryMessage.parse(data, sourceAddress: "192.0.2.20"))
        #expect(robot.blid == TestData.blid)
        #expect(robot.name == "テスト用ルンバ")
        #expect(robot.address == "192.0.2.20", "本文より送信元のアドレスを優先する")
        #expect(robot.speaksMQTT)
    }

    @Test("ルンバ以外の返事を無視する", arguments: [
        "irobotmcs",
        #"{"hostname":"Printer-0123456789ABCDEF","ip":"192.0.2.10"}"#,
        #"{"hostname":"Roomba-","ip":"192.0.2.10"}"#,
        #"{"hostname":"Roomba","ip":"192.0.2.10"}"#,
        #"{"hostname":"Roomba-XYZ","ip":"192.0.2.10"}"#,
        "[]"
    ])
    func unrelatedReply(text: String) {
        #expect(DiscoveryMessage.parse(Data(text.utf8), sourceAddress: "192.0.2.20") == nil)
    }

    @Test("問い合わせ先の一覧から自分を除く")
    func subnetHosts() throws {
        let own = try #require(IPv4Address32("192.0.2.7"))
        let hosts = IPv4Subnet(address: own, mask: 0xFFFF_FF00).hostAddresses
        #expect(hosts.count == 253)
        #expect(hosts.first?.text == "192.0.2.1")
        #expect(hosts.last?.text == "192.0.2.254")
        #expect(!hosts.contains(own))
    }

    @Test("広いネットワークでは近くだけを調べる")
    func wideSubnet() throws {
        let own = try #require(IPv4Address32("198.18.5.7"))
        let hosts = IPv4Subnet(address: own, mask: 0xFFFF_0000).hostAddresses
        #expect(hosts.count == 253)
        #expect(hosts.first?.text == "198.18.5.1")
    }
}

@Suite("送る電文")
struct OutgoingMessageTests {
    @Test("操作指令の形式が公開実装と同じ")
    func commandPayload() throws {
        let json = try JSONValue(decoding: RoombaCommand.start.payload(timestamp: 1_790_000_000))
        #expect(json == .object([
            "command": .string("start"),
            "time": .number(1_790_000_000),
            "initiator": .string("localApp")
        ]))
        #expect(RoombaCommand.topic == "cmd")
    }

    @Test("予定の書き込み形式が公開実装と同じ")
    func schedulePayload() throws {
        let day = CleanSchedule.Day(isEnabled: true, hour: 9, minute: 30)
        let schedule = try #require(CleanSchedule(days: Array(repeating: day, count: 7)))
        let data = try RoombaSettings.payload(["cleanSchedule": schedule.json])
        #expect(String(decoding: data, as: UTF8.self) ==
            #"{"state":{"cleanSchedule":{"cycle":["start","start","start","start","start","start","start"],"h":[9,9,9,9,9,9,9],"m":[30,30,30,30,30,30,30]}}}"#)
        #expect(RoombaSettings.topic == "delta")
    }
}
