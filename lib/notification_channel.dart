import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 알림 채널의 MethodChannel 쪽. 네이티브는 `ios/Runner/NotificationChannel.swift`다.
class NotificationChannel {
  const NotificationChannel();

  static const _channel = MethodChannel('com.snmac.nvrsample/notification');

  /// 알림 권한을 요청하고 허용 여부를 돌려준다.
  ///
  /// 허용하면 네이티브가 APNs에 등록하고 기기 토큰을 콘솔에 찍는다.
  /// 이미 답한 권한이면 iOS가 창을 다시 띄우지 않고 그 답을 돌려준다.
  /// 요청이 실패하면 거부와 같이 `false`다. 앱은 그대로 쓰고 알림만 오지 않는다.
  Future<bool> requestPermission() async {
    try {
      return await _channel.invokeMethod<bool>('requestPermission') ?? false;
    } on PlatformException catch (error) {
      debugPrint('알림 권한 요청 실패: $error');
      return false;
    }
  }
}
