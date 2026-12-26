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
import 'package:todolistclient/features/tasks/markdown_editor.dart';
import 'package:todolistclient/features/tasks/task_detail.dart';
import 'package:wysiwyg_markdown_editor/wysiwyg_markdown_editor.dart';

/// 任务「说明」Markdown 编辑器回归测试。
///
/// 守护三件事：
///   1. 文档就是 Markdown 源码：控制器改字 → `_dirty` 生效、保存按钮亮；
///   2. 工具栏 / 双模式可用（所见即所得、源码 · 预览）；
///   3. 预览里 `attachment://<id>` 走鉴权接口取字节渲染，不把图片塞进正文。
void main() {
  // 1×1 透明 PNG。
  final pngBytes = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Y9Z0ZkAAAAASUVORK5CYII=',
  );

  Map<String, dynamic> taskJson({String body = ''}) => {
        'id': 't1',
        'projectId': 'p1',
        'parentId': null,
        'title': '原标题',
        'body': body,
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

  AppState attach(
    List<http.Request> log,
    http.Response Function(http.Request) respond,
  ) {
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

  testWidgets('任务详情：说明区是 Markdown 编辑器，改正文后保存按钮可用', (tester) async {
    final state = attach(
      [],
      (req) => json(taskJson(body: '**原正文**')),
    );

    await tester.pumpWidget(MaterialApp(
      home: TaskDetailPage(state: state, toast: ToastCenter(), taskId: 't1'),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byType(TaskMarkdownEditor), findsOneWidget);
    final editor = tester.widget<MarkdownEditor>(find.byType(MarkdownEditor));
    expect(editor.mode, MarkdownEditorMode.wysiwyg);

    // 两个模式标签与关键工具按钮都在。
    expect(find.text('所见即所得'), findsOneWidget);
    expect(find.text('源码 / 预览'), findsOneWidget);
    for (final icon in [
      Icons.format_bold,
      Icons.format_italic,
      Icons.format_strikethrough,
      Icons.format_list_bulleted,
      Icons.format_list_numbered,
      Icons.checklist_rounded,
      Icons.format_quote,
      Icons.code_rounded,
      Icons.table_chart_outlined,
      Icons.link_rounded,
      Icons.cloud_upload_outlined,
    ]) {
      expect(find.byIcon(icon), findsOneWidget, reason: '缺少工具栏图标 $icon');
    }

    // 刚载入时保存禁用。
    var save = tester.widget<PrimaryButton>(
      find.widgetWithText(PrimaryButton, '保存'),
    );
    expect(save.enabled, isFalse);

    // 控制器改字（等价于用户在编辑器里输入）后保存可用。
    editor.controller!.text = '**改过的正文**';
    await tester.pump();
    save = tester.widget<PrimaryButton>(
      find.widgetWithText(PrimaryButton, '保存'),
    );
    expect(save.enabled, isTrue, reason: '改正文后保存必须可用');
    expect(find.text('有未保存的修改'), findsOneWidget);
  });

  testWidgets('工具栏加粗：选中文字后包上 ** 标记', (tester) async {
    final state = attach([], (req) => json(taskJson()));
    final controller = MarkdownEditorController(text: 'hello');
    addTearDown(controller.dispose);
    final toast = ToastCenter();
    addTearDown(toast.dispose);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TaskMarkdownEditor(
          state: state,
          toast: toast,
          taskId: 't1',
          controller: controller,
          onChanged: () {},
          onAttachmentUploaded: () {},
        ),
      ),
    ));
    await tester.pump();

    controller.selection = const TextSelection(baseOffset: 0, extentOffset: 5);
    await tester.pump();
    await tester.tap(find.byIcon(Icons.format_bold));
    await tester.pump();
    expect(controller.text, '**hello**');
  });

  testWidgets('切到「源码 / 预览」后出现实时预览，预览里渲染 Markdown 文本', (tester) async {
    final state = attach([], (req) => json(taskJson()));
    final controller = MarkdownEditorController(text: '# 任务标题\n\n正文 **强调**');
    addTearDown(controller.dispose);
    final toast = ToastCenter();
    addTearDown(toast.dispose);
    tester.view.physicalSize = const Size(900, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: TaskMarkdownEditor(
            state: state,
            toast: toast,
            taskId: 't1',
            controller: controller,
            onChanged: () {},
          ),
        ),
      ),
    ));
    await tester.pump();

    await tester.tap(find.text('源码 / 预览'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final editor = tester.widget<MarkdownEditor>(find.byType(MarkdownEditor));
    expect(editor.mode, MarkdownEditorMode.split);
    expect(find.byType(MarkdownPreview), findsOneWidget);
    // 预览渲染出标题文本（RichText 里没有 `#` 标记本身作为正文）。
    expect(find.textContaining('任务标题', findRichText: true), findsWidgets);
  });

  testWidgets('预览里的 attachment:// 图片走鉴权接口取字节渲染', (tester) async {
    final reqs = <http.Request>[];
    final state = attach(reqs, (req) {
      if (req.method == 'GET' && req.url.path == '/api/v1/attachments/a1') {
        return http.Response.bytes(pngBytes, 200,
            headers: {'content-type': 'image/png'});
      }
      return json(taskJson());
    });
    final controller = MarkdownEditorController(
      text: '看图：\n\n![截图](attachment://a1)\n',
    );
    addTearDown(controller.dispose);
    final toast = ToastCenter();
    addTearDown(toast.dispose);
    tester.view.physicalSize = const Size(900, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: TaskMarkdownEditor(
            state: state,
            toast: toast,
            taskId: 't1',
            controller: controller,
          ),
        ),
      ),
    ));
    await tester.pump();

    await tester.tap(find.text('源码 / 预览'));
    await tester.pump();
    // 等预览内的 FutureBuilder 取回字节。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(
      reqs.any((r) => r.url.path == '/api/v1/attachments/a1'),
      isTrue,
      reason: 'attachment:// 应解析为鉴权下载接口',
    );
    expect(find.byType(Image), findsWidgets);
  });

  test('attachmentRef 与 Web 的引用写法一致', () {
    expect(attachmentRef('abc_123-XYZ'), 'attachment://abc_123-XYZ');
  });
}
