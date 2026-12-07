import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:todolistclient/app/app_state.dart';
import 'package:todolistclient/app/toast.dart';
import 'package:todolistclient/data/api.dart';
import 'package:todolistclient/data/api_client.dart';
import 'package:todolistclient/features/connect/connect_page.dart';
import 'package:todolistclient/features/tasks/attachment_preview.dart';
import 'package:todolistclient/features/tasks/task_detail.dart';

/// 任务详情页的「改动检测」回归测试。
///
/// 为什么值得单测：`_dirty` 是把 controller 的文本与 `_server` 比对算出来的，
/// 而 TextField 的文本不经过 build。**少了 onChanged 就不会重建，
/// `_dirty` 恒为 false，保存按钮一直是灰的**——表现是「编辑了却存不了」。
/// 这个 bug 真实存在过，且极难从代码里看出来：controller 有文本、界面显示
/// 也正常，只有按钮不亮。
///
/// 这里驱动真实组件（MockClient 喂一条任务），断言：
///   1. 刚加载完，保存按钮禁用（没改动）；
///   2. 改标题后，保存按钮变为可用。
void main() {
  /// 一条最小的任务 JSON，字段按 Task.fromJson 的读取方式给全。
  Map<String, dynamic> taskJson({String title = '原标题'}) => {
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
        'version': 1,
        'createdAt': '2026-12-01T00:00:00Z',
        'updatedAt': '2026-12-01T00:00:00Z',
        'overdue': false,
        'labels': <String>[],
        'childCount': 0,
        'doneChildCount': 0,
      };

  testWidgets('改标题后保存按钮从禁用变为可用', (tester) async {
    final client = MockClient((req) async {
      // 详情页只会在加载时请求这一条任务；其余请求给空对象即可。
      if (req.method == 'GET' && req.url.path.contains('/tasks/t1')) {
        return http.Response(
          jsonEncode(taskJson()),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('{}', 200, headers: {'content-type': 'application/json'});
    });

    final state = AppState();
    // 不用 state.connect：它会去读安全存储恢复会话，测试环境里会卡住。
    // 直接挂一个用 MockClient 的 Api，跳过登录与实例探测。
    state.debugAttachApi(
      'http://127.0.0.1:1',
      Api(ApiClient(baseUrl: 'http://127.0.0.1:1', client: client)),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: TaskDetailPage(state: state, toast: ToastCenter(), taskId: 't1'),
      ),
    );

    // 等 _load() 的异步请求完成。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final titleField = find.byType(TextField).first;
    expect(titleField, findsOneWidget);

    // 刚加载完不该有改动。
    var save = tester.widget<PrimaryButton>(
      find.widgetWithText(PrimaryButton, '保存'),
    );
    expect(save.enabled, isFalse, reason: '未改动时保存应禁用');

    // 改标题——这一步就是 bug 的触发点。
    await tester.enterText(titleField, '改过的标题');
    await tester.pump();

    save = tester.widget<PrimaryButton>(
      find.widgetWithText(PrimaryButton, '保存'),
    );
    expect(save.enabled, isTrue, reason: '改标题后保存必须可用');

    // 「有未保存的修改」提示也该出现。
    expect(find.text('有未保存的修改'), findsOneWidget);
  });

  test('previewKindOf 按扩展名分流（Office 走 PDF）', () {
    // Office 预览返回的其实是 PDF，但文件名还是 .docx——照 mediaType
    // 判断会把 PDF 当图片渲染。这条规则容易被后人「顺手优化」掉。
    expect(previewKindOf('a.docx'), PreviewKind.pdf);
    expect(previewKindOf('a.xlsx'), PreviewKind.pdf);
    expect(previewKindOf('a.pptx'), PreviewKind.pdf);
    expect(previewKindOf('a.pdf'), PreviewKind.pdf);
    expect(previewKindOf('a.PNG'), PreviewKind.image);
    expect(previewKindOf('a.zip'), PreviewKind.unsupported);
  });
}
