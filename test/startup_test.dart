import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:todolistclient/app/app_state.dart';
import 'package:todolistclient/app/toast.dart';
import 'package:todolistclient/features/connect/connect_page.dart';
import 'package:todolistclient/features/settings/settings_view.dart';
import 'package:todolistclient/platform/startup_manager.dart';

/// 开机自启动（Windows）。
///
/// 锁住四件事：
///   1. 通道状态字符串到枚举的映射，未知值归 unavailable 而不是「未开启」；
///   2. 平台支持判定只在 Windows 为真；
///   3. AppState 以系统回报为准，不把请求值当成结果回写；
///   4. 设置页真实渲染：可开关、被用户禁用时给「打开系统设置」入口。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('todolistclient/startup');
  late List<MethodCall> calls;

  void mockChannel(Map<String, Object?> responses) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return responses[call.method];
    });
  }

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

  group('PlatformStartup', () {
    test('非 Windows 平台 supported 为 false，且不调通道', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final manager = PlatformStartup();
      expect(manager.supported, isFalse);
      expect(await manager.getStatus(), StartupStatus.unsupported);
      expect(await manager.setEnabled(true), StartupStatus.unsupported);
      expect(calls, isEmpty);
    });

    test('Windows 上把通道返回的 status 映射成枚举', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      mockChannel({
        'get': {'status': 'disabled'},
        'set': {'status': 'enabled'},
      });
      final manager = PlatformStartup();
      expect(manager.supported, isTrue);
      expect(await manager.getStatus(), StartupStatus.disabled);
      expect(await manager.setEnabled(true), StartupStatus.enabled);
      expect(calls.last.method, 'set');
      expect(calls.last.arguments, {'enabled': true});
    });

    test('未知 status 归为 unavailable，不冒充未开启', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      mockChannel({
        'get': {'status': 'something-new'},
        'set': {'status': 'disabledByUser'},
      });
      final manager = PlatformStartup();
      expect(await manager.getStatus(), StartupStatus.unavailable);
      expect(await manager.setEnabled(true), StartupStatus.disabledByUser);
    });

    test('通道抛 PlatformException 时返回 unavailable', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'boom');
      });
      final manager = PlatformStartup();
      expect(await manager.getStatus(), StartupStatus.unavailable);
      expect(await manager.setEnabled(false), StartupStatus.unavailable);
    });
  });

  group('AppState 开机自启动', () {
    test('setStartupEnabled 返回系统真实状态，不覆盖请求值', () async {
      final startup = _FakeStartup(
        status: StartupStatus.disabled,
        onSet: (enabled) => StartupStatus.disabledByPolicy,
      );
      final state = AppState(startup: startup);
      addTearDown(state.dispose);

      final status = await state.setStartupEnabled(true);
      expect(status, StartupStatus.disabledByPolicy);
      expect(state.startupStatus, StartupStatus.disabledByPolicy);
      expect(startup.enabledCalls, [true]);
    });

    test('loadStartupStatus 读系统状态', () async {
      final startup = _FakeStartup(status: StartupStatus.disabledByUser);
      final state = AppState(startup: startup);
      addTearDown(state.dispose);
      await state.loadStartupStatus();
      expect(state.startupStatus, StartupStatus.disabledByUser);
    });

    test('不支持平台不调通道，状态固定 unsupported', () async {
      final startup = _FakeStartup(status: StartupStatus.enabled, supported: false);
      final state = AppState(startup: startup);
      addTearDown(state.dispose);
      await state.loadStartupStatus();
      expect(state.startupStatus, StartupStatus.unsupported);
      expect(await state.setStartupEnabled(true), StartupStatus.unsupported);
      expect(startup.enabledCalls, isEmpty);
    });
  });

  group('设置页开机自启动区块', () {
    Widget page(AppState state, ToastCenter toast) => MaterialApp(
          home: Scaffold(body: SettingsView(state: state, toast: toast)),
        );

    testWidgets('显示开关与状态文案，点击后切换为已开启', (tester) async {
      tester.view.physicalSize = const Size(900, 2200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final startup = _FakeStartup(status: StartupStatus.disabled);
      final state = AppState(startup: startup);
      final toast = ToastCenter();
      addTearDown(state.dispose);
      addTearDown(toast.dispose);

      await tester.pumpWidget(page(state, toast));
      await tester.pump();

      expect(find.text('开机自启动'), findsOneWidget);
      expect(find.text('未开启，登录后不会自动启动'), findsOneWidget);
      expect(find.widgetWithText(GhostButton, '开启开机自启动'), findsOneWidget);

      await tester.tap(find.widgetWithText(GhostButton, '开启开机自启动'));
      await tester.pump();
      await tester.pump();

      expect(find.text('已开启，登录 Windows 后自动启动'), findsOneWidget);
      expect(find.widgetWithText(GhostButton, '关闭开机自启动'), findsOneWidget);
      expect(startup.enabledCalls, [true]);
      // 轻提示的定时器由 toast.dispose 收掉，否则测试收尾会报 pending timer。
      toast.dismiss();
    });

    testWidgets('被用户禁用时不给开关，给「打开系统设置」', (tester) async {
      tester.view.physicalSize = const Size(900, 2200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final state = AppState(
        startup: _FakeStartup(status: StartupStatus.disabledByUser),
      );
      final toast = ToastCenter();
      addTearDown(state.dispose);
      addTearDown(toast.dispose);

      await tester.pumpWidget(page(state, toast));
      await tester.pump();

      expect(find.text('已在系统设置里关闭，需手动重新开启'), findsOneWidget);
      expect(find.widgetWithText(GhostButton, '开启开机自启动'), findsNothing);
      expect(find.widgetWithText(GhostButton, '打开系统设置'), findsOneWidget);
    });

    testWidgets('平台不支持时整块不出现', (tester) async {
      tester.view.physicalSize = const Size(900, 2200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final state = AppState(
        startup: _FakeStartup(status: StartupStatus.unsupported, supported: false),
      );
      final toast = ToastCenter();
      addTearDown(state.dispose);
      addTearDown(toast.dispose);

      await tester.pumpWidget(page(state, toast));
      await tester.pump();

      expect(find.text('开机自启动'), findsNothing);
    });

    testWidgets('连接页不显示开机自启动（只属于设置页）', (tester) async {
      final state = AppState(startup: _FakeStartup(status: StartupStatus.disabled));
      addTearDown(state.dispose);
      await tester.pumpWidget(MaterialApp(home: ConnectPage(state: state)));
      expect(find.text('开机自启动'), findsNothing);
    });
  });
}

class _FakeStartup implements StartupManager {
  _FakeStartup({
    required this.status,
    this.supported = true,
    this.onSet,
  });

  StartupStatus status;
  @override
  final bool supported;
  final StartupStatus Function(bool enabled)? onSet;
  final enabledCalls = <bool>[];

  @override
  Future<StartupStatus> getStatus() async => status;

  @override
  Future<StartupStatus> setEnabled(bool enabled) async {
    enabledCalls.add(enabled);
    status = onSet?.call(enabled) ??
        (enabled ? StartupStatus.enabled : StartupStatus.disabled);
    return status;
  }
}
