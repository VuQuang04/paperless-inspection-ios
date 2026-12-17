//
//  ViewController.swift
//  无纸化点检 · iOS 版
//
//  WKWebView 套壳：复用点检网页，原生负责扫码（原生相机）与在线更新提示。
//  与安卓 APK 完全相同的服务端与数据，只是原生外壳换成 Swift。
//

import UIKit
import WebKit

class ViewController: UIViewController, WKScriptMessageHandler, WKUIDelegate, WKNavigationDelegate, ScanViewControllerDelegate {

    // 与安卓一致的本地存储键
    private let PREFS  = UserDefaults.standard
    private let K_SERVER = "server_base"     // http://ip:8899
    private let K_HTTPS  = "server_https"    // https://ip:8443
    private let DEFAULT_HINT = "http://192.168.0.82:8899"
    private let CFG_PREFIX = "PCAPK|"
    private let BRIDGE = "iOSBridge"          // JS → 原生的 messageHandler 名

    private var webView: WKWebView!
    private var serverBase = ""
    private var serverHttps = ""
    private var pendingConfigMode = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .white
        setupWebView()

        serverBase = PREFS.string(forKey: K_SERVER) ?? ""
        serverHttps = PREFS.string(forKey: K_HTTPS) ?? ""
        if serverBase.isEmpty {
            promptServer()
        } else {
            startApp()
        }
    }

    // MARK: - WebView 配置

    private func setupWebView() {
        let config = WKWebViewConfiguration()
        let prefs = WKPreferences()
        prefs.javaScriptEnabled = true
        config.preferences = prefs
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        // JS → 原生：注册消息处理器
        config.userContentController.add(self, name: BRIDGE)

        // 原生 → JS：在文档末尾注入与安卓同构的 AndroidScan 桥接对象
        let version = UpdateHelper.localVersionName()
        let js = bridgeScript(version: version)
        let script = WKUserScript(source: js, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
        config.userContentController.addUserScript(script)

        let wv = WKWebView(frame: view.bounds, configuration: config)
        wv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        wv.uiDelegate = self
        wv.navigationDelegate = self
        view.addSubview(wv)
        webView = wv
    }

    /// 注入脚本：定义 window.AndroidScan（与安卓 APK 同签名），并接管网页扫码入口 → 原生扫码
    private func bridgeScript(version: String) -> String {
        let v = Self.jsString(version)
        return """
        (function(){
          if (window.__iosScanInjected) return;
          window.__iosScanInjected = true;
          window.__iosScanPending = null;

          function post(action, extra){
            var body = { action: action };
            if (extra) { for (var k in extra){ body[k] = extra[k]; } }
            try { window.webkit.messageHandlers.\(BRIDGE).postMessage(body); } catch(e) {}
          }

          window.AndroidScan = {
            version: function(){ return "ios"; },
            appVersion: function(){ return \(v); },
            start: function(){ post('start'); },
            checkUpdate: function(){ post('checkUpdate'); },
            reconfig: function(){ post('reconfig'); },
            notify: function(text){
              var cb = window.__iosScanPending; window.__iosScanPending = null;
              if (cb) { try { cb(text); } catch(e){} }
            }
          };

          function hook(){
            try {
              if (window.App && window.App.ScanUI){
                window.App.ScanUI.open = function(opts){
                  opts = opts || {};
                  window.__iosScanPending = opts.onText || null;
                  window.AndroidScan.start();
                };
              }
            } catch(e){}
          }
          hook(); setTimeout(hook, 300); setTimeout(hook, 1200);
        })();
        """
    }

    private func startApp() {
        guard let url = URL(string: serverBase + "/") else { promptServer(); return }
        webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15))
        // 启动后静默检查一次更新
        UpdateHelper.check(serverBase: serverBase) { [weak self] result in
            guard let self = self, case .update(let ver, let log) = result else { return }
            UpdateHelper.prompt(self, version: ver, changelog: log)
        }
    }

    // MARK: - 首次配置（扫码 / 手动）

    private func promptServer() {
        let ac = UIAlertController(
            title: "连接点检服务器",
            message: "首次使用需要连接服务器。推荐「扫码配置」：在电脑打开点检系统 →「我的」→ 安卓 APK 点检程序，用本 App 扫那个二维码，即可自动配好内网与 HTTPS 地址，只需设置一次。",
            preferredStyle: .alert)
        ac.addAction(UIAlertAction(title: "扫码配置（推荐）", style: .default) { [weak self] _ in self?.startConfigScan() })
        ac.addAction(UIAlertAction(title: "手动输入地址", style: .default) { [weak self] _ in self?.promptManual() })
        present(ac, animated: true)
    }

    private func startConfigScan() {
        pendingConfigMode = true
        let scan = ScanViewController()
        scan.delegate = self
        scan.tipText = "请扫描「我的」页面上的 APK 配置二维码"
        scan.modalPresentationStyle = .fullScreen
        present(scan, animated: true)
    }

    private func promptManual() {
        let ac = UIAlertController(title: "手动输入服务器地址", message: "输入电脑点检服务的内网地址（手机与电脑需同一 WiFi）。HTTPS 地址自动按 8443 端口推导。", preferredStyle: .alert)
        ac.addTextField { tf in
            tf.text = self.DEFAULT_HINT
            tf.keyboardType = .URL
            tf.autocapitalizationType = .none
        }
        ac.addAction(UIAlertAction(title: "确定", style: .default) { [weak self] _ in
            guard let self = self else { return }
            let v = ac.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self.applyRawConfig(v.isEmpty ? self.DEFAULT_HINT : v)
        })
        ac.addAction(UIAlertAction(title: "返回", style: .cancel) { [weak self] _ in self?.promptServer() })
        present(ac, animated: true)
    }

    /// 解析配置码：PCAPK|http|https / 纯 URL / 裸 IP
    private func applyRawConfig(_ raw: String) {
        var http = "", https = ""
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix(CFG_PREFIX) {
            let parts = s.split(separator: "|").map(String.init)
            if parts.count > 1 { http = parts[1].trimmingCharacters(in: .whitespaces) }
            if parts.count > 2 { https = parts[2].trimmingCharacters(in: .whitespaces) }
        } else {
            http = s
        }
        if !http.isEmpty && !http.hasPrefix("http") { http = "http://" + http }
        if !https.isEmpty && !https.hasPrefix("http") { https = "https://" + https }
        http = http.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        https = https.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        if http.isEmpty { promptServer(); return }
        if https.isEmpty { https = deriveHttps(http) }

        PREFS.set(http, forKey: K_SERVER)
        PREFS.set(https, forKey: K_HTTPS)
        serverBase = http; serverHttps = https
        startApp()
    }

    private func deriveHttps(_ http: String) -> String {
        guard let u = URL(string: http), let host = u.host else { return "" }
        return "https://" + host + ":8443"
    }

    // MARK: - WKScriptMessageHandler（JS → 原生）

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard message.name == BRIDGE,
              let body = message.body as? [String: Any],
              let action = body["action"] as? String else { return }
        switch action {
        case "start":
            startCheckScan()
        case "checkUpdate":
            UpdateHelper.check(serverBase: serverBase) { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .update(let ver, let log):
                    UpdateHelper.prompt(self, version: ver, changelog: log)
                case .latest:
                    self.toast("已是最新版本")
                case .fail(let msg):
                    self.toast("检查更新失败：\(msg)")
                }
            }
        case "reconfig":
            PREFS.removeObject(forKey: K_SERVER)
            PREFS.removeObject(forKey: K_HTTPS)
            serverBase = ""; serverHttps = ""
            promptServer()
        default:
            break
        }
    }

    private func startCheckScan() {
        let scan = ScanViewController()
        scan.delegate = self
        scan.tipText = "把设备二维码放进取景框"
        scan.modalPresentationStyle = .fullScreen
        present(scan, animated: true)
    }

    // MARK: - ScanViewControllerDelegate

    func scanViewController(_ vc: ScanViewController, didScan text: String) {
        if pendingConfigMode {
            pendingConfigMode = false
            applyRawConfig(text)
            return
        }
        // 把扫码结果回传给网页的 onText 回调（与安卓一致）
        let js = "window.AndroidScan.notify(\(Self.jsString(text)));"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    // MARK: - WKUIDelegate（网页 alert/confirm 用系统弹窗显示）

    func webView(_ webView: WKWebView,
                 runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping () -> Void) {
        let ac = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        ac.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler() })
        present(ac, animated: true)
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (Bool) -> Void) {
        let ac = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        ac.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler(true) })
        ac.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
        present(ac, animated: true)
    }

    // MARK: - 工具

    private func toast(_ msg: String) {
        let ac = UIAlertController(title: nil, message: msg, preferredStyle: .alert)
        ac.addAction(UIAlertAction(title: "确定", style: .default))
        present(ac, animated: true)
    }

    /// 把 Swift 字符串转成 JS 字符串字面量（含引号 + 转义）
    static func jsString(_ s: String) -> String {
        var out = "\""
        for ch in s.unicodeScalars {
            switch ch.value {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            default:
                if ch.value < 0x20 { out += String(format: "\\u%04X", ch.value) }
                else { out.unicodeScalars.append(ch) }
            }
        }
        return out + "\""
    }
}
