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

    // 清理：软删除，进回收站。
    await api!.deleteTask(created.id, version: reopened.version);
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

    await api!.deleteTask(created.id, version: patched.version);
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
