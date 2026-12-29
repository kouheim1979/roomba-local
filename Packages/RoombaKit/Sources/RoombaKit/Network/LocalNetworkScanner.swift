import Darwin
import Foundation
import os

/// 同じWi-Fiにいるルンバを探す。
///
/// 公開実装はUDPブロードキャストで探しますが、iOSでブロードキャストを送るには
/// Appleに申請して許可を受けた有料開発者の署名が必要です（Apple TN3179）。
/// そこで、同じネットワークの各アドレスへ1台ずつ問い合わせます。
/// 個別の問い合わせに特別な許可は要らず、本体の応答は同じです。
public enum LocalNetworkScanner {
    /// 見つかった本体を順に返す。`duration` 秒たつと終わる。
    public static func scan(duration: TimeInterval = 12) -> AsyncStream<DiscoveredRobot> {
        search(hosts: IPv4Subnet.current().flatMap(\.hostAddresses), duration: duration)
    }

    /// 指定したアドレスの本体に自己紹介を求める。返事がなければ nil。
    public static func query(host: String, duration: TimeInterval = 5) async -> DiscoveredRobot? {
        guard let address = IPv4Address32(host) else { return nil }
        for await robot in search(hosts: [address], duration: duration) { return robot }
        return nil
    }

    /// 登録済みの本体を、いまのネットワークの中から探す。IPアドレスが変わったときに使う。
    public static func locate(blid: String, duration: TimeInterval = 8) async -> DiscoveredRobot? {
        for await robot in scan(duration: duration)
        where robot.blid.caseInsensitiveCompare(blid) == .orderedSame {
            return robot
        }
        return nil
    }

    private static func search(
        hosts: [IPv4Address32],
        duration: TimeInterval
    ) -> AsyncStream<DiscoveredRobot> {
        AsyncStream { continuation in
            let isCancelled = OSAllocatedUnfairLock(initialState: false)
            continuation.onTermination = { _ in isCancelled.withLock { $0 = true } }
            DispatchQueue.global(qos: .userInitiated).async {
                run(hosts: hosts, duration: duration, isCancelled: { isCancelled.withLock { $0 } }) {
                    continuation.yield($0)
                }
                continuation.finish()
            }
        }
    }

    private static func run(
        hosts: [IPv4Address32],
        duration: TimeInterval,
        isCancelled: () -> Bool,
        found: (DiscoveredRobot) -> Void
    ) {
        guard !hosts.isEmpty, let sender = UDPSocket(port: 0) else { return }
        // 送信元ではなく5678番へ返事をする個体があるため、そちらでも待つ
        // （roombapy の注記による）。使用中で開けなければ省く。
        let listeners = [sender, UDPSocket(port: DiscoveryMessage.port)].compactMap { $0 }

        var seen: Set<String> = []
        func collect(for milliseconds: Int32) {
            for (data, source) in UDPSocket.receive(from: listeners, timeout: milliseconds) {
                guard let robot = DiscoveryMessage.parse(data, sourceAddress: source),
                      seen.insert(robot.blid).inserted
                else { continue }
                found(robot)
            }
        }

        let deadline = Date.now.addingTimeInterval(duration)
        while Date.now < deadline, !isCancelled() {
            // UDPは届かないことがあり、許可の確認画面が出ている間は送れない。
            // そのため、時間いっぱいまで数回くり返す。
            for (index, host) in hosts.enumerated() {
                sender.send(DiscoveryMessage.query, to: host, port: DiscoveryMessage.port)
                if index % 16 == 15 { collect(for: 5) }
                if isCancelled() { return }
            }
            let pauseEnd = min(deadline, Date.now.addingTimeInterval(2))
            while Date.now < pauseEnd, !isCancelled() { collect(for: 200) }
        }
    }
}

// MARK: - アドレス

struct IPv4Address32: Sendable, Equatable, Hashable {
    /// ホストバイトオーダーの値。
    var value: UInt32

    init(value: UInt32) {
        self.value = value
    }

    init?(_ text: String) {
        var address = in_addr()
        guard inet_pton(AF_INET, text, &address) == 1 else { return nil }
        value = UInt32(bigEndian: address.s_addr)
    }

    var text: String {
        [24, 16, 8, 0].map { String((value >> UInt32($0)) & 0xFF) }.joined(separator: ".")
    }
}

/// 自分が参加しているIPv4ネットワーク。
struct IPv4Subnet: Sendable, Equatable {
    var address: IPv4Address32
    var mask: UInt32

    /// 一度に調べる台数の上限。広いネットワークでは自分の近くだけを調べる。
    private static let maximumHosts: UInt32 = 1024

    /// 自分・ネットワーク・ブロードキャストを除いた、問い合わせ先の一覧。
    var hostAddresses: [IPv4Address32] {
        let effectiveMask = ~mask < Self.maximumHosts ? mask : 0xFFFF_FF00
        let network = address.value & effectiveMask
        let broadcast = network | ~effectiveMask
        guard broadcast > network + 1 else { return [] }
        return ((network + 1)..<broadcast)
            .filter { $0 != address.value }
            .map(IPv4Address32.init(value:))
    }

    /// Wi-Fiなど、ブロードキャストに対応したネットワークをすべて返す。
    ///
    /// `en0` のような名前で決めつけないよう、性質で選びます（Apple TN3179 の推奨）。
    static func current() -> [IPv4Subnet] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }

        return sequence(first: first, next: { $0.pointee.ifa_next }).compactMap { entry in
            let item = entry.pointee
            let flags = Int32(bitPattern: item.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_BROADCAST != 0, flags & IFF_LOOPBACK == 0,
                  let address = ipv4(item.ifa_addr), let mask = ipv4(item.ifa_netmask),
                  mask != 0,
                  // 169.254.0.0/16 はアドレスを取得できていない状態。
                  address & 0xFFFF_0000 != 0xA9FE_0000
            else { return nil }
            return IPv4Subnet(address: IPv4Address32(value: address), mask: mask)
        }
    }

    private static func ipv4(_ pointer: UnsafeMutablePointer<sockaddr>?) -> UInt32? {
        guard let pointer, pointer.pointee.sa_family == sa_family_t(AF_INET) else { return nil }
        return pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
            UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
        }
    }
}

// MARK: - UDPソケット

private final class UDPSocket {
    private let descriptor: Int32

    init?(port: UInt16) {
        let descriptor = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard descriptor >= 0 else { return nil }
        self.descriptor = descriptor

        var enabled: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &enabled, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(descriptor, F_SETFL, O_NONBLOCK)

        var local = Self.address(IPv4Address32(value: INADDR_ANY), port: port)
        let isBound = withUnsafePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
        if !isBound { return nil }
    }

    deinit {
        close(descriptor)
    }

    private static func address(_ host: IPv4Address32, port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: host.value.bigEndian)
        return address
    }

    func send(_ data: Data, to host: IPv4Address32, port: UInt16) {
        var destination = Self.address(host, port: port)
        _ = data.withUnsafeBytes { bytes in
            withUnsafePointer(to: &destination) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(
                        descriptor, bytes.baseAddress, bytes.count, 0,
                        $0, socklen_t(MemoryLayout<sockaddr_in>.size)
                    )
                }
            }
        }
    }

    private func receiveOne() -> (Data, String)? {
        var buffer = [UInt8](repeating: 0, count: 4096)
        var source = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let count = withUnsafeMutablePointer(to: &source) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                recvfrom(descriptor, &buffer, buffer.count, 0, $0, &length)
            }
        }
        guard count > 0 else { return nil }
        let address = IPv4Address32(value: UInt32(bigEndian: source.sin_addr.s_addr))
        return (Data(buffer.prefix(count)), address.text)
    }

    static func receive(from sockets: [UDPSocket], timeout: Int32) -> [(Data, String)] {
        var watched = sockets.map { pollfd(fd: $0.descriptor, events: Int16(POLLIN), revents: 0) }
        guard poll(&watched, nfds_t(watched.count), timeout) > 0 else { return [] }
        var results: [(Data, String)] = []
        for socket in sockets {
            while let item = socket.receiveOne() { results.append(item) }
        }
        return results
    }
}
