import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:todolistclient/app/app_state.dart';
import 'package:todolistclient/app/client_version.dart';
import 'package:todolistclient/app/toast.dart';
import 'package:todolistclient/app/version_label.dart';
import 'package:todolistclient/features/connect/connect_page.dart';
import 'package:todolistclient/features/settings/settings_view.dart';

/// 客户端版本号显示。
///
/// 正式发布的版本号必须与 tag 一致：tag `v0.0.2` 构建出的安装包，
/// Android 的 versionName 与 Windows 的 ProductVersion 都是 `0.0.2`，
/// 界面补回 `v` 前缀显示为 `v0.0.2`。预发布版本号带 `-pre` 后缀
/// （如 `0.0.2-pre.7`、`0.0.2-pre`），同样原样带前缀显示。这里锁住
/// 格式化逻辑与三处展示位。
void main() {
  group('formatClientVersion', () {
    test('补回 v 前缀，与发布 tag 一致', () {
      expect(formatClientVersion('0.0.2'), 'v0.0.2');
    });

    test('预发布版本号保留 -pre 后缀', () {
      expect(formatClientVersion('0.0.2-pre.7'), 'v0.0.2-pre.7');
      expect(formatClientVersion('0.0.2-pre'), 'v0.0.2-pre');
    });

    test('已有 v 前缀不重复补', () {
      expect(formatClientVersion('v0.0.2'), 'v0.0.2');
    });

    test('空值与空白返回 null（界面整块隐藏）', () {
      expect(formatClientVersion(null), isNull);
      expect(formatClientVersion(''), isNull);
      expect(formatClientVersion('   '), isNull);
      expect(formatClientVersion(' 0.0.2 '), 'v0.0.2');
    });
  });

  test('loadClientVersion 从安装包版本读取并格式化', () async {
    PackageInfo.setMockInitialValues(
      appName: '待办',
      packageName: 'com.dreamstation625.todolistclient',
      version: '0.0.2',
      buildNumber: '123',
      buildSignature: '',
    );
    expect(await loadClientVersion(), 'v0.0.2');
  });

  testWidgets('ClientVersionLabel：无版本号时不占位', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: ClientVersionLabel(version: null))),
    );
    expect(find.byType(Text), findsNothing);
  });

  testWidgets('设置页实例信息显示客户端版本', (tester) async {
    final state = AppState()..debugSetClientVersion('v0.0.2');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsView(state: state, toast: ToastCenter()),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('客户端版本'), findsOneWidget);
    expect(find.text('v0.0.2'), findsOneWidget);
  });

  testWidgets('连接页底部显示客户端版本', (tester) async {
    final state = AppState()..debugSetClientVersion('v0.0.2-pre.7');
    await tester.pumpWidget(MaterialApp(home: ConnectPage(state: state)));
    expect(find.text('v0.0.2-pre.7'), findsOneWidget);
  });
}
