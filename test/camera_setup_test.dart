import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hera/screens/camera_setup_screen.dart';
import 'package:hera/services/android_capture_service.dart';
import 'package:hera/services/assessment_store.dart';
import 'package:hera/services/user_settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const full = {
    'phone': 'a/b', 'torch': true, 'exposureLock': true,
    'whiteBalanceLock': true, 'manualSensor': true, 'raw': true,
    'srgbCurve': true, 'distance': 'approximate',
  };

  void phone(Map<String, Object?> values, {bool depth = false}) =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        ..setMockMethodCallHandler(
            AndroidCaptureService.channel, (_) async => values)
        ..setMockMethodCallHandler(
            const MethodChannel('hera/depth'), (_) async => depth);

  Future<void> finish(WidgetTester tester, {String depth = '❌'}) async {
    await tester.pumpWidget(MaterialApp(
        key: UniqueKey(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.push<bool>(
                context,
                MaterialPageRoute(
                    builder: (_) =>
                        CameraSetupScreen(store: AssessmentStore()))),
            child: const Text('開啟'),
          ),
        )));
    await tester.tap(find.text('開啟'));
    await tester.pumpAndSettle();
    expect(find.textContaining('$depth AR 深度'), findsOneWidget);
    await tester.tap(find.text('先跳過校正，繼續'));
    await tester.pumpAndSettle();
    expect(find.text('開啟'), findsOneWidget);
  }

  testWidgets('依手機能力決定模式，換手機要重新檢查', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    SharedPreferences.setMockInitialValues({});
    final settings = UserSettingsService();

    phone(full, depth: true);
    expect(await CameraSetupScreen.isNeeded(), true);
    await finish(tester, depth: '✅');
    expect(await settings.getAdvancedCamera(), true);
    expect(await CameraSetupScreen.isNeeded(), false);

    // 使用者自己關掉後，再次檢查同一支手機不會改回來。
    await settings.setAdvancedCamera(false);
    await finish(tester, depth: '✅');
    expect(await settings.getAdvancedCamera(), false);

    await settings.setAdvancedCamera(true);
    phone({...full, 'phone': 'c/d', 'raw': false});
    expect(await CameraSetupScreen.isNeeded(), true);
    await finish(tester);
    expect(await settings.getAdvancedCamera(), false);
    debugDefaultTargetPlatformOverride = null;
  });
}
