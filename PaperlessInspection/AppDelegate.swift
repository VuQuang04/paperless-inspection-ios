//
//  AppDelegate.swift
//  无纸化点检 · iOS 版
//
//  说明：本 App 是点检网页的 WKWebView 套壳，原生负责扫码与在线更新提示，
//        网页负责全部点检 UI、数据同步与照片上传。与安卓 APK 共用同一套服务端。
//

import UIKit

@main
class AppDelegate: UIResponder, UIApplicationDelegate {

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        return true
    }

    // MARK: UISceneSession Lifecycle

    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        return UISceneConfiguration(name: "Default Configuration",
                                    sessionRole: connectingSceneSession.role)
    }
}
