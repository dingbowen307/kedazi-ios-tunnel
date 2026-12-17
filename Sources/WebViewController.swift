import UIKit
import WebKit
import CryptoKit

/// 课搭子 iOS 客户端：纯 WKWebView 壳，不依赖 CocoaPods / 动态框架。
///
/// 打开 https://kedazi.eu.cc，并把 iPhone 本机设备信息通过 JS 桥交给网页，
/// 由网页上报给服务端。单二进制、无内嵌 framework，侧载重签时不会因为
/// 框架签名丢失而在启动阶段闪退。
final class WebViewController: UIViewController, WKScriptMessageHandler, WKNavigationDelegate {
    private var webView: WKWebView!
    private let tunnelBridge = TunnelBridge()

    override func loadView() {
        let config = WKWebViewConfiguration()
        let controller = WKUserContentController()
        controller.add(self, name: "kedaziDevice")
        controller.add(tunnelBridge, name: "kedaziTunnel")
        tunnelBridge.webView = nil
        controller.addUserScript(
            WKUserScript(
                source: Self.bridgeScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
        )
        config.userContentController = controller
        if #available(iOS 14.0, *) {
            config.defaultWebpagePreferences.allowsContentJavaScript = true
        }

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        // 铺满整屏：不做安全区自动内缩，避免上下留黑边。
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.automaticallyAdjustsScrollIndicatorInsets = false
        if #available(iOS 11.0, *) {
            webView.scrollView.contentInset = .zero
            webView.scrollView.scrollIndicatorInsets = .zero
        }
        self.webView = webView
        tunnelBridge.webView = webView
        self.view = webView
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 兼容模式（缺启动屏）时系统会以缩小尺寸布局，这里强制贴合容器。
        webView.frame = view.bounds
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        guard let url = URL(string: "https://kedazi.eu.cc") else { return }
        webView.load(URLRequest(url: url))
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func appDidBecomeActive() {
        tunnelBridge.resumeIfDesired()
    }

    // MARK: - JS -> native

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == "kedaziDevice",
              let body = message.body as? [String: Any],
              let action = body["action"] as? String,
              action == "getDeviceInfo",
              let callbackId = body["callbackId"] as? String else { return }

        let info = Self.deviceInfo()
        guard let data = try? JSONSerialization.data(withJSONObject: info),
              let json = String(data: data, encoding: .utf8) else { return }
        let js = "window.__kedaziDeviceResolve(\(Self.jsString(callbackId)), \(Self.jsString(json)));"
        DispatchQueue.main.async {
            self.webView.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    // MARK: - 下载链接交给系统浏览器

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if let url = navigationAction.request.url,
           let ext = url.pathExtension.lowercased() as String?,
           ext == "apk" || ext == "ipa" {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    // MARK: - 本机设备信息

    private static func deviceInfo() -> [String: Any] {
        let device = UIDevice.current
        let screen = UIScreen.main
        let bounds = screen.nativeBounds
        let vendorId = device.identifierForVendor?.uuidString ?? ""
        let model = machineIdentifier()
        let unique = sha256(vendorId.isEmpty ? model : vendorId)

        return [
            "platform": "ios",
            "model": model,
            "brand": "Apple",
            "board": model,
            "hardware": model,
            "os_ver": device.systemVersion,
            "vendor_id": vendorId,
            "unique_id": unique,
            "resolution": "\(Int(bounds.width))*\(Int(bounds.height))",
            "dpi": String(format: "%.2f", screen.scale),
            "cpu_ar": "arm64",
            "locale": Locale.preferredLanguages.first ?? "zh-Hans"
        ]
    }

    private static func machineIdentifier() -> String {
        var systemInfo = utsname()
        uname(&systemInfo)
        let mirror = Mirror(reflecting: systemInfo.machine)
        var identifier = ""
        for child in mirror.children {
            if let value = child.value as? Int8, value != 0 {
                identifier.append(Character(UnicodeScalar(UInt8(value))))
            }
        }
        return identifier.isEmpty ? "iPhone" : identifier
    }

    private static func sha256(_ text: String) -> String {
        guard let data = text.data(using: .utf8) else { return "" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func jsString(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
              let out = String(data: data, encoding: .utf8) else { return "\"\"" }
        // 去掉数组的方括号，得到合法的 JS 字符串字面量
        return String(out.dropFirst().dropLast())
    }

    private static let bridgeScript = """
    (function () {
      window.__kedaziDeviceResolvers = window.__kedaziDeviceResolvers || {};
      window.__kedaziDeviceResolve = function (id, json) {
        var resolve = window.__kedaziDeviceResolvers[id];
        if (!resolve) return;
        delete window.__kedaziDeviceResolvers[id];
        try { resolve(JSON.parse(json)); } catch (e) { resolve({}); }
      };
      var seq = 0;
      var getDeviceInfo = function () {
        return new Promise(function (resolve) {
          var id = "d" + (++seq) + "_" + Date.now();
          window.__kedaziDeviceResolvers[id] = resolve;
          window.webkit.messageHandlers.kedaziDevice.postMessage({
            action: "getDeviceInfo",
            callbackId: id
          });
        });
      };
      window.Capacitor = window.Capacitor || {};
      window.Capacitor.Plugins = window.Capacitor.Plugins || {};
      window.Capacitor.Plugins.KedaziDevice = { getDeviceInfo: getDeviceInfo };

      window.__kedaziTunnelResolvers = window.__kedaziTunnelResolvers || {};
      window.__kedaziTunnelResolve = function (id, json) {
        var resolve = window.__kedaziTunnelResolvers[id];
        if (!resolve) return;
        delete window.__kedaziTunnelResolvers[id];
        try { resolve(JSON.parse(json)); } catch (e) { resolve({}); }
      };
      var tunnelSeq = 0;
      var tunnelCall = function (action, payload) {
        return new Promise(function (resolve) {
          var id = "t" + (++tunnelSeq) + "_" + Date.now();
          window.__kedaziTunnelResolvers[id] = resolve;
          var msg = payload || {};
          msg.action = action;
          msg.callbackId = id;
          window.webkit.messageHandlers.kedaziTunnel.postMessage(msg);
        });
      };
      window.Capacitor.Plugins.KedaziTunnel = {
        startTunnel: function (opts) { return tunnelCall("startTunnel", opts); },
        stopTunnel: function () { return tunnelCall("stopTunnel", {}); },
        getTunnelStatus: function () { return tunnelCall("getTunnelStatus", {}); }
      };
    })();
    """
}
