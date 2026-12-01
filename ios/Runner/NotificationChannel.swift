import Flutter
import UIKit
import UserNotifications

/// 알림 채널의 MethodChannel 쪽. Flutter는 `lib/notification_channel.dart`다.
enum NotificationChannel {
  static let name = "com.snmac.nvrsample/notification"

  static func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: name, binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "requestPermission":
        requestPermission(result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// 허용 여부(Bool)를 돌려준다. 허용하면 APNs에 등록하고, 기기 토큰은 `AppDelegate`가 콘솔에 찍는다.
  /// 이미 답한 권한이면 iOS가 창을 다시 띄우지 않으므로, 앱을 켤 때마다 불러 토큰을 찍는다.
  private static func requestPermission(result: @escaping FlutterResult) {
    // 앱 아이콘 배지는 쓰지 않는다(F-알람-02).
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) {
      granted, error in
      DispatchQueue.main.async {
        if let error {
          result(
            FlutterError(
              code: "requestPermission", message: error.localizedDescription, details: nil))
          return
        }
        if granted {
          UIApplication.shared.registerForRemoteNotifications()
        }
        result(granted)
      }
    }
  }
}

/// 콘솔에 찍는 기기 토큰 한 줄. 시연자가 Mac mini 관리자 페이지 「설정」에 붙여 넣는다.
func deviceTokenLine(_ deviceToken: Data) -> String {
  "APNs 기기 토큰: " + deviceToken.map { String(format: "%02x", $0) }.joined()
}
