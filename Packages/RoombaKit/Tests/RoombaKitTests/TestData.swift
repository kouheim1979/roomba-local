import Foundation
@testable import RoombaKit

/// 試験用の架空データ。実在の本体の値は含みません。
enum TestData {
    static let blid = "0123456789ABCDEF"
    static let password = ":1:1700000000:DummyPassword000"

    static func report(_ json: String) -> Data {
        Data(#"{"state":{"reported":\#(json)}}"#.utf8)
    }

    /// 960が接続直後に送る電文。項目と順序は
    /// home-assistant/core issue #195874 の記録に合わせ、値は架空のものに変えている。
    static let connectSequence: [(topic: String, payload: Data)] = [
        ("wifistat", report(#"{"wifistat":{"wifi":1,"uap":false,"cloud":1}}"#)),
        (shadow, report(#"{"svcEndpoints":{"svcDeplId":"v011"}}"#)),
        (shadow, report(#"{"mapUploadAllowed":true}"#)),
        ("wifistat", report(
            #"{"localtimeoffset":540,"utctime":1790000000,"pose":{"theta":-59,"point":{"x":11,"y":20}}}"#
        )),
        (shadow, report(
            #"{"batPct":87,"dock":{"known":false},"bin":{"present":true,"full":false},"cleanMissionStatus":{"cycle":"none","phase":"charge","expireM":0,"rechrgM":0,"error":0,"notReady":0,"mssnM":0,"mssnStrtTm":0,"expireTm":0,"rechrgTm":0,"sqft":0,"initiator":"localApp","nMssn":120},"binPause":true,"schedHold":false}"#
        )),
        (shadow, report(
            #"{"lastCommand":{"command":"dock","time":1789990000,"initiator":"localApp"},"bbmssn":{"nMssn":120,"nMssnOk":100,"nMssnC":15,"nMssnF":5,"aMssnM":45,"aCycleM":44}}"#
        )),
        ("wifistat", report(#"{"signal":{"rssi":-52,"snr":38}}"#)),
        (shadow, report(
            #"{"cap":{"pose":1,"binFullDetect":1},"sku":"R960060","softwareVer":"v2.4.17-138","timezone":"","name":"テスト用ルンバ"}"#
        )),
        (shadow, report(
            #"{"cleanSchedule":{"cycle":["none","start","none","start","none","start","none"],"h":[10,10,10,10,10,10,10],"m":[0,30,0,30,0,30,0]},"bbchg3":{"avgMin":158,"estCap":12311,"nLithChrg":233,"nNimhChrg":0,"nDocks":98}}"#
        )),
        (shadow, report(#"{"bbrun":{"hr":97,"min":12,"sqft":412,"nStuck":17},"bbsys":{"hr":6522,"min":54}}"#))
    ]

    static let shadow = "$aws/things/\(blid)/shadow/update"

    static func connectedState() -> RobotState {
        var state = RobotState()
        for message in connectSequence { state.apply(message.payload) }
        return state
    }

    static func mission(
        phase: String,
        cycle: String,
        number: Int = 121,
        minutes: Int = 0,
        area: Int = 0,
        error: Int = 0,
        notReady: Int = 0
    ) -> Data {
        report(
            #"{"cleanMissionStatus":{"cycle":"\#(cycle)","phase":"\#(phase)","error":\#(error),"notReady":\#(notReady),"mssnM":\#(minutes),"sqft":\#(area),"initiator":"localApp","nMssn":\#(number)}}"#
        )
    }

    static func missionCounters(ok: Int, cancelled: Int = 15, failed: Int = 5) -> Data {
        report(
            #"{"bbmssn":{"nMssn":\#(ok + cancelled + failed),"nMssnOk":\#(ok),"nMssnC":\#(cancelled),"nMssnF":\#(failed),"aMssnM":45}}"#
        )
    }

    static func runCounters(hours: Int, minutes: Int, area: Int) -> Data {
        report(#"{"bbrun":{"hr":\#(hours),"min":\#(minutes),"sqft":\#(area)}}"#)
    }

    /// 有効期限が 2015-06-01 〜 2025-06-01 の試験用証明書（CN=Roomba-0123456789ABCDEF）。
    static let expiredCertificate = Data(base64Encoded: """
MIIDdTCCAl2gAwIBAgIBATANBgkqhkiG9w0BAQsFADA0MRkwFwYDVQQKDBBGYWtlIFJvb21iYSBUZXN0MRcwFQYDVQQDDA5G
YWtlIFJvb21iYSBDQTAeFw0xNTA2MDEwMDAwMDBaFw0yNTA2MDEwMDAwMDBaMD0xIDAeBgNVBAMMF1Jvb21iYS0wMTIzNDU2
Nzg5QUJDREVGMRkwFwYDVQQKDBBGYWtlIFJvb21iYSBUZXN0MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAuD+j
2MqpqFwVJ8oZKHWAh8FivH6cYQ7CyC6OPCAPeYEBsUbcAvMjiCQb92J3XwGg7ruSH6enP/5JhpyyhpnOayrRapf4kJzFTseh
ju5xqFO+WiUgHuP3tnaGkjcstbfTnaL1Z1AubSzpU5obH3c4Uy+R92nuiWLZZApWeKEN9hdUtM/72+bkxAfLyart0uuPqGNv
gPzwu9qTXpusPd/RDxg8gOAgHXfe5DVNnFqRHunTbWhEcFEPeFXYxmDclkLuEXtSvnwZ5WKACsjyk1AM48dsjrLRZgqfyAI4
BQz4FA3wTb7aTejcZLHJtjAOn9ct6bHam1aTsVGb1Fy76DseCQIDAQABo4GIMIGFMAkGA1UdEwQCMAAwHQYDVR0OBBYEFL+d
Bmj99Pb3NFCEQhAJ6mfpR4YsMFkGA1UdIwRSMFChOKQ2MDQxGTAXBgNVBAoMEEZha2UgUm9vbWJhIFRlc3QxFzAVBgNVBAMM
DkZha2UgUm9vbWJhIENBghRK1pvKIVMJNsK+CiWzENnJTowhQzANBgkqhkiG9w0BAQsFAAOCAQEAdwt/yb53d503lsLxo++n
IDAQJBGTnvW8BRPoW8QiQ6M3iCw/Drl0IxWhu1lkx2d8/9zhtzBZdieu7lppNy+35ZHFLRWKp6XibfA+oOcVr7jLQXVMvxrr
dntC68fiUVhnTHqMVD3/reEHNUZ16WdENoUype/0tKGJieTQKJ6S8Il5SkmCbreQwOhJ4oQTkcd74QHYJkZ6XXLlGF9lgZLD
AiDp53RR4wkN27jG7z7h8pA51DRIuKK6bQrGb7K1YK1hFNPP8aY3tx0S8OVyi7POt6p5dAwV6LuXxeuOdrtE5D56OHAzJd7p
JRqFOjqeNcnDH0DJqdHrMqb2+kGg67uqyQ==
""", options: .ignoreUnknownCharacters)!

    static let expiredCertificateFingerprint =
        "4e0d7ebd13972649b8c8e75688c11313ed18835742af9d22c9b4e9b6a3be1a92"
}
