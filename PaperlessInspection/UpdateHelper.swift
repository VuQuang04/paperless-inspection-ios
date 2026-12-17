//
//  UpdateHelper.swift
//  无纸化点检 · iOS 版
//
//  与安卓共用服务端 GET /api/apk/version?code=1 接口检查版本。
//  注意：iOS 不能像安卓那样静默下载安装 IPA；这里只做「提示」，
//        实际更新需通过 TestFlight / App Store / 企业签名重新分发。
//

import UIKit

class UpdateHelper {

    enum CheckResult {
        case update(version: String, changelog: String)
        case latest
        case fail(String)
    }

    /// 本地版本名（Info.plist CFBundleShortVersionString）
    static func localVersionName() -> String {
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    /// iOS 的版本号基数：服务端比较用，固定传 1 即可拿到最新版本信息
    private static let iosVersionCode = 1

    /// 异步检查更新
    static func check(serverBase: String, completion: @escaping (CheckResult) -> Void) {
        guard let url = URL(string: serverBase + "/api/apk/version?code=\(iosVersionCode)") else {
            completion(.fail("地址无效")); return
        }
        URLSession.shared.dataTask(with: url) { data, resp, err in
            DispatchQueue.main.async {
                if let err = err { completion(.fail(err.localizedDescription)); return }
                guard let data = data,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    completion(.fail("解析失败")); return
                }
                let has = json["hasUpdate"] as? Bool ?? false
                let ver = json["versionName"] as? String ?? ""
                let log = json["changelog"] as? String ?? ""
                if has {
                    completion(.update(version: ver, changelog: log))
                } else {
                    completion(.latest)
                }
            }
        }.resume()
    }

    /// 提示更新。iOS 无法自安装，引导用户走分发渠道更新
    static func prompt(_ vc: UIViewController, version: String, changelog: String) {
        let ac = UIAlertController(
            title: "发现新版本 v\(version)",
            message: "\(changelog)\n\niOS 版请通过 TestFlight / App Store / 企业分发渠道更新（iOS 不允许 App 自行安装安装包）。",
            preferredStyle: .alert)
        ac.addAction(UIAlertAction(title: "知道了", style: .default))
        vc.present(ac, animated: true)
    }
}
