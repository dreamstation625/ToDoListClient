import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:todolistclient/app/app_state.dart';
import 'package:todolistclient/app/toast.dart';
import 'package:todolistclient/features/settings/settings_view.dart';
import 'package:todolistclient/platform/tray_manager.dart';

/// 托盘与「关闭窗口时隐藏到托盘」。
///
/// 锁住四件事：
///   1. 平台支持判定只在 Windows 为真，且非 Windows 不调通道；
///   2. 默认开启（关闭窗口隐藏到托盘），并会通知原生侧；
///   3. 切换后落盘，重启（新 AppState）能读回；
///   4. 设置页真实渲染「隐藏到托盘 / 直接退出」分段控件并切换状态。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('todolistclient/tray');
  late List<MethodCall> calls;

  setUp(() {
    calls = [];
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  group('PlatformTray', () {
    test('非 Windows 平台 supported 为 false，且不调通道', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final tray = PlatformTray();
      expect(tray.supported, isFalse);
      await tray.setCloseToTray(true);
      expect(calls, isEmpty);
    });

    test('Windows 上通过通道设置开关', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return {'closeToTray': true, 'tray': true};
      });
      final tray = PlatformTray();
      expect(tray.supported, isTrue);
      await tray.setCloseToTray(false);
      expect(calls.single.method, 'setCloseToTray');
      expect(calls.single.arguments, {'enabled': false});
    });

    test('通道抛 PlatformException 时吞掉，不打断设置流程', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'boom');
      });
      await PlatformTray().setCloseToTray(true);
    });
  });

  group('AppState 托盘偏好', () {
    test('默认开启，启动加载后通知原生侧', () async {
      final tray = _FakeTray();
      final state = AppState(tray: tray);
      addTearDown(state.dispose);

      await state.loadTrayPreference();
      expect(state.closeToTray, isTrue);
      expect(tray.calls, [true]);
    });

    test('切换后落盘，新实例能读回', () async {
      final tray = _FakeTray();
      final state = AppState(tray: tray);
      addTearDown(state.dispose);
      await state.loadTrayPreference();

      await state.setCloseToTray(false);
      expect(state.closeToTray, isFalse);
      expect(tray.calls, [true, false]);

      final again = AppState(tray: _FakeTray());
      addTearDown(again.dispose);
      await again.loadTrayPreference();
      expect(again.closeToTray, isFalse);
    });

    test('已有偏好时启动按偏好通知原生侧', () async {
      SharedPreferences.setMockInitialValues({'client.closeToTray': false});
      final tray = _FakeTray();
      final state = AppState(tray: tray);
      addTearDown(state.dispose);
      await state.loadTrayPreference();
      expect(state.closeToTray, isFalse);
      expect(tray.calls, [false]);
    });
  });

  group('设置页关闭窗口时区块', () {
    Widget page(AppState state, ToastCenter toast) => MaterialApp(
          home: Scaffold(body: SettingsView(state: state, toast: toast)),
        );

    testWidgets('Windows 显示「隐藏到托盘 / 直接退出」，点击切换', (tester) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final tray = _FakeTray();
      final state = AppState(tray: tray);
      final toast = ToastCenter();
      addTearDown(state.dispose);
      addTearDown(toast.dispose);
      await state.loadTrayPreference();

      await tester.pumpWidget(page(state, toast));
      await tester.pump();

      expect(find.text('关闭窗口时'), findsOneWidget);
      expect(find.text('隐藏到托盘'), findsOneWidget);
      expect(find.text('直接退出'), findsOneWidget);

      await tester.tap(find.text('直接退出'));
      await tester.pump();

      expect(state.closeToTray, isFalse);
      expect(tray.calls, [true, false]);
      toast.dismiss();
    });

    testWidgets('非 Windows 不出现该区块', (tester) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final state = AppState(tray: _FakeTray(supported: false));
      final toast = ToastCenter();
      addTearDown(state.dispose);
      addTearDown(toast.dispose);

      await tester.pumpWidget(page(state, toast));
      await tester.pump();

      expect(find.text('关闭窗口时'), findsNothing);
    });
  });
}

class _FakeTray implements TrayManager {
  _FakeTray({this.supported = true});

  @override
  final bool supported;
  final calls = <bool>[];

  @override
  Future<void> setCloseToTray(bool enabled) async {
    calls.add(enabled);
  }
}
