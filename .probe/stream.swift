// 調査用：URLSessionStreamTask が、ATSの前方秘匿性の条件を外したときに使える暗号方式を測る。
import Foundation
import Security

setbuf(stdout, nil)
let port = Int(CommandLine.arguments[2])!

final class Delegate: NSObject, URLSessionStreamDelegate {
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if let trust = challenge.protectionSpace.serverTrust { completionHandler(.useCredential, URLCredential(trust: trust)) } else { completionHandler(.performDefaultHandling, nil) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error as NSError? { print("NG \(error.domain) \(error.code) \(error.userInfo["_kCFStreamErrorCodeKey"] ?? "-")"); exit(1) }
    }
}
let configuration = URLSessionConfiguration.ephemeral
configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
configuration.tlsMaximumSupportedProtocolVersion = .TLSv12
let session = URLSession(configuration: configuration, delegate: Delegate(), delegateQueue: nil)
let task = session.streamTask(withHostName: "127.0.0.1", port: port)
task.resume()
task.startSecureConnection()
task.write(Data("x".utf8), timeout: 7) { error in
    if let error = error as NSError? { print("NG \(error.domain) \(error.code) \(error.userInfo["_kCFStreamErrorCodeKey"] ?? "-")"); exit(1) }
    print("OK"); exit(0)
}
DispatchQueue.main.asyncAfter(deadline: .now() + 9) { print("NG timeout"); exit(2) }
dispatchMain()
