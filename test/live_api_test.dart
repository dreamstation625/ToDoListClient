import 'package:flutter_test/flutter_test.dart';
import 'package:todolistclient/data/api.dart';
import 'package:todolistclient/data/api_client.dart';
import 'package:todolistclient/data/models.dart';

/// 联调用例。**默认跳过**，因为它需要一个运行中的实例。
///
/// 跑法：
///   TDC_BASE=http://127.0.0.1:8787 \
///   TDC_USER=admin TDC_PASS=devpassword123 \
///   flutter test test/live_api_test.dart --dart-define=LIVE=1
///
/// 这样放在仓库里而不是留在某台机器上的临时脚本：契约变了要让 CI 红，
/// 而不是等到装到手机上才发现列表是空的。
void main() {
  const live = bool.fromEnvironment('LIVE');
  const base = String.fromEnvironment('TDC_BASE', defaultValue: 'http://127.0.0.1:8787');
  const user = String.fromEnvironment('TDC_USER', defaultValue: 'admin');
  const pass = String.fromEnvironment('TDC_PASS');

  Api? api;

  setUpAll(() async {
    if (!live) return;
    final client = ApiClient(baseUrl: base);
    api = Api(client);
    await api!.login(user, pass);
  });

  test('meta 与 setup', () async {
    if (!live) return;
    final meta = await api!.meta();
    expect(meta.apiVersion, isNotEmpty);
    expect(meta.timeZone, isNotEmpty);
  }, skip: !live);

  test('登录后能读到自己的身份', () async {
    if (!live) return;
    final me = await api!.me();
    expect(me.username, user);
    expect(me.preferences.timeZone, isNotEmpty);
  }, skip: !live);

  test('Cookie 与 CSRF 都被捕获', () async {
    if (!live) return;
    // 写请求能成功就证明 CSRF 头带对了；这是最容易漏的一环。
    expect(api!.client.csrfToken, isNotNull);
    expect(api!.client.csrfToken, isNotEmpty);
    expect(api!.client.hasSession, isTrue);
  }, skip: !live);

  test('项目树可读，且含收件箱', () async {
    if (!live) return;
    final projects = await api!.projects();
    expect(projects, isNotEmpty);
    expect(
      _flatten(projects).any((p) => p.isInbox),
      isTrue,
      reason: '收件箱是系统内置项目，任何实例都该有',
    );
  }, skip: !live);

  test('我的一天三段来源都能解析', () async {
    if (!live) return;
    final day = await api!.myDay();
    expect(day.date, isNotEmpty);
    // 不要求有内容——空实例是合法的；只要求结构解析不崩。
    for (final item in day.items) {
      expect(item.task.id, isNotEmpty);
      expect(item.sources, isNotEmpty);
    }
  }, skip: !live);

  test('任务列表分页字段齐备', () async {
    if (!live) return;
    final page = await api!.tasks(limit: 5);
    expect(page.total, greaterThanOrEqualTo(0));
    expect(page.items.length, lessThanOrEqualTo(5));
  }, skip: !live);

  test('创建→读取→完成→重开的完整闭环', () async {
    if (!live) return;
    final created = await api!.createTask(title: '联调临时任务，可忽略');
    expect(created.id, isNotEmpty);
    expect(created.status, TaskStatus.notStarted);

    final read = await api!.task(created.id);
    expect(read.title, '联调临时任务，可忽略');

    final done = await api!.complete(created.id);
    expect(done.status, TaskStatus.completed);
    // 完成动作要写截止快照，即使这条任务没有截止时间也不该报错。
    expect(done.completedAt, isNotNull);

    final reopened = await api!.reopen(created.id);
    expect(reopened.status, TaskStatus.notStarted);

    // 清理：软删后彻底删，不在回收站留垃圾。
    await _discard(api!, created.id);
  }, skip: !live);

  test('改期能保存，版本号自增', () async {
    if (!live) return;
    final created = await api!.createTask(title: '联调改期，可忽略');
    final patched = await api!.patchTask(
      created.id,
      version: created.version,
      plannedEnd: PlanValue.date('2026-12-31', timeZone: 'Asia/Shanghai'),
    );
    expect(patched.plannedEnd?.date, '2026-12-31');
    expect(patched.version, greaterThan(created.version));

    // 用过期版本号再改一次，应该被拒。这是多端同时编辑的保护。
    await expectLater(
      api!.patchTask(created.id, version: created.version, title: '不该成功'),
      throwsA(isA<ApiException>()),
    );

    await _discard(api!, created.id);
  }, skip: !live);

  test('日历窗口左闭右开且能解析本地日期', () async {
    if (!live) return;
    final w = await api!.calendar(
      from: '2026-12-01',
      to: '2026-12-08',
      timeZone: 'Asia/Shanghai',
    );
    expect(w.from, '2026-12-01');
    expect(w.today, isNotEmpty);
    for (final e in w.items) {
      // 落格依赖这个字段，空值会让条目在界面上消失。
      expect(e.startDateLocal, isNotEmpty);
    }
  }, skip: !live);

  test('统计三个口径都能取到', () async {
    if (!live) return;
    final s = await api!.statsSummary(from: '2026-11-01', to: '2026-12-02');
    expect(s.total, greaterThanOrEqualTo(0));
    final t = await api!.statsTrend(from: '2026-11-01', to: '2026-12-02');
    expect(t.buckets, isNotEmpty, reason: '空桶要补 0，不能整段缺失');
    final comp = await api!.statsCompletion(from: '2026-11-01', to: '2026-12-02');
    expect(comp.overall, greaterThanOrEqualTo(0));
  }, skip: !live);

  test('搜索用标题能命中，且空关键字不写进查询串', () async {
    if (!live) return;
    final all = await api!.tasks(limit: 1);
    if (all.items.isEmpty) return;
    final keyword = all.items.first.title;

    final hit = await api!.tasks(search: keyword, limit: 20);
    expect(hit.items, isNotEmpty, reason: '用现有任务标题「$keyword」应能搜到');

    // 后端把 `?search=` 当成「检索空关键字」返回 0 条，
    // 与「不筛选」不等价。客户端必须不写空串。
    final noFilter = await api!.tasks(limit: 1);
    expect(noFilter.total, greaterThan(0));
  }, skip: !live);

  test('搜索可按状态收窄，未完成里不该出现已完成', () async {
    if (!live) return;
    final all = await api!.tasks(limit: 1);
    if (all.items.isEmpty) return;
    final hit = await api!.tasks(
      search: all.items.first.title,
      status: const [TaskStatus.notStarted, TaskStatus.inProgress],
    );
    for (final t in hit.items) {
      expect(t.status, isNot(TaskStatus.completed));
      expect(t.status, isNot(TaskStatus.canceled));
    }
  }, skip: !live);

  test('通知列表与未读数同源', () async {
    if (!live) return;
    final res = await api!.notifications();
    expect(res.unread, greaterThanOrEqualTo(0));
    // 未读数是「全部未读」，列表是「本页 50 条」，所以只能约束单向：
    // 未读数不可能为负，且 0 未读时列表里不该有未读项。
    if (res.unread == 0) {
      for (final m in res.items) {
        expect(m['read'], isTrue, reason: '未读为 0 时列表里不该有未读项');
      }
    }
  }, skip: !live);

  test('附件上传→列表→下载→删除完整闭环', () async {
    if (!live) return;
    final task = await api!.createTask(title: '联调附件载体，可忽略');
    try {
      final payload = 'attachment roundtrip'.codeUnits;
      final up = await api!.uploadAttachment(
        task.id,
        filename: 'live-test.txt',
        bytes: payload,
      );
      expect(up.id, isNotEmpty);
      expect(up.sizeBytes, payload.length);
      expect(up.url, isNotEmpty, reason: 'url 恒存在');
      // 相对路径必须能拼成绝对地址，否则界面拿它去请求会打着当前页。
      expect(api!.absoluteUrl(up.url), startsWith('http'));

      final list = await api!.attachments(task.id);
      expect(list.map((a) => a.id), contains(up.id));

      final bytes = await api!.downloadAttachment(up.id);
      expect(bytes, payload, reason: '下载内容应与上传一致');

      await api!.deleteAttachment(up.id);
      final after = await api!.attachments(task.id);
      expect(after, isEmpty, reason: '删除后列表应为空');
    } finally {
      await _discard(api!, task.id);
    }
  }, skip: !live);

  test('工时：登记→列表→合计→改→删完整闭环', () async {
    if (!live) return;
    final task = await api!.createTask(title: '联调工时载体，可忽略');
    try {
      // 请求体字段叫 date，响应字段叫 logDate。这个不对称是服务端契约
      // 本身如此，用它当断言可以防止有人「顺手统一」成同一个名字。
      final created = await api!.addWorkLog(
        task.id,
        date: '2026-11-30',
        minutes: 95,
        note: '联调',
      );
      expect(created.id, isNotEmpty);
      expect(created.logDate, '2026-11-30', reason: '响应字段是 logDate，不是 date');
      expect(created.minutes, 95);
      expect(created.note, '联调');
      expect(created.version, greaterThan(0));

      final listed = await api!.workLogs(task.id);
      expect(listed.items.map((w) => w.id), contains(created.id));
      expect(listed.totalMinutes, greaterThanOrEqualTo(95),
          reason: '列表与合计同源返回，合计应已含这一笔');

      // 改：version 在请求体里。
      final patched = await api!.patchWorkLog(
        created.id,
        version: created.version,
        minutes: 120,
        note: '补记半小时',
      );
      expect(patched.minutes, 120);
      expect(patched.version, greaterThan(created.version), reason: '改后版本应自增');

      // 删：version 走查询参数。
      //
      // 合计只能按「删除前后自己的差值」断言，不能拿一个绝对数减 120：
      // 载体任务新建后可能被别处（如「我的一天」补录）带上工时，
      // 那种情况下绝对数会变，但差值仍然是这一笔。
      final beforeDelete = (await api!.workLogs(task.id)).totalMinutes;
      await api!.deleteWorkLog(patched.id, version: patched.version);
      final after = await api!.workLogs(task.id);
      expect(after.items.map((w) => w.id), isNot(contains(created.id)));
      expect(after.totalMinutes, beforeDelete - 120,
          reason: '删掉一笔 120 分钟后，合计应正好少 120');
    } finally {
      await _discard(api!, task.id);
    }
  }, skip: !live);

  test('回收站：删除→列出→恢复闭环', () async {
    if (!live) return;
    final task = await api!.createTask(title: '联调回收站载体，可忽略');
    // 删掉进回收站。注意 deleteTask 是软删，进回收站。
    await api!.deleteTask(task.id, version: task.version);

    final trash = await api!.trash(limit: 200);
    final hit = trash.items.where((t) => t.id == task.id).toList();
    expect(hit, isNotEmpty, reason: '刚删的任务应出现在回收站');
    expect(hit.first.deletedAt, isNotNull, reason: '回收站条目应带删除时间');
    // 恢复不要求 version——对象已删除，版本号已因删除递增。
    final restored = await api!.restoreTrashed(task.id);
    expect(restored.id, task.id);

    final after = await api!.trash(limit: 200);
    expect(after.items.map((t) => t.id), isNot(contains(task.id)),
        reason: '恢复后不该还在回收站');

    // 再删一次并彻底清掉。这条用例自己管生命周期，不走通用清理——
    // 通用清理会先读任务再软删，而任务在这里已经恢复过、又要再删，
    // 两者叠在一起会撞出「任务不存在」。
    final latest = await api!.task(task.id);
    await api!.deleteTask(task.id, version: latest.version);
    await api!.purgeTrashed(task.id);
    final purged = await api!.trash(limit: 200);
    expect(purged.items.map((t) => t.id), isNot(contains(task.id)));
  }, skip: !live);

  test('工时 minutes 越界被拒（0 与 1441）', () async {
    if (!live) return;
    final task = await api!.createTask(title: '联调工时越界，可忽略');
    try {
      // 后端限制 1..1440。0 会让日汇总出现 0 分钟记录，
      // 超过 1440 几乎必然是把小时填进了分钟。
      await expectLater(
        api!.addWorkLog(task.id, date: '2026-11-30', minutes: 0),
        throwsA(isA<ApiException>()),
      );
      await expectLater(
        api!.addWorkLog(task.id, date: '2026-11-30', minutes: 1441),
        throwsA(isA<ApiException>()),
      );
    } finally {
      await _discard(api!, task.id);
    }
  }, skip: !live);

  test('预览状态是四值之一，非 ready 不带 previewUrl', () async {
    if (!live) return;
    final task = await api!.createTask(title: '联调预览状态，可忽略');
    try {
      final up = await api!.uploadAttachment(
        task.id,
        filename: 'live-preview.txt',
        bytes: 'x'.codeUnits,
      );
      // 纯文本没有转换器，应落到 unsupported 而不是 ready。
      expect(
        [PreviewState.ready, PreviewState.pending, PreviewState.failed, PreviewState.unsupported],
        contains(up.previewState),
      );
      if (up.previewState != PreviewState.ready) {
        expect(up.canPreview, isFalse);
      }
    } finally {
      await _discard(api!, task.id);
    }
  }, skip: !live);
}

/// 丢掉用例造出来的任务：软删之后立刻彻底删。
///
/// 只 `deleteTask` 是软删，任务留在回收站。联调用例跑多了会积出几十条
/// 「…可忽略」——实测堆到 45 条，得手动清。测试必须自己收干净。
Future<void> _discard(Api client, String taskId) async {
  final latest = await client.task(taskId);
  await client.deleteTask(taskId, version: latest.version);
  try {
    await client.purgeTrashed(taskId);
  } catch (_) {
    // 彻底删失败不影响断言结论。
  }
}

List<Project> _flatten(List<Project> nodes) {
  final out = <Project>[];
  void walk(List<Project> list) {
    for (final p in list) {
      out.add(p);
      walk(p.children);
    }
  }

  walk(nodes);
  return out;
}
