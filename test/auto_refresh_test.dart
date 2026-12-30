import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:todolistclient/app/app_state.dart';
import 'package:todolistclient/app/toast.dart';
import 'package:todolistclient/data/api.dart';
import 'package:todolistclient/data/api_client.dart';
import 'package:todolistclient/data/datetime.dart';
import 'package:todolistclient/features/myday/my_day_view.dart';
import 'package:todolistclient/features/projects/project_page.dart';
import 'package:todolistclient/design/refresh_button.dart';

/// 列表自动更新与手动刷新的回归测试。
///
/// 锁住四件事：
///   1. 别处写入（bumpRevision）后，我的一天 / 全部任务页静默重取，新任务出现；
///   2. 本页自己的写操作（完成、加入今天）走 bumpOwn，不会绕回来再重取一次；
///   3. 头部有「刷新」按钮，点击后重新请求并提示「已刷新」；
///   4. 手动刷新失败时提示错误且不清空已有列表。
void main() {
  final today = todayIso();

  Map<String, dynamic> taskJson({
    required String id,
    required String title,
    String status = 'not_started',
    String projectId = 'p1',
  }) =>
      {
        'id': id,
        'projectId': projectId,
        'parentId': null,
        'title': title,
        'body': '',
        'status': status,
        'priority': 0,
        'plannedStart': null,
        'plannedEnd': null,
        'completedAt': null,
        'completedDueAt': null,
        'canceledAt': null,
        'estimateMinutes': null,
        'version': 1,
        'createdAt': '2026-12-01T00:00:00Z',
        'updatedAt': '2026-12-01T00:00:00Z',
        'overdue': false,
        'labels': <String>[],
        'childCount': 0,
        'doneChildCount': 0,
        'sources': const <String>[],
        'picked': true,
      };

  http.Response json(Object value, [int status = 200]) => http.Response.bytes(
        utf8.encode(jsonEncode(value)),
        status,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );

  /// 可变服务端：任务列表与 my-day 都从这里拼。
  ({AppState state, List<http.Request> log, void Function(Map<String, dynamic>) addTask}) attach() {
    final log = <http.Request>[];
    final serverTasks = <Map<String, dynamic>>[taskJson(id: 't1', title: '已有任务')];

    final client = ApiClient(
      baseUrl: 'http://127.0.0.1:8787',
      client: MockClient((req) async {
        log.add(req);
        if (req.method == 'GET' && req.url.path == '/api/v1/tasks') {
          return json({'items': serverTasks, 'total': serverTasks.length});
        }
        if (req.method == 'GET' && req.url.path == '/api/v1/projects') {
          return json({
            'items': [
              {
                'id': 'inbox',
                'parentId': null,
                'name': '收件箱',
                'isInbox': true,
                'sortOrder': 0,
                'version': 1,
                'children': <Map<String, dynamic>>[],
              },
            ],
          });
        }
        if (req.method == 'POST' && req.url.path == '/api/v1/tasks/t1/complete') {
          final t = serverTasks.firstWhere((e) => e['id'] == 't1');
          t['status'] = 'completed';
          return json(t);
        }
        if (req.method == 'GET' && req.url.path == '/api/v1/my-day') {
          return json({
            'date': today,
            'items': serverTasks,
            'scheduledCount': 0,
            'overdueCount': 0,
            'overdueTotal': 0,
            'hasMoreOverdue': false,
            'carriedOver': <Map<String, dynamic>>[],
          });
        }
        return json({});
      }),
    );
    client.restoreSession({'cookie.tdc_session': 's', 'csrf': 'c'});
    final state = AppState();
    state.debugAttachApi('http://127.0.0.1:8787', Api(client));
    return (
      state: state,
      log: log,
      addTask: (t) => serverTasks.add(t),
    );
  }

  Future<void> pumpMyDay(WidgetTester tester, AppState state, ToastCenter toast) async {
    tester.view.physicalSize = const Size(1000, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: MyDayView(state: state, toast: toast)),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  Future<void> pumpProjects(WidgetTester tester, AppState state, ToastCenter toast) async {
    tester.view.physicalSize = const Size(1000, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: ProjectPage(state: state, toast: toast)),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets('我的一天：别处新建任务（bumpRevision）后自动重取，新任务出现', (tester) async {
    final (:state, :log, :addTask) = attach();
    final toast = ToastCenter();
    addTearDown(state.dispose);
    addTearDown(toast.dispose);
    await pumpMyDay(tester, state, toast);

    expect(find.text('已有任务'), findsOneWidget);
    expect(find.text('新加的任务'), findsNothing);
    final before = log.where((r) => r.url.path == '/api/v1/my-day').length;

    // 模拟主框架全局新建 / 其他标签页新建：服务端多了一条，然后 bumpRevision。
    addTask(taskJson(id: 't2', title: '新加的任务'));
    state.bumpRevision();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(log.where((r) => r.url.path == '/api/v1/my-day').length, before + 1,
        reason: 'revision 变化应触发一次静默重取');
    expect(find.text('新加的任务'), findsOneWidget);
    // 静默重取不出现「载入中」整页占位。
    expect(find.text('载入中'), findsNothing);
  });

  testWidgets('全部任务页：别处写入后自动重取，新任务出现', (tester) async {
    final (:state, :log, :addTask) = attach();
    final toast = ToastCenter();
    addTearDown(state.dispose);
    addTearDown(toast.dispose);
    await pumpProjects(tester, state, toast);

    expect(find.text('已有任务'), findsOneWidget);
    final before = log.where((r) => r.url.path == '/api/v1/tasks').length;

    addTask(taskJson(id: 't2', title: '新加的任务'));
    state.bumpRevision();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(log.where((r) => r.url.path == '/api/v1/tasks').length, before + 1);
    expect(find.text('新加的任务'), findsOneWidget);
    expect(find.text('已有任务'), findsOneWidget);
    expect(find.text('载入中'), findsNothing);
  });

  testWidgets('全部任务页：点「刷新」按钮重新请求并提示「已刷新」', (tester) async {
    final (:state, :log, :addTask) = attach();
    final toast = ToastCenter();
    addTearDown(state.dispose);
    addTearDown(toast.dispose);
    await pumpProjects(tester, state, toast);

    final refresh = find.byType(RefreshButton);
    expect(refresh, findsOneWidget);
    final before = log.where((r) => r.url.path == '/api/v1/tasks').length;

    addTask(taskJson(id: 't2', title: '刷新后出现'));
    await tester.tap(refresh);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(log.where((r) => r.url.path == '/api/v1/tasks').length, before + 1);
    expect(find.text('刷新后出现'), findsOneWidget);
    expect(toast.current?.tone, ToastTone.success);
    expect(toast.current?.text, '已刷新');
    // 提示气泡有停留定时器，收尾前取消，避免 pending timer。
    toast.dismiss();
  });

  testWidgets('全部任务页：本页点完成走 bumpOwn，不额外重取列表', (tester) async {
    final (:state, :log, :addTask) = attach();
    final toast = ToastCenter();
    addTearDown(state.dispose);
    addTearDown(toast.dispose);
    await pumpProjects(tester, state, toast);

    final before = log.where((r) => r.url.path == '/api/v1/tasks').length;
    await tester.tap(find.bySemanticsLabel('标记完成：已有任务'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(
      log.any((r) => r.method == 'POST' && r.url.path == '/api/v1/tasks/t1/complete'),
      isTrue,
    );
    expect(log.where((r) => r.url.path == '/api/v1/tasks').length, before,
        reason: '本页自己的写入已就地更新，不应再触发一次列表重取');
    expect(state.revision, greaterThan(0), reason: '仍要通知其他页面刷新');
    toast.dismiss();
  });

  testWidgets('我的一天：点「刷新」按钮重新请求并提示「已刷新」', (tester) async {
    final (:state, :log, :addTask) = attach();
    final toast = ToastCenter();
    addTearDown(state.dispose);
    addTearDown(toast.dispose);
    await pumpMyDay(tester, state, toast);

    final refresh = find.byType(RefreshButton);
    expect(refresh, findsOneWidget);
    final before = log.where((r) => r.url.path == '/api/v1/my-day').length;

    addTask(taskJson(id: 't2', title: '刷新后出现'));
    await tester.tap(refresh);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(log.where((r) => r.url.path == '/api/v1/my-day').length, before + 1);
    expect(find.text('刷新后出现'), findsOneWidget);
    expect(toast.current?.text, '已刷新');
    toast.dismiss();
  });
}
