import 'package:flutter_test/flutter_test.dart';
import 'package:todolistclient/data/models.dart';
import 'package:todolistclient/platform/calendar_sync.dart';
import 'package:todolistclient/platform/device_calendar.dart';

/// 系统日历同步的回归。
///
/// 测的是 [CalendarSync] 的选条与差异计算——这部分全是纯逻辑，
/// 也恰恰是最容易错的地方（全天事件的左闭右开、缺一端的排期、
/// 窗口边界）。平台写入用 [_FakeCalendar] 替身，不碰真机。
void main() {
  const tz = 'Asia/Shanghai';

  /// 固定时钟。
  ///
  /// 同步窗口是「从今天起 30 天」，而下面的样本都围绕 2026-12-04 写死。
  /// 不注入时钟就会随真实日期漂移：过了 2026-12-04，这些样本全部落到窗口外，
  /// 同步什么都不建，断言 `created == 1` 变成 `0` 而失败。
  ///
  /// 这组测试在 2026-12-05 就真的这么挂了——前一天还是全绿。
  /// CalendarSync 本来就接受 `now` 注入，只是测试没用，这里补上。
  final fixedNow = DateTime(2026, 12, 4, 9);
  DateTime clock() => fixedNow;

  Task task({
    required String id,
    required String title,
    PlanValue? start,
    PlanValue? end,
    TaskStatus status = TaskStatus.notStarted,
    String body = '',
  }) =>
      Task(
        id: id,
        projectId: 'p1',
        parentId: null,
        title: title,
        body: body,
        status: status,
        priority: 0,
        plannedStart: start,
        plannedEnd: end,
        completedAt: null,
        completedDueAt: null,
        canceledAt: null,
        estimateMinutes: null,
        version: 1,
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
        overdue: false,
        labels: const [],
        childCount: 0,
        doneChildCount: 0,
      );

  group('挑选与时间换算', () {
    test('两端都是仅日期时生成全天事件，结束为次日零点（左闭右开）', () {
      final plans = CalendarSync.plan(
        [
          task(
            id: 't1',
            title: '写周报',
            start: const PlanValue.date('2026-12-04', timeZone: tz),
            end: const PlanValue.date('2026-12-06', timeZone: tz),
          ),
        ],
        timeZone: tz,
        now: DateTime(2026, 12, 4, 9),
      );

      expect(plans, hasLength(1));
      final draft = plans.single.draft;
      expect(draft.allDay, isTrue);
      // 全天事件的时区必须是 UTC，交给系统按设备时区展示。
      expect(draft.timeZone, 'UTC');
      expect(DateTime.fromMillisecondsSinceEpoch(draft.startMs).day, 4);
      // DTEND 落在 7 号零点：4、5、6 三天，不多不少。
      expect(DateTime.fromMillisecondsSinceEpoch(draft.endMs).day, 7);
      expect(
        draft.endMs - draft.startMs,
        const Duration(days: 3).inMilliseconds,
      );
    });

    test('带时刻的排期按绝对时刻落，且不为零长度', () {
      final plans = CalendarSync.plan(
        [
          task(
            id: 't2',
            title: '评审',
            start: const PlanValue.instant('2026-12-04T02:00:00Z', timeZone: tz),
            end: const PlanValue.instant('2026-12-04T03:00:00Z', timeZone: tz),
          ),
        ],
        timeZone: tz,
        now: DateTime(2026, 12, 4, 9),
      );

      final draft = plans.single.draft;
      expect(draft.allDay, isFalse);
      expect(draft.timeZone, tz);
      expect(draft.startMs, DateTime.utc(2026, 12, 4, 2).millisecondsSinceEpoch);
      expect(draft.endMs, DateTime.utc(2026, 12, 4, 3).millisecondsSinceEpoch);
    });

    test('只有截止时间的任务也给出一条可读的事件，而不是 0 长度', () {
      final plans = CalendarSync.plan(
        [
          task(
            id: 't3',
            title: '交材料',
            end: const PlanValue.instant('2026-12-04T10:00:00Z', timeZone: tz),
          ),
        ],
        timeZone: tz,
        now: DateTime(2026, 12, 4, 9),
      );

      final draft = plans.single.draft;
      expect(draft.endMs, greaterThan(draft.startMs));
      expect(
        draft.endMs - draft.startMs,
        greaterThanOrEqualTo(const Duration(minutes: 30).inMilliseconds),
      );
    });

    test('没有排期的任务不进日历', () {
      final plans = CalendarSync.plan(
        [task(id: 't4', title: '随手记')],
        timeZone: tz,
        now: DateTime(2026, 12, 4, 9),
      );
      expect(plans, isEmpty);
    });

    test('已完成与已取消的任务不进日历', () {
      final plans = CalendarSync.plan(
        [
          task(
            id: 'done',
            title: '已完成',
            start: const PlanValue.instant('2026-12-04T02:00:00Z', timeZone: tz),
            end: const PlanValue.instant('2026-12-04T03:00:00Z', timeZone: tz),
            status: TaskStatus.completed,
          ),
          task(
            id: 'canceled',
            title: '已取消',
            start: const PlanValue.instant('2026-12-04T02:00:00Z', timeZone: tz),
            end: const PlanValue.instant('2026-12-04T03:00:00Z', timeZone: tz),
            status: TaskStatus.canceled,
          ),
        ],
        timeZone: tz,
        now: DateTime(2026, 12, 4, 9),
      );
      expect(plans, isEmpty);
    });

    test('窗口按相交判断：跨窗口的长任务保留，30 天外的去掉', () {
      final plans = CalendarSync.plan(
        [
          task(
            id: 'spanning',
            title: '跨周任务',
            start: const PlanValue.date('2026-12-01', timeZone: tz),
            end: const PlanValue.date('2026-12-10', timeZone: tz),
          ),
          task(
            id: 'far',
            title: '很久以后',
            start: const PlanValue.date('2027-03-01', timeZone: tz),
            end: const PlanValue.date('2027-03-02', timeZone: tz),
          ),
          task(
            id: 'past',
            title: '早就结束',
            start: const PlanValue.date('2026-11-01', timeZone: tz),
            end: const PlanValue.date('2026-11-02', timeZone: tz),
          ),
        ],
        timeZone: tz,
        now: DateTime(2026, 12, 4, 9),
      );

      final ids = plans.map((p) => p.taskId).toList();
      expect(ids, contains('spanning'));
      expect(ids, isNot(contains('far')));
      expect(ids, isNot(contains('past')));
    });

    test('起始晚于结束的脏数据被纠正成合法区间，不抛异常', () {
      final plans = CalendarSync.plan(
        [
          task(
            id: 'reversed',
            title: '顺序反了',
            start: const PlanValue.date('2026-12-08', timeZone: tz),
            end: const PlanValue.date('2026-12-04', timeZone: tz),
          ),
        ],
        timeZone: tz,
        now: DateTime(2026, 12, 4, 9),
      );
      final draft = plans.single.draft;
      expect(draft.endMs, greaterThan(draft.startMs));
    });

    test('日历事件不挂提醒：提醒统一走本机通知，避免同一时刻弹两次', () {
      final plans = CalendarSync.plan(
        [
          task(
            id: 't5',
            title: '开会',
            start: const PlanValue.instant('2026-12-04T02:00:00Z', timeZone: tz),
            end: const PlanValue.instant('2026-12-04T03:00:00Z', timeZone: tz),
          ),
        ],
        timeZone: tz,
        now: DateTime(2026, 12, 4, 9),
      );
      expect(plans.single.draft.reminderMinutes, isNull);
    });
  });

  group('同步执行', () {
    test('首次同步建事件，重复同步更新而不重复建', () async {
      final calendar = _FakeCalendar();
      final sync = CalendarSync(
        calendar: calendar,
        calendarName: '待办 · test',
        timeZone: tz,
        now: clock,
      );
      final tasks = [
        task(
          id: 't1',
          title: '写周报',
          start: const PlanValue.date('2026-12-04', timeZone: tz),
          end: const PlanValue.date('2026-12-04', timeZone: tz),
        ),
      ];

      final first = await sync.run(tasks);
      expect(first.created, 1);
      expect(calendar.events, hasLength(1));

      // 同一份任务再同步一次：必须走更新，事件总数不变。
      // 这里把上一轮的映射传回去——映射就是「哪些事件是我建的」的唯一依据。
      final second = await sync.run(tasks, existing: first.links);
      expect(second.created, 0);
      expect(second.updated, 1);
      expect(calendar.events, hasLength(1));
    });

    test('不传映射时旧事件被当成陌生事件重建：清理兜住了重复，但白改了一次', () async {
      final calendar = _FakeCalendar();
      final sync = CalendarSync(
        calendar: calendar,
        calendarName: '待办 · test',
        timeZone: tz,
        now: clock,
      );
      final tasks = [
        task(
          id: 't1',
          title: '写周报',
          start: const PlanValue.date('2026-12-04', timeZone: tz),
          end: const PlanValue.date('2026-12-04', timeZone: tz),
        ),
      ];
      final first = await sync.run(tasks);
      final second = await sync.run(tasks);

      // 第二轮没有映射，只能新建；末段清理随即把上一轮那条删掉。
      // 结果是「数量没膨胀，但事件被重建过」——事件 id 变了，
      // 用户在系统日历里对该事件的任何调整都白做。这正是映射要落库的
      // 理由：不是防重复，是防无谓重建。
      expect(second.created, 1);
      expect(second.updated, 0);
      expect(second.removed, 1);
      expect(calendar.events.keys.single, isNot(first.links['t1']));
    });

    test('事件被用户在日历侧删掉后，下一轮重新建出来', () async {
      final calendar = _FakeCalendar();
      final sync = CalendarSync(
        calendar: calendar,
        calendarName: '待办 · test',
        timeZone: tz,
        now: clock,
      );
      final tasks = [
        task(
          id: 't1',
          title: '写周报',
          start: const PlanValue.date('2026-12-04', timeZone: tz),
          end: const PlanValue.date('2026-12-04', timeZone: tz),
        ),
      ];
      await sync.run(tasks);
      // 模拟用户在系统日历里手动删除。
      calendar.events.clear();

      final again = await sync.run(tasks, existing: const {'t1': 100});
      // 映射里那个 id 已经不在日历里了，必须新建而不是拿失效 id 去 update。
      expect(again.created, 1);
      expect(calendar.events, hasLength(1));
    });

    test('任务完成或离开窗口后，对应事件被清理', () async {
      final calendar = _FakeCalendar();
      final sync = CalendarSync(
        calendar: calendar,
        calendarName: '待办 · test',
        timeZone: tz,
        now: clock,
      );
      await sync.run([
        task(
          id: 't1',
          title: '写周报',
          start: const PlanValue.date('2026-12-04', timeZone: tz),
          end: const PlanValue.date('2026-12-04', timeZone: tz),
        ),
      ]);
      expect(calendar.events, hasLength(1));

      // 任务已完成，不再进同步集合。
      final report = await sync.run(const []);
      expect(report.removed, 1);
      expect(calendar.events, isEmpty);
    });

    test('没有权限时不写入任何事件，并如实报告', () async {
      final calendar = _FakeCalendar(granted: false);
      final sync = CalendarSync(
        calendar: calendar,
        calendarName: '待办 · test',
        timeZone: tz,
        now: clock,
      );
      final report = await sync.run([
        task(
          id: 't1',
          title: '写周报',
          start: const PlanValue.date('2026-12-04', timeZone: tz),
          end: const PlanValue.date('2026-12-04', timeZone: tz),
        ),
      ]);
      expect(report.noPermission, isTrue);
      expect(calendar.events, isEmpty);
    });

    test('单条写入失败不中断其余任务，失败项进报告', () async {
      final calendar = _FakeCalendar(failFor: {'会失败'});
      final sync = CalendarSync(
        calendar: calendar,
        calendarName: '待办 · test',
        timeZone: tz,
        now: clock,
      );
      final report = await sync.run([
        task(
          id: 'bad',
          title: '会失败',
          start: const PlanValue.date('2026-12-04', timeZone: tz),
          end: const PlanValue.date('2026-12-04', timeZone: tz),
        ),
        task(
          id: 'good',
          title: '会成功',
          start: const PlanValue.date('2026-12-04', timeZone: tz),
          end: const PlanValue.date('2026-12-04', timeZone: tz),
        ),
      ]);

      expect(report.failures, hasLength(1));
      // 失败项不占 created：坏的那条没建成，只有好的一条算新建。
      expect(report.created, 1);
      expect(calendar.events.values.single.title, '会成功');
    });
  });
}

/// 假的日历实现。记录写入内容，其余行为按接口语义模拟。
class _FakeCalendar implements DeviceCalendar {
  _FakeCalendar({this.granted = true, this.failFor = const {}});

  final bool granted;

  /// 任务标题里出现这些子串时模拟写入失败。
  final Set<String> failFor;

  final events = <int, CalendarEventDraft>{};
  int _nextId = 100;

  @override
  bool get supported => true;

  @override
  Future<bool> hasAccess() async => granted;

  @override
  Future<bool> requestAccess() async => granted;

  @override
  Future<int> ensureCalendar(String name) async => 1;

  @override
  Future<void> deleteCalendar(int calendarId) async => events.clear();

  @override
  Future<int> upsertEvent(int calendarId, CalendarEventDraft draft) async {
    if (failFor.any(draft.title.contains)) {
      throw StateError('模拟写入失败');
    }
    final id = draft.eventId ?? _nextId++;
    events[id] = draft;
    return id;
  }

  @override
  Future<void> deleteEvent(int eventId) async => events.remove(eventId);

  @override
  Future<Set<int>> listEventIds() async => events.keys.toSet();
}
