import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:todolistclient/app/app_state.dart';
import 'package:todolistclient/app/toast.dart';
import 'package:todolistclient/data/api.dart';
import 'package:todolistclient/data/api_client.dart';
import 'package:todolistclient/design/app_theme.dart';
import 'package:todolistclient/features/connect/connect_page.dart';
import 'package:todolistclient/features/tasks/task_detail.dart';

/// 提示气泡（toast）的回归测试。
///
/// 锁住四件事：
///   1. 成功提示走 [ToastTone.success]（绿色对勾），停留更久；
///   2. 提示层挂在 Navigator 之上——压栈的整页（任务详情）盖不住它，
///      「已保存」在详情页里必须看得见（这是真实出现过的 bug）；
///   3. 点击关闭按钮可立即关掉；
///   4. 保存成功后气泡文案是「已保存」，点关闭后消失。
void main() {
  test('ToastCenter：success / show / error 三种语气，后一条覆盖前一条', () {
    final toast = ToastCenter();
    addTearDown(toast.dispose);

    toast.success('已保存');
    expect(toast.current?.tone, ToastTone.success);
    expect(toast.current?.text, '已保存');

    toast.show('今天不再显示');
    expect(toast.current?.tone, ToastTone.neutral);

    toast.error('失败了');
    expect(toast.current?.tone, ToastTone.danger);
    toast.dismiss();
    expect(toast.current, isNull);
  });

  testWidgets('提示层在压栈整页之上仍然可见', (tester) async {
    final toast = ToastCenter();
    addTearDown(toast.dispose);

    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light),
      builder: (context, child) => Stack(
        children: [
          child ?? const SizedBox.shrink(),
          ToastOverlay(toast: toast),
        ],
      ),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const Scaffold(body: Text('详情页')),
                ),
              ),
              child: const Text('打开详情'),
            ),
          ),
        ),
      ),
    ));

    await tester.tap(find.text('打开详情'));
    await tester.pumpAndSettle();
    // 详情页整页盖住了 home。
    expect(find.text('详情页'), findsOneWidget);
    expect(find.text('打开详情'), findsNothing);

    toast.success('已保存');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // 提示仍在详情页之上可见（挂在 Navigator 之外）。
    expect(find.text('已保存'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);

    toast.dismiss();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  });

  testWidgets('点关闭按钮立即关掉气泡', (tester) async {
    final toast = ToastCenter();
    addTearDown(toast.dispose);

    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(Brightness.light),
      builder: (context, child) => Stack(
        children: [
          child ?? const SizedBox.shrink(),
          ToastOverlay(toast: toast),
        ],
      ),
      home: const Scaffold(body: Text('页面')),
    ));

    toast.error('出错了');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('出错了'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(toast.current, isNull);
  });

  testWidgets('任务详情保存成功后弹出「已保存」成功气泡', (tester) async {
    Map<String, dynamic> taskJson({String title = '原标题', int version = 1}) => {
          'id': 't1',
          'projectId': 'p1',
          'parentId': null,
          'title': title,
          'body': '',
          'status': 'not_started',
          'priority': 0,
          'plannedStart': null,
          'plannedEnd': null,
          'completedAt': null,
          'completedDueAt': null,
          'canceledAt': null,
          'estimateMinutes': null,
          'version': version,
          'createdAt': '2026-12-01T00:00:00Z',
          'updatedAt': '2026-12-01T00:00:00Z',
          'overdue': false,
          'labels': <String>[],
          'childCount': 0,
          'doneChildCount': 0,
        };

    final client = MockClient((req) async {
      if (req.method == 'GET' && req.url.path.contains('/tasks/t1')) {
        return http.Response(jsonEncode(taskJson()), 200,
            headers: {'content-type': 'application/json'});
      }
      if (req.method == 'PATCH' && req.url.path.contains('/tasks/t1')) {
        return http.Response(jsonEncode(taskJson(title: '新标题', version: 2)), 200,
            headers: {'content-type': 'application/json'});
      }
      return http.Response('{}', 200, headers: {'content-type': 'application/json'});
    });

    final apiClient = ApiClient(baseUrl: 'http://127.0.0.1:1', client: client);
    apiClient.restoreSession({'cookie.tdc_session': 's', 'csrf': 'c'});
    final state = AppState();
    addTearDown(state.dispose);
    state.debugAttachApi('http://127.0.0.1:1', Api(apiClient));
    final toast = ToastCenter();
    addTearDown(toast.dispose);

    await tester.pumpWidget(MaterialApp(
      home: TaskDetailPage(state: state, toast: toast, taskId: 't1'),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.enterText(find.byType(TextField).first, '新标题');
    await tester.pump();
    await tester.tap(find.widgetWithText(PrimaryButton, '保存'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(toast.current?.tone, ToastTone.success);
    expect(toast.current?.text, '已保存');
    toast.dismiss();
  });
}
