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
import 'package:todolistclient/data/models.dart';
import 'package:todolistclient/features/projects/project_list_page.dart';
import 'package:todolistclient/features/projects/project_page.dart';

/// 「项目」标签页默认「全部任务」视图的回归测试。
///
/// 守护的契约：
///   1. 默认不带 `projectId` / `status` 请求，跨项目、全状态任务都显示；
///   2. 未完成与已完成/已取消分组展示，行上有项目名；
///   3. 「全部」胶囊显式选中；点状态胶囊按状态筛选，点「全部」恢复；
///   4. `nextCursor` 支持「加载更多」把剩余任务取全；
///   5. 「项目」按钮仍能进入项目树（新建项目、逐项目入口保留）；
///   6. 每行显示「开始」「截止」两个计划时间，没设置的一端显示占位符「-」。
void main() {
  final today = todayIso();
  final start1 = addDaysIso(today, 3);
  final end1 = addDaysIso(today, 5);
  final end2 = addDaysIso(today, 1);
  final start4 = addDaysIso(today, 4);

  Map<String, dynamic> taskJson({
    required String id,
    required String projectId,
    required String title,
    required String status,
    String? startDate,
    String? endDate,
  }) =>
      {
        'id': id,
        'projectId': projectId,
        'parentId': null,
        'title': title,
        'body': '',
        'status': status,
        'priority': 0,
        'plannedStart': startDate == null
            ? null
            : {
                'kind': 'date',
                'date': startDate,
                'timeZone': 'Asia/Shanghai',
              },
        'plannedEnd': endDate == null
            ? null
            : {
                'kind': 'date',
                'date': endDate,
                'timeZone': 'Asia/Shanghai',
              },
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
      };

  http.Response json(Object value, [int status = 200]) => http.Response.bytes(
        utf8.encode(jsonEncode(value)),
        status,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );

  final all = [
    // 两端都设置。
    taskJson(
      id: 't1',
      projectId: 'p1',
      title: '未完成任务',
      status: 'not_started',
      startDate: start1,
      endDate: end1,
    ),
    // 只有截止。
    taskJson(
      id: 't2',
      projectId: 'p1',
      title: '已完成任务',
      status: 'completed',
      endDate: end2,
    ),
    // 两端都没有：两个字段都显示占位符。
    taskJson(id: 't3', projectId: 'p2', title: '已取消任务', status: 'canceled'),
  ];
  final page2 = [
    // 只有开始。
    taskJson(
      id: 't4',
      projectId: 'p2',
      title: '第二页任务',
      status: 'in_progress',
      startDate: start4,
    ),
  ];

  ({AppState state, List<http.Request> log}) attach() {
    final log = <http.Request>[];
    final client = ApiClient(
      baseUrl: 'http://127.0.0.1:8787',
      client: MockClient((req) async {
        log.add(req);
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
              {
                'id': 'p1',
                'parentId': null,
                'name': '工作',
                'isInbox': false,
                'sortOrder': 1,
                'version': 1,
                'children': <Map<String, dynamic>>[],
              },
              {
                'id': 'p2',
                'parentId': null,
                'name': '生活',
                'isInbox': false,
                'sortOrder': 2,
                'version': 1,
                'children': <Map<String, dynamic>>[],
              },
            ],
          });
        }
        if (req.method == 'GET' && req.url.path == '/api/v1/tasks') {
          final cursor = req.url.queryParameters['cursor'];
          if (cursor == 'cur2') {
            return json({'items': page2, 'total': 4});
          }
          final status = req.url.queryParameters['status'];
          if (status == null || status.isEmpty) {
            return json({'items': all, 'total': 4, 'nextCursor': 'cur2'});
          }
          final wanted = status.split(',');
          final filtered =
              all.where((t) => wanted.contains(t['status'])).toList();
          return json({'items': filtered, 'total': filtered.length});
        }
        return json({});
      }),
    );
    client.restoreSession({'cookie.tdc_session': 's', 'csrf': 'c'});
    final state = AppState();
    state.debugAttachApi('http://127.0.0.1:8787', Api(client));
    return (state: state, log: log);
  }

  Future<void> pumpPage(WidgetTester tester, AppState state) async {
    tester.view.physicalSize = const Size(1000, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ProjectPage(state: state, toast: ToastCenter()),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets('默认显示全部任务：不带 projectId/status，含已完成与已取消并分组', (tester) async {
    final (:state, :log) = attach();
    addTearDown(state.dispose);
    await pumpPage(tester, state);

    expect(find.text('全部任务'), findsOneWidget);
    expect(find.text('项目'), findsOneWidget);
    expect(find.text('+ 新建'), findsOneWidget);

    final first = log.firstWhere((r) => r.url.path == '/api/v1/tasks');
    expect(first.url.queryParameters.containsKey('projectId'), isFalse,
        reason: '全部任务视图不按项目过滤');
    expect(first.url.queryParameters.containsKey('status'), isFalse,
        reason: '默认不带状态筛选，显示全部状态');
    expect(first.url.queryParameters['limit'], '100');

    expect(find.text('未完成任务'), findsOneWidget);
    expect(find.text('已完成任务'), findsOneWidget);
    expect(find.text('已取消任务'), findsOneWidget);
    expect(find.text('未完成 · 1'), findsOneWidget);
    expect(find.text('已完成与已取消 · 2'), findsOneWidget);
    // 每行带所属项目名（两个任务在「工作」，一个在「生活」）。
    expect(find.text('工作'), findsNWidgets(2));
    expect(find.text('生活'), findsOneWidget);
    expect(find.text('共 4 条'), findsOneWidget);
    // 「全部」胶囊处于选中态。
    expect(find.text('全部'), findsOneWidget);
  });

  testWidgets('加载更多：带 cursor 追加下一页并更新分组计数', (tester) async {
    final (:state, :log) = attach();
    addTearDown(state.dispose);
    await pumpPage(tester, state);

    final loadMore = find.text('加载更多');
    expect(loadMore, findsOneWidget);
    await tester.tap(loadMore);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final cursorReq = log.where(
      (r) => r.url.path == '/api/v1/tasks' && r.url.queryParameters['cursor'] != null,
    );
    expect(cursorReq, isNotEmpty);
    expect(cursorReq.last.url.queryParameters['cursor'], 'cur2');

    expect(find.text('第二页任务'), findsOneWidget);
    expect(find.text('未完成 · 2'), findsOneWidget);
    expect(find.text('加载更多'), findsNothing);
  });

  testWidgets('状态胶囊筛选后请求带 status，点「全部」恢复不带 status', (tester) async {
    final (:state, :log) = attach();
    addTearDown(state.dispose);
    await pumpPage(tester, state);

    await tester.tap(find.text('已完成'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final filtered = log.where(
      (r) => r.url.path == '/api/v1/tasks' && r.url.queryParameters['status'] != null,
    );
    expect(filtered, isNotEmpty);
    expect(filtered.last.url.queryParameters['status'], 'completed');
    expect(find.text('已完成任务'), findsOneWidget);
    expect(find.text('未完成任务'), findsNothing);
    expect(find.text('已取消任务'), findsNothing);
    expect(find.text('筛出 1 条'), findsOneWidget);

    await tester.tap(find.text('全部'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final last = log.lastWhere((r) => r.url.path == '/api/v1/tasks');
    expect(last.url.queryParameters.containsKey('status'), isFalse);
    expect(find.text('未完成任务'), findsOneWidget);
    expect(find.text('已完成任务'), findsOneWidget);
    expect(find.text('已取消任务'), findsOneWidget);
  });

  testWidgets('任务行显示开始与截止，没设置的一端用占位符「-」', (tester) async {
    final (:state, :log) = attach();
    addTearDown(state.dispose);
    await pumpPage(tester, state);
    await tester.tap(find.text('加载更多'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // 两端都设置：各自显示日期。
    expect(find.text('开始 ${formatPlan(PlanValue.date(start1, timeZone: 'Asia/Shanghai'), today: today)}'),
        findsOneWidget);
    expect(find.text('截止 ${formatPlan(PlanValue.date(end1, timeZone: 'Asia/Shanghai'), today: today)}'),
        findsOneWidget);
    // 只有截止：开始显示占位符。
    expect(find.text('开始 -'), findsNWidgets(2));
    expect(find.text('截止 ${formatPlan(PlanValue.date(end2, timeZone: 'Asia/Shanghai'), today: today)}'),
        findsOneWidget);
    // 两端都没设置：两个字段都显示占位符。
    expect(find.text('截止 -'), findsNWidgets(2));
    // 只有开始：开始显示日期，截止显示占位符（第二页那条）。
    expect(find.text('开始 ${formatPlan(PlanValue.date(start4, timeZone: 'Asia/Shanghai'), today: today)}'),
        findsOneWidget);
    // 共 4 条任务，每条都有一组开始/截止。
    expect(find.textContaining('开始 '), findsNWidgets(4));
    expect(find.textContaining('截止 '), findsNWidgets(4));
  });

  testWidgets('头部「项目」入口进入项目树（保留新建项目与逐项目入口）', (tester) async {
    final (:state, :log) = attach();
    addTearDown(state.dispose);
    await pumpPage(tester, state);

    await tester.tap(find.text('项目'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final list = find.byType(ProjectListPage);
    expect(list, findsOneWidget);
    Finder inList(String text) =>
        find.descendant(of: list, matching: find.text(text));
    expect(inList('新建项目'), findsOneWidget);
    expect(inList('收件箱'), findsOneWidget);
    expect(inList('工作'), findsOneWidget);
    expect(inList('生活'), findsOneWidget);

    // 返回箭头回到全部任务。
    await tester.tap(find.descendant(
      of: list,
      matching: find.byIcon(Icons.chevron_left_rounded),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('全部任务'), findsOneWidget);
  });
}
