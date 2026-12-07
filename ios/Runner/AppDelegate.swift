import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  // UIScene 구조에서는 채널을 여기서 만든다(Flutter 문서 「Platform channels」, 「UISceneDelegate」 이전 안내).
  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    NotificationChannel.register(with: engineBridge.applicationRegistrar.messenger())
  }

  override func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    NSLog("%@", deviceTokenLine(deviceToken))
    super.application(application, didRegisterForRemoteNotificationsWithDeviceToken: deviceToken)
  }

  override func application(
    _ application: UIApplication,
    didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    NSLog("APNs 등록 실패: %@", error.localizedDescription)
    super.application(application, didFailToRegisterForRemoteNotificationsWithError: error)
  }
}

/// 콘솔에 찍는 기기 토큰 한 줄. 시연자가 Mac mini 관리자 페이지 「설정」에 붙여 넣는다.
func deviceTokenLine(_ deviceToken: Data) -> String {
  "APNs 기기 토큰: " + deviceToken.map { String(format: "%02x", $0) }.joined()
}
