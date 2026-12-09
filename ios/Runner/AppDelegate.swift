import Flutter
import UIKit

@main
// ⚠️ **必须实现 `FlutterImplicitEngineDelegate`**(官方 agent-starter-flutter `9e757ec`):
//   iOS 27 会终止**没有采用 UIScene 生命周期**的 app
//   ⇒ 采用 UIScene 后,app delegate 的 `window` 是 nil
//   ⇒ 插件注册**不能**留在 `didFinishLaunchingWithOptions` 里
//   ⇒ 必须挪到 `didInitializeImplicitFlutterEngine`(用 engineBridge 的 pluginRegistry)。
//   ⇒ Flutter 的自动迁移器在这里不触发 —— AppDelegate 不匹配任何模板。
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
    override func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        return super.application(application, didFinishLaunchingWithOptions: launchOptions)
    }

    func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
        GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    }
}
