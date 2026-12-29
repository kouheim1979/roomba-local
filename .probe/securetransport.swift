// 調査用：SecureTransport（旧式の公開API）が、どの暗号方式を実際に使えるかを測る。
import Foundation
import Security

setbuf(stdout, nil)
let arguments = CommandLine.arguments
let mode = arguments[1]          // default / rsa / only-<hex> / list
let port = UInt16(arguments[2])!

guard let context = SSLCreateContext(nil, .clientSide, .streamType) else { print("NG コンテキストを作れない"); exit(1) }

if mode == "list" {
    var count = 0
    SSLGetNumberSupportedCiphers(context, &count)
    var suites = [SSLCipherSuite](repeating: 0, count: count)
    SSLGetSupportedCiphers(context, &suites, &count)
    print("SUPPORTED " + suites.prefix(count).map { String(format: "%04X", Int($0)) }.joined(separator: " "))
    exit(0)
}

var descriptor = socket(AF_INET, SOCK_STREAM, 0)
var address = sockaddr_in()
address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
address.sin_family = sa_family_t(AF_INET)
address.sin_port = port.bigEndian
address.sin_addr.s_addr = inet_addr("127.0.0.1")
let connected = withUnsafePointer(to: &address) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
}
guard connected == 0 else { print("NG connect \(errno)"); exit(1) }
var limit = timeval(tv_sec: 8, tv_usec: 0)
setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))

let holder = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
holder.pointee = descriptor
SSLSetIOFuncs(context, { connection, data, length in
    let file = connection.load(as: Int32.self)
    let wanted = length.pointee
    var total = 0
    while total < wanted {
        let count = read(file, data.advanced(by: total), wanted - total)
        if count == 0 { length.pointee = total; return errSSLClosedGraceful }
        if count < 0 { length.pointee = total; return errSSLClosedAbort }
        total += count
    }
    length.pointee = total
    return errSecSuccess
}, { connection, data, length in
    let file = connection.load(as: Int32.self)
    let wanted = length.pointee
    var total = 0
    while total < wanted {
        let count = write(file, data.advanced(by: total), wanted - total)
        if count <= 0 { length.pointee = total; return errSSLClosedAbort }
        total += count
    }
    length.pointee = total
    return errSecSuccess
})
SSLSetConnection(context, holder)
SSLSetProtocolVersionMin(context, .tlsProtocol12)
SSLSetProtocolVersionMax(context, .tlsProtocol12)
SSLSetSessionOption(context, .breakOnServerAuth, true)
var wanted: [SSLCipherSuite]?
switch mode {
case "rsa": wanted = [0x009D, 0x009C, 0x003D, 0x003C, 0x0035, 0x002F]
case let text where text.hasPrefix("only-"): wanted = [SSLCipherSuite(UInt16(text.dropFirst(5), radix: 16)!)]
default: break
}
if let wanted {
    let status = SSLSetEnabledCiphers(context, wanted, wanted.count)
    if status != errSecSuccess { print("NG 方式の指定を拒否 \(status)"); exit(1) }
}
var status: OSStatus
repeat { status = SSLHandshake(context) } while status == errSSLWouldBlock || status == errSSLPeerAuthCompleted
var negotiated: SSLCipherSuite = 0
SSLGetNegotiatedCipher(context, &negotiated)
print(status == errSecSuccess ? "OK 0x" + String(format: "%04X", Int(negotiated)) : "NG \(status)")
exit(status == errSecSuccess ? 0 : 1)
