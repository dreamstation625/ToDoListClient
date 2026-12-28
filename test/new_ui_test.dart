import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:todolistclient/app/app_state.dart';
import 'package:todolistclient/app/toast.dart';
import 'package:todolistclient/data/api.dart';
import 'package:todolistclient/data/api_client.dart';
import 'package:todolistclient/features/projects/project_detail_page.dart';
import 'package:todolistclient/features/tasks/subtask_section.dart';
import 'package:todolistclient/data/models.dart';

/// 2026-12-23 新增界面的回归测试。
///
/// 这里驱动真实组件 + MockClient，只 mock 网络边界；断言的是
/// 「用户点了按钮之后，请求发出去没有、界面状态变没变」。
void main() {
  Map<String, dynamic> taskJson({
    String id = 't1',
    String? parentId,
    String title = '原任务',
    int version = 1,
  }) =>
      {
        'id': id,
        'projectId': 'p1',
        'parentId': parentId,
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

  AppState attach(List<http.Request> log, http.Response Function(http.Request) respond) {
    final client = ApiClient(
      baseUrl: 'http://127.0.0.1:8787',
      client: MockClient((req) async {
        log.add(req);
        return respond(req);
      }),
    );
    client.restoreSession({'cookie.tdc_session': 's', 'csrf': 'c'});
    final state = AppState();
    state.debugAttachApi('http://127.0.0.1:8787', Api(client));
    return state;
  }

  http.Response json(Object value, [int status = 200]) => http.Response.bytes(
        utf8.encode(jsonEncode(value)),
        status,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );

  testWidgets('子任务区：空态 → 输入并回车 → 发 POST /tasks 带 parentId', (tester) async {
    final log = <http.Request>[];
    final state = attach(log, (req) {
      if (req.method == 'GET' && req.url.path == '/api/v1/tasks') {
        // 第一轮空列表；创建之后返回一条子任务。
        final created = log.any((r) => r.method == 'POST' && r.url.path == '/api/v1/tasks');
        return json({
          'items': created
              ? [taskJson(id: 'c1', parentId: 't1', title: '子任务 A')]
              : <Map<String, dynamic>>[],
          'total': created ? 1 : 0,
        });
      }
      if (req.method == 'POST' && req.url.path == '/api/v1/tasks') {
        return json(taskJson(id: 'c1', parentId: 't1', title: '子任务 A'), 201);
      }
      return json({});
    });

    final toast = ToastCenter();
    addTearDown(toast.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SubtaskSection(
          state: state,
          toast: toast,
          taskId: 't1',
          projectId: 'p1',
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('还没有子任务。'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '子任务 A');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final post = log.firstWhere((r) => r.method == 'POST' && r.url.path == '/api/v1/tasks');
    final body = jsonDecode(post.body) as Map<String, dynamic>;
    expect(body['title'], '子任务 A');
    expect(body['parentId'], 't1');
    expect(body['projectId'], 'p1');

    // 重新加载后能看到新建的子任务。
    expect(find.text('子任务 A'), findsOneWidget);
    expect(find.text('还没有子任务。'), findsNothing);
    // 成功提示的定时器在收尾前取消，否则测试结束会报 pending timer。
    expect(toast.current?.text, '已添加子任务');
    toast.dismiss();
  });

  testWidgets('子任务区：勾选完成发 /tasks/{id}/complete', (tester) async {
    final log = <http.Request>[];
    final state = attach(log, (req) {
      if (req.method == 'GET' && req.url.path == '/api/v1/tasks') {
        return json({
          'items': [taskJson(id: 'c1', parentId: 't1', title: '子任务 A')],
          'total': 1,
        });
      }
      if (req.method == 'POST' && req.url.path == '/api/v1/tasks/c1/complete') {
        return json({...taskJson(id: 'c1', parentId: 't1', title: '子任务 A'), 'status': 'completed'});
      }
      return json({});
    });

    final toast = ToastCenter();
    addTearDown(toast.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SubtaskSection(
          state: state,
          toast: toast,
          taskId: 't1',
          projectId: 'p1',
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.bySemanticsLabel('标记完成：子任务 A'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(
      log.any((r) => r.method == 'POST' && r.url.path == '/api/v1/tasks/c1/complete'),
      isTrue,
    );
    expect(toast.current?.text, '已完成');
    toast.dismiss();
  });

  testWidgets('项目详情：非收件箱显示重命名/删除，收件箱不显示', (tester) async {
    final log = <http.Request>[];
    final state = attach(log, (req) {
      if (req.method == 'GET' && req.url.path == '/api/v1/tasks') {
        return json({'items': <Map<String, dynamic>>[], 'total': 0});
      }
      return json({});
    });

    Project project({required bool inbox}) => Project(
          id: inbox ? 'inbox' : 'p1',
          parentId: null,
          name: inbox ? '收件箱' : '工作',
          isInbox: inbox,
          sortOrder: 0,
          version: 3,
          children: const [],
        );

    await tester.pumpWidget(MaterialApp(
      home: ProjectDetailPage(
        state: state,
        toast: ToastCenter(),
        project: project(inbox: false),
      ),
    ));
    await tester.pump();
    expect(find.text('重命名'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);

    await tester.pumpWidget(MaterialApp(
      home: ProjectDetailPage(
        state: state,
        toast: ToastCenter(),
        project: project(inbox: true),
      ),
    ));
    await tester.pump();
    expect(find.text('重命名'), findsNothing);
    expect(find.text('删除'), findsNothing);
  });

  testWidgets('项目详情：重命名对话框提交 PATCH /projects/{id} 带 version', (tester) async {
    final log = <http.Request>[];
    final toast = ToastCenter();
    final state = attach(log, (req) {
      if (req.method == 'GET' && req.url.path == '/api/v1/tasks') {
        return json({'items': <Map<String, dynamic>>[], 'total': 0});
      }
      if (req.method == 'PATCH' && req.url.path == '/api/v1/projects/p1') {
        return json({'id': 'p1', 'name': '新名字', 'version': 4, 'children': []});
      }
      return json({});
    });

    await tester.pumpWidget(MaterialApp(
      home: ProjectDetailPage(
        state: state,
        toast: toast,
        project: const Project(
          id: 'p1',
          parentId: null,
          name: '工作',
          isInbox: false,
          sortOrder: 0,
          version: 3,
          children: [],
        ),
      ),
    ));
    await tester.pump();
    await tester.tap(find.text('重命名'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), '新名字');
    await tester.tap(find.text('保存'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final patch = log.firstWhere((r) => r.method == 'PATCH');
    final body = jsonDecode(patch.body) as Map<String, dynamic>;
    expect(body['name'], '新名字');
    expect(body['version'], 3);
    // 重命名成功会弹 toast；取消定时器，避免测试结束还有 pending timer。
    toast.dismiss();
    toast.dispose();
  });

  testWidgets('项目详情：删除空项目发 DELETE ?version，有任务时提示不退出', (tester) async {
    final log = <http.Request>[];
    final toast = ToastCenter();
    var deleteStatus = 204;
    final state = attach(log, (req) {
      if (req.method == 'GET' && req.url.path == '/api/v1/tasks') {
        return json({'items': <Map<String, dynamic>>[], 'total': 0});
      }
      if (req.method == 'DELETE' && req.url.path == '/api/v1/projects/p1') {
        if (deleteStatus == 204) return http.Response('', 204);
        return json({'code': 'project.not_empty', 'message': '项目下还有 2 个任务'}, 409);
      }
      return json({});
    });

    await tester.pumpWidget(MaterialApp(
      home: ProjectDetailPage(
        state: state,
        toast: toast,
        project: const Project(
          id: 'p1',
          parentId: null,
          name: '工作',
          isInbox: false,
          sortOrder: 0,
          version: 3,
          children: [],
        ),
      ),
    ));
    await tester.pump();

    // 有任务时服务端拒绝：留在页面，不 pop。
    deleteStatus = 409;
    await tester.tap(find.text('删除'));
    await tester.pump();
    await tester.tap(find.text('删除').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(log.any((r) => r.method == 'DELETE' && r.url.queryParameters['version'] == '3'), isTrue);
    // 仍停留在项目详情：「重命名」按钮还在。
    expect(find.text('重命名'), findsOneWidget);
    toast.dismiss();
    toast.dispose();
  });
}
