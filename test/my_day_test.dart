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
import 'package:todolistclient/features/myday/my_day_view.dart';

/// 「我的一天」任务行显示「开始」「截止」的回归测试。
///
/// 锁住：
///   1. 今天、逾期、手动加入三个分组里的任务行都摊开「开始」「截止」；
///   2. 没设置的一端显示占位符「-」；
///   3. 已设置的日期按原有口径展示（今天 / 月日，带时刻的带 HH:mm）。
void main() {
  final today = todayIso();

  Map<String, dynamic> taskJson({
    required String id,
    required String title,
    required String status,
    String? startDate,
    String? endDate,
    List<String> sources = const ['scheduled'],
    bool picked = false,
    bool overdue = false,
  }) =>
      {
        'id': id,
        'projectId': 'p1',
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
        'overdue': overdue,
        'labels': <String>[],
        'childCount': 0,
        'doneChildCount': 0,
        'sources': sources,
        'picked': picked,
      };

  http.Response json(Object value, [int status = 200]) => http.Response.bytes(
        utf8.encode(jsonEncode(value)),
        status,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );

  // 今天组：两端都有。
  final scheduledBoth = taskJson(
    id: 't1',
    title: '今天两端都有',
    status: 'in_progress',
    startDate: today,
    endDate: today,
  );
  // 逾期组：只有截止（昨天）。
  final overdueOnlyEnd = taskJson(
    id: 't2',
    title: '逾期只有截止',
    status: 'not_started',
    endDate: addDaysIso(today, -1),
    sources: const ['overdue'],
    overdue: true,
  );
  // 手动加入组：两端都没有。
  final pickedNone = taskJson(
    id: 't3',
    title: '手动加入两端都无',
    status: 'not_started',
    sources: const <String>[],
    picked: true,
  );

  ({AppState state, List<http.Request> log}) attach() {
    final log = <http.Request>[];
    final client = ApiClient(
      baseUrl: 'http://127.0.0.1:8787',
      client: MockClient((req) async {
        log.add(req);
        if (req.method == 'GET' && req.url.path == '/api/v1/my-day') {
          return json({
            'date': today,
            'items': [scheduledBoth, overdueOnlyEnd, pickedNone],
            'scheduledCount': 1,
            'overdueCount': 1,
            'overdueTotal': 1,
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
    return (state: state, log: log);
  }

  Future<void> pumpPage(WidgetTester tester, AppState state) async {
    tester.view.physicalSize = const Size(1000, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MyDayView(state: state, toast: ToastCenter()),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  String planText(String iso) =>
      formatPlan(PlanValue.date(iso, timeZone: 'Asia/Shanghai'), today: today);

  testWidgets('我的一天：每个分组的任务行都显示开始与截止，未设置的用「-」', (tester) async {
    final (:state, :log) = attach();
    addTearDown(state.dispose);
    await pumpPage(tester, state);

    expect(find.text('今天两端都有'), findsOneWidget);
    expect(find.text('逾期只有截止'), findsOneWidget);
    expect(find.text('手动加入两端都无'), findsOneWidget);

    // 两端都有：开始、截止都是今天的日期（只出现一次，同一天不拆开显示）。
    expect(find.text('开始 ${planText(today)}'), findsOneWidget);
    expect(find.text('截止 ${planText(today)}'), findsOneWidget);
    // 「今天」计划范围内，没有时刻，不显示 HH:mm。
    expect(find.textContaining('开始 今天 '), findsNothing);

    // 只有截止：开始显示占位符。
    expect(find.text('开始 -'), findsNWidgets(2));
    expect(
      find.text('截止 ${planText(addDaysIso(today, -1))}'),
      findsOneWidget,
    );
    // 两端都没有：截止也显示占位符。
    expect(find.text('截止 -'), findsOneWidget);
    // 三行任务，每条都有开始/截止两项。
    expect(find.textContaining('开始 '), findsNWidgets(3));
    expect(find.textContaining('截止 '), findsNWidgets(3));
  });
}
