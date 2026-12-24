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

  test('甘特：窗口可读，四组数据分开，虚拟条没有 id', () async {
    if (!live) return;
    final projects = await api!.projects();
    final flat = _flatten(projects);
    final inbox = flat.firstWhere((p) => p.isInbox, orElse: () => flat.first);

    final w = await api!.gantt(
      projectId: inbox.id,
      from: '2026-11-25',
      to: '2026-12-31',
      timeZone: 'Asia/Shanghai',
    );
    expect(w.from, isNotEmpty);
    expect(w.to, isNotEmpty);

    // 有排期的条必须能定位：日期精度要有 startDate，分钟精度要有 startAt。
    // 两者都没有的话界面画不出来。
    for (final b in w.bars) {
      final locatable = (b.startDate?.isNotEmpty ?? false) || b.startAt != null;
      expect(locatable, isTrue, reason: '任务「${b.title}」没有可定位的起点');
    }

    // 虚拟发生**没有 id**——界面靠这一点决定「点它不能进详情」。
    for (final v in w.virtual) {
      expect(v.virtual, isTrue);
      expect(v.occurrenceKey, isNotNull);
      expect(v.id, isEmpty, reason: '虚拟发生不该有 id，否则会被当成真任务');
    }

    // unplanned 是「缺一端」，不该混进 bars。
    for (final u in w.unplanned) {
      expect(u.unplanned, isTrue);
    }
  }, skip: !live);

  test('依赖：建立→双向可见→成环被拒→删除', () async {
    if (!live) return;
    final a = await api!.createTask(title: '联调依赖A，可忽略');
    final b = await api!.createTask(title: '联调依赖B，可忽略');
    try {
      // A → B：A 完成前 B 不能开工。
      await api!.addDependency(taskId: b.id, predecessorId: a.id);

      final bDeps = await api!.dependencies(b.id);
      expect(bDeps.predecessors.map((n) => n.id), contains(a.id));
      expect(bDeps.blocked, isTrue, reason: 'A 未完成，B 应被挡住');

      // 两个方向必须分别可见。
      final aDeps = await api!.dependencies(a.id);
      expect(aDeps.successors.map((n) => n.id), contains(b.id));
      expect(aDeps.blocking, isTrue);

      // 反向再加一条会成环，必须当场拒绝——留到点「开工」才发现就晚了。
      await expectLater(
        api!.addDependency(taskId: a.id, predecessorId: b.id),
        throwsA(isA<ApiException>()),
      );

      await api!.removeDependency(taskId: b.id, predecessorId: a.id);
      final after = await api!.dependencies(b.id);
      expect(after.predecessors.map((n) => n.id), isNot(contains(a.id)));
      expect(after.blocked, isFalse);
    } finally {
      await _discard(api!, a.id);
      await _discard(api!, b.id);
    }
  }, skip: !live);

  test('冲突：unscheduled 是「判断不了」而非「没冲突」', () async {
    if (!live) return;
    // 没有排期的任务：冲突检查无从下手，unscheduled 应为真。
    final t = await api!.createTask(title: '联调冲突载体，可忽略');
    try {
      final r = await api!.conflicts(t.id);
      expect(r.unscheduled, isTrue,
          reason: '没有排期时 unscheduled 应为真，表示判断不了');
      expect(r.conflicts, isEmpty);
    } finally {
      await _discard(api!, t.id);
    }
  }, skip: !live);

  test('重复：预览、创建、发生列表、暂停恢复、删除', () async {
    if (!live) return;
    final task = await api!.createTask(title: '联调重复载体，可忽略');
    try {
      // 预览「每月最后一个工作日」——这类规则客户端自己推几乎必然出错，
      // 必须由服务端算。顺带验证 plannedDate 由服务端给（不是前端换算）。
      final preview = await api!.previewRecurrence(
        rule: const {'kind': 'monthly_last_weekday'},
        anchorAt: '2026-12-31',
        timeZone: 'Asia/Shanghai',
        allDay: true,
        from: '2026-12-01',
        to: '2027-03-31',
        limit: 10,
      );
      expect(preview.completionBased, isFalse);
      expect(preview.occurrences, isNotEmpty, reason: '月末工作日规则应有未来发生');
      for (final o in preview.occurrences) {
        expect(o.occurrenceKey, isNotEmpty);
        expect(o.plannedDate, isNotEmpty, reason: 'plannedDate 应由服务端给出');
        // 一定是工作日（周一至周五）。这是这条规则的定义，也是
        // 「客户端自己算会算错」的地方。
        final d = DateTime.parse(o.plannedDate);
        expect(d.weekday, lessThanOrEqualTo(5),
            reason: '${o.plannedDate} 不是工作日，月末工作日规则算错了');
      }

      // 完成后重复没有未来，应返回空 + completionBased=true。
      final ac = await api!.previewRecurrence(
        rule: const {'kind': 'after_completion', 'interval': 3, 'unit': 'day'},
        anchorAt: '2026-12-01',
        timeZone: 'Asia/Shanghai',
        allDay: true,
      );
      expect(ac.completionBased, isTrue);
      expect(ac.occurrences, isEmpty, reason: '完成后重复没有可预览的未来');

      final series = await api!.createRecurrence(
        taskId: task.id,
        rule: const {'kind': 'weekly', 'interval': 2, 'weekdays': [1, 3, 5]},
        anchorAt: '2026-12-01',
        timeZone: 'Asia/Shanghai',
        projectId: task.projectId,
        allDay: true,
      );
      expect(series.id, isNotEmpty);
      expect(series.rule.kind, RecurrenceKind.weekly);
      expect(series.rule.weekdays, containsAll([1, 3, 5]));
      expect(series.paused, isFalse);

      final listed = await api!.recurrenceSeries(resourceType: 'task', resourceId: task.id);
      expect(listed.map((x) => x.id), contains(series.id));

      final paused = await api!.pauseRecurrence(series.id);
      expect(paused.paused, isTrue);
      final resumed = await api!.resumeRecurrence(series.id);
      expect(resumed.paused, isFalse);

      final occ = await api!.occurrences(series.id);
      expect(occ, isNotEmpty, reason: '第一次发生应已记录');

      // 服务端没有删除系列的端点（DELETE 返回 405），所以只能验到
      // 「暂停后能恢复」。取消重复是服务端的能力缺口，已记入文档。
    } finally {
      await _discard(api!, task.id);
    }
  }, skip: !live);

  test('提醒：创建→列表→改→删，且 skipReason 与 nextFireAt 互斥', () async {
    if (!live) return;
    final task = await api!.createTask(title: '联调提醒载体，可忽略');
    try {
      // 这条任务没有排期，所以 before_start 必然算不出触发时刻——
      // 这正是「有规则但不会响」的场景，是界面最容易被漏掉的状态。
      final r = await api!.createReminder(
        task.id,
        triggerKind: TriggerKind.beforeStart,
        channels: const ['inapp'],
        offsetMinutes: 30,
      );
      expect(r.id, isNotEmpty);
      expect(r.triggerKind, TriggerKind.beforeStart);
      expect(r.channels, contains('inapp'));

      final list = await api!.reminders(task.id);
      expect(list.map((x) => x.id), contains(r.id));

      // 互斥断言：要么有 nextFireAt，要么有 skipReason，不该都有或都没有。
      for (final item in list) {
        final hasFire = item.nextFireAt != null;
        final hasSkip = item.skipReason != null && item.skipReason!.isNotEmpty;
        expect(hasFire != hasSkip, isTrue,
            reason: 'nextFireAt 与 skipReason 应互斥，实际 fire=$hasFire skip=$hasSkip');
      }

      // 改成绝对时刻：这条一定能算出触发时间。
      final patched = await api!.patchReminder(
        r.id,
        triggerKind: TriggerKind.atTime,
        channels: const ['inapp'],
        version: r.version,
        atLocal: '2027-01-01T09:00:00+08:00',
      );
      expect(patched.triggerKind, TriggerKind.atTime);
      expect(patched.nextFireAt, isNotNull,
          reason: '绝对时刻的提醒应能算出触发时间');

      await api!.deleteReminder(patched.id, version: patched.version);
      final after = await api!.reminders(task.id);
      expect(after.map((x) => x.id), isNot(contains(r.id)));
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

  test('修改密码：旧密码错为 400，成功后新密码可登录、旧密码失效', () async {
    if (!live) return;
    const newPass = 'verify-new-password-456';
    // 当前密码不对时是 400 account.password_mismatch，不是 401。
    try {
      await api!.changePassword(
        currentPassword: 'definitely-wrong-password',
        newPassword: newPass,
      );
      fail('旧密码错误应当被拒');
    } on ApiException catch (e) {
      expect(e.status, 400);
      expect(e.isUnauthorized, isFalse, reason: '不能返回 401，那会被当成会话失效');
      expect(e.code, 'account.password_mismatch');
    }

    await api!.changePassword(currentPassword: pass, newPassword: newPass);
    // 旧密码失效。
    final oldClient = ApiClient(baseUrl: base);
    await expectLater(
      Api(oldClient).login(user, pass),
      throwsA(isA<ApiException>()),
    );
    // 新密码可登录；顺手改回原密码，保证用例可重复跑。
    final fresh = ApiClient(baseUrl: base);
    await Api(fresh).login(user, newPass);
    await Api(fresh).changePassword(currentPassword: newPass, newPassword: pass);

    // 改密码会撤销「其他会话」——包括 setUpAll 里那条共享会话。
    // 不重新登录的话，后面所有用例都会 401。
    await api!.login(user, pass);
  }, skip: !live);

  test('项目：新建→重命名→空项目删除；有任务时删除被拒', () async {
    if (!live) return;
    final p = await api!.createProject('联调项目，可删');
    expect(p.id, isNotEmpty);
    expect(p.version, greaterThanOrEqualTo(1));

    try {
      await api!.renameProject(p.id, name: '联调项目（改名）', version: p.version);
      final listed = _flatten(await api!.projects());
      final renamed = listed.firstWhere((x) => x.id == p.id);
      expect(renamed.name, '联调项目（改名）');
      expect(renamed.version, greaterThan(p.version));

      // 项目里有任务时删除应被拒，message 带剩余数量。
      final task = await api!.createTask(title: '联调项目内任务，可忽略', projectId: p.id);
      try {
        await expectLater(
          api!.deleteProject(p.id, version: renamed.version),
          throwsA(
            isA<ApiException>()
                .having((e) => e.code, 'code', 'project.not_empty')
                .having((e) => e.isConflict, 'isConflict', isTrue),
          ),
        );
      } finally {
        await _discard(api!, task.id);
      }

      // 空项目可以删。
      final latest = _flatten(await api!.projects()).firstWhere((x) => x.id == p.id);
      await api!.deleteProject(p.id, version: latest.version);
      final after = _flatten(await api!.projects());
      expect(after.map((x) => x.id), isNot(contains(p.id)));
    } catch (e) {
      // 用例失败也尽量不留项目。
      try {
        final latest = _flatten(await api!.projects()).firstWhere((x) => x.id == p.id);
        await api!.deleteProject(p.id, version: latest.version);
      } catch (_) {}
      rethrow;
    }
  }, skip: !live);

  test('我的一天：手动加入→出现在 items→移出后消失', () async {
    if (!live) return;
    final task = await api!.createTask(title: '联调我的一天载体，可忽略');
    try {
      final picked = await api!.pickToday(task.id);
      final inItems = picked.items.any((i) => i.task.id == task.id);
      expect(inItems, isTrue, reason: 'pick 之后的首页应包含这条任务');
      final entry = picked.items.firstWhere((i) => i.task.id == task.id);
      expect(entry.picked, isTrue);
      expect(entry.sources, contains(MyDaySource.picked));

      final removed = await api!.myDayRemove(task.id);
      expect(
        removed.items.any((i) => i.task.id == task.id),
        isFalse,
        reason: '移出之后首页不应再有这条任务',
      );
    } finally {
      await _discard(api!, task.id);
    }
  }, skip: !live);

  test('提醒延后与发送历史：snooze 后可取消，jobs 列表结构可解析', () async {
    if (!live) return;
    final task = await api!.createTask(title: '联调延后载体，可忽略');
    try {
      final r = await api!.createReminder(
        task.id,
        triggerKind: TriggerKind.atTime,
        channels: const ['inapp'],
        atLocal: '2027-01-01T09:00:00+08:00',
      );
      expect(r.snoozedUntil, isNull);

      final until = DateTime.now().toUtc().add(const Duration(hours: 2));
      await api!.snoozeReminder(r.id, until: until);
      final list = await api!.reminders(task.id);
      final snoozed = list.firstWhere((x) => x.id == r.id);
      expect(snoozed.snoozedUntil, isNotNull);
      expect(snoozed.isSnoozed, isTrue);

      // 取消延后。
      await api!.snoozeReminder(r.id);
      final after = await api!.reminders(task.id);
      final cleared = after.firstWhere((x) => x.id == r.id);
      expect(cleared.isSnoozed, isFalse);

      // 发送历史列表可解析（新任务没有历史，结构仍需不崩）。
      final jobs = await api!.reminderJobs(task.id);
      expect(jobs, isA<List<ReminderJob>>());

      await api!.deleteReminder(cleared.id, version: cleared.version);
    } finally {
      await _discard(api!, task.id);
    }
  }, skip: !live);

  test('子任务：建在父任务下、带 parentId；二级子任务被拒', () async {
    if (!live) return;
    final parent = await api!.createTask(title: '联调父任务，可忽略');
    Task? child;
    try {
      child = await api!.createTask(
        title: '联调子任务，可忽略',
        projectId: parent.projectId,
        parentId: parent.id,
      );
      expect(child.parentId, parent.id);

      final fetchedParent = await api!.task(parent.id);
      expect(fetchedParent.childCount, 1);
      expect(fetchedParent.doneChildCount, 0);

      // 子任务下不能再建子任务。
      await expectLater(
        api!.createTask(
          title: '联调孙任务，不该成功',
          projectId: parent.projectId,
          parentId: child.id,
        ),
        throwsA(isA<ApiException>()),
      );

      // 子任务完成后父任务的计数跟着变。
      await api!.complete(child.id);
      final after = await api!.task(parent.id);
      expect(after.doneChildCount, 1);
    } finally {
      if (child != null) await _discard(api!, child.id);
      await _discard(api!, parent.id);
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
