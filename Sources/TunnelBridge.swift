import Foundation
import WebKit
import UIKit
import Frpios

/// 网页端隧道桥：把 device-report.js 里的 KedaziTunnel.startTunnel 调用
/// 转成进程内 frpc（Go 静态库 Frpios.xcframework）的启动。
///
/// iOS 不允许普通 App 启动子进程，所以这里不再 exec frpc 可执行文件，
/// 而是直接在当前 App 进程里跑 frp 的 client.Service（gomobile 打包）。
final class TunnelBridge: NSObject, WKScriptMessageHandler {
    weak var webView: WKWebView?
    private let defaults = UserDefaults.standard
    private var bgTask: UIBackgroundTaskIdentifier = .invalid

    private enum Keys {
        static let serverAddr = "kedazi_tunnel_serverAddr"
        static let serverPort = "kedazi_tunnel_serverPort"
        static let token = "kedazi_tunnel_token"
        static let remotePort = "kedazi_tunnel_remotePort"
        static let desired = "kedazi_tunnel_desired"
    }

    // MARK: - JS -> native

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard let body = message.body as? [String: Any],
              let action = body["action"] as? String,
              let callbackId = body["callbackId"] as? String else { return }

        switch action {
        case "startTunnel":
            let serverAddr = body["serverAddr"] as? String ?? ""
            let serverPort = body["serverPort"] as? Int ?? 7000
            let token = body["token"] as? String ?? ""
            let remotePort = body["remotePort"] as? Int ?? 0
            guard !serverAddr.isEmpty, !token.isEmpty, remotePort > 0 else {
                resolve(callbackId, ["started": false, "error": "隧道参数不完整"])
                return
            }
            defaults.set(serverAddr, forKey: Keys.serverAddr)
            defaults.set(serverPort, forKey: Keys.serverPort)
            defaults.set(token, forKey: Keys.token)
            defaults.set(remotePort, forKey: Keys.remotePort)
            defaults.set(true, forKey: Keys.desired)

            let err = FrpiosStart(serverAddr, serverPort, token, remotePort)
            if err.isEmpty {
                beginBackgroundTask()
                // 音频后台模式保活：退到后台后 frpc 不再被系统挂起。
                _ = AudioKeepAlive.shared.start()
                resolve(callbackId, ["started": true, "remotePort": remotePort])
            } else {
                resolve(callbackId, ["started": false, "error": err])
            }

        case "stopTunnel":
            defaults.set(false, forKey: Keys.desired)
            AudioKeepAlive.shared.stop()
            FrpiosStop()
            resolve(callbackId, ["stopped": true])

        case "getTunnelStatus":
            let running = FrpiosStatus() == "running"
            resolve(callbackId, [
                "running": running,
                "remotePort": defaults.integer(forKey: Keys.remotePort)
            ])

        default:
            resolve(callbackId, ["error": "unknown action"])
        }
    }

    // MARK: - lifecycle

    /// App 回到前台时，如果之前用户要求开隧道，就按保存的参数重新拉起。
    func resumeIfDesired() {
        guard defaults.bool(forKey: Keys.desired) else { return }
        let serverAddr = defaults.string(forKey: Keys.serverAddr) ?? ""
        let token = defaults.string(forKey: Keys.token) ?? ""
        let remotePort = defaults.integer(forKey: Keys.remotePort)
        guard !serverAddr.isEmpty, !token.isEmpty, remotePort > 0 else { return }
        let err = FrpiosStart(serverAddr, defaults.integer(forKey: Keys.serverPort), token, remotePort)
        if err.isEmpty {
            beginBackgroundTask()
            _ = AudioKeepAlive.shared.start()
        }
    }

    /// 申请一段后台执行时间，让 frpc 在 App 刚退到后台时还能撑一会儿；
    /// iOS 对后台驻留有系统级限制，时间到后隧道会暂停、回前台自动恢复。
    func beginBackgroundTask() {
        guard bgTask == .invalid else { return }
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "kedazi-tunnel") { [weak self] in
            self?.endBackgroundTask()
        }
    }

    func endBackgroundTask() {
        guard bgTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(bgTask)
        bgTask = .invalid
    }

    // MARK: - helper

    private func resolve(_ callbackId: String, _ payload: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        let js = "window.__kedaziTunnelResolve(\(Self.jsString(callbackId)), \(Self.jsString(json)));"
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    private static func jsString(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
              let out = String(data: data, encoding: .utf8) else { return "\"\"" }
        return String(out.dropFirst().dropLast())
    }
}
