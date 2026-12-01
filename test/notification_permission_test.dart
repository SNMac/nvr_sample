import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:nvr_sample/main.dart' as app;

// 알림 채널의 이름과 메서드는 네이티브와 맞춘 계약이다(docs/구현/플랫폼-채널.md 「채널」의 알림).
const _notificationChannel = MethodChannel('com.snmac.nvrsample/notification');

void main() {
  testWidgets('앱을 켜면 알림 권한을 요청한다', (tester) async {
    final calls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _notificationChannel,
      (call) async {
        calls.add(call.method);
        return true;
      },
    );

    app.main();
    await tester.pump();

    expect(calls, ['requestPermission']);
  });

  testWidgets('알림을 거부해도 화면이 뜬다', (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _notificationChannel,
      (call) async => false,
    );

    app.main();
    await tester.pump();

    expect(find.byType(app.MyHomePage), findsOneWidget);
  });

  testWidgets('알림 권한 요청이 실패해도 화면이 뜬다', (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _notificationChannel,
      (call) async => throw PlatformException(code: 'unavailable'),
    );

    app.main();
    await tester.pump();

    expect(find.byType(app.MyHomePage), findsOneWidget);
  });
}
