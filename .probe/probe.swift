// 調査用：Network.framework / SecureTransport が、どの暗号方式を実際に使えるかを測る。
import Foundation
import Network
import Security

setbuf(stdout, nil)
let arguments = CommandLine.arguments
let mode = arguments[1]          // default / rsa / legacy / compat / only-<hex>
let port = UInt16(arguments[2])!

func options(_ mode: String) -> NWProtocolTLS.Options {
    let tls = NWProtocolTLS.Options()
    let sec = tls.securityProtocolOptions
    sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv12)
    if mode != "default13" { sec_protocol_options_set_max_tls_protocol_version(sec, .TLSv12) }
    switch mode {
    case "rsa":
        for suite: tls_ciphersuite_t in [.RSA_WITH_AES_256_GCM_SHA384, .RSA_WITH_AES_128_GCM_SHA256, .RSA_WITH_AES_256_CBC_SHA256, .RSA_WITH_AES_128_CBC_SHA256, .RSA_WITH_AES_256_CBC_SHA, .RSA_WITH_AES_128_CBC_SHA] {
            sec_protocol_options_append_tls_ciphersuite(sec, suite)
        }
    case "legacy": sec_protocol_options_append_tls_ciphersuite_group(sec, .legacy)
    case "compat": sec_protocol_options_append_tls_ciphersuite_group(sec, .compatibility)
    case let text where text.hasPrefix("only-"):
        sec_protocol_options_append_tls_ciphersuite(sec, tls_ciphersuite_t(rawValue: UInt16(text.dropFirst(5), radix: 16)!)!)
    default: break
    }
    sec_protocol_options_set_verify_block(sec, { _, _, done in done(true) }, .main)
    return tls
}

let connection = NWConnection(host: "127.0.0.1", port: .init(rawValue: port)!, using: NWParameters(tls: options(mode), tcp: .init()))
connection.stateUpdateHandler = { state in
    switch state {
    case .ready:
        let metadata = connection.metadata(definition: NWProtocolTLS.definition) as! NWProtocolTLS.Metadata
        let suite = sec_protocol_metadata_get_negotiated_tls_ciphersuite(metadata.securityProtocolMetadata)
        print("OK 0x" + String(format: "%04X", suite.rawValue)); exit(0)
    case .failed(let error), .waiting(let error): print("NG \(error)"); exit(1)
    default: break
    }
}
connection.start(queue: .main)
DispatchQueue.main.asyncAfter(deadline: .now() + 8) { print("NG timeout"); exit(2) }
dispatchMain()
