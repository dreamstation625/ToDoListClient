import 'package:flutter/foundation.dart';

import '../data/models.dart';
import 'device_calendar.dart';

/// 一条任务在系统日历里应该长成什么样。
@immutable
class CalendarPlan {
  const CalendarPlan({
    required this.taskId,
    required this.draft,
    required this.key,
  });

  final String taskId;
  final CalendarEventDraft draft;

  /// 用于判断「这条任务的内容变没变」的指纹。变了才写，避免每轮同步
  /// 都去改一次日历——系统日历里的修改时间会被用户看到。
  final String key;
}

/// 映射表：任务 id → 事件 id。
///
/// 只存这一层，不存标题或时间：那些是事件的属性，服务端是权威，
/// 存两份迟早不一致。
typedef CalendarLinks = Map<String, int>;

/// 把任务翻译成日历事件，并算出与现有映射的差异。
///
/// 这里全部是纯函数：不碰网络、不碰平台通道。日历同步最容易出错的地方
/// 恰恰是「哪些该建、哪些该改、哪些该删」，把这部分从 IO 里剥出来
/// 才能在没有真机的情况下验证。
class CalendarSync {
  CalendarSync({
    required this.calendar,
    required this.calendarName,
    required this.timeZone,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final DeviceCalendar calendar;
  final String calendarName;
  final String timeZone;
  final DateTime Function() _now;

  /// 同步窗口：从今天起的 30 天。与文档第 7.2 节的默认值一致。
  static const window = Duration(days: 30);

  /// 挑选要同步的任务。
  ///
  /// 只同步「有排期且未完成」的：已完成的留在日历里没有意义，
  /// 而没有排期的任务连起止都没有，画不成一条事件。
  static List<CalendarPlan> plan(
    Iterable<Task> tasks, {
    required String timeZone,
    required DateTime now,
    Duration horizon = window,
  }) {
    final today = DateTime(now.year, now.month, now.day);
    final limit = today.add(horizon);
    final plans = <CalendarPlan>[];

    for (final task in tasks) {
      if (task.status != TaskStatus.notStarted &&
          task.status != TaskStatus.inProgress) {
        continue;
      }

      // 有开始用开始，没有就用截止。两者都没有 → 画不出事件。
      final start = task.plannedStart ?? task.plannedEnd;
      final end = task.plannedEnd ?? task.plannedStart;
      if (start == null || end == null) continue;

      final slot = _slotOf(start, end, timeZone);
      if (slot == null) continue;

      // 窗口裁剪按「事件与窗口是否相交」判断，而不是只看开始时间：
      // 一条从上周跨到下周的任务，今天仍然该出现在日历里。
      if (slot.endMs <= today.millisecondsSinceEpoch) continue;
      if (slot.startMs >= limit.millisecondsSinceEpoch) continue;

      final draft = CalendarEventDraft(
        title: task.title,
        startMs: slot.startMs,
        endMs: slot.endMs,
        allDay: slot.allDay,
        timeZone: slot.allDay ? 'UTC' : timeZone,
        description: _description(task),
        // 提醒交给本机通知，日历事件不再挂一遍，避免同一时刻弹两次。
        // 文档第 7.2 节第 5 条要求「同一条提醒只弹一次」。
        reminderMinutes: null,
      );

      plans.add(CalendarPlan(
        taskId: task.id,
        draft: draft,
        key: [
          task.title,
          slot.startMs,
          slot.endMs,
          slot.allDay,
          task.status.name,
        ].join('|'),
      ));
    }

    // 稳定排序：先按开始时间，再按任务 id。同步顺序稳定，日志才可对比。
    plans.sort((a, b) {
      final byTime = a.draft.startMs.compareTo(b.draft.startMs);
      return byTime != 0 ? byTime : a.taskId.compareTo(b.taskId);
    });
    return plans;
  }

  /// 算出事件在日历上的起止。
  ///
  /// 返回 null 表示这个排期无法表达成事件（例如日期解析失败）。
  static ({int startMs, int endMs, bool allDay})? _slotOf(
    PlanValue start,
    PlanValue end,
    String timeZone,
  ) {
    // 两端都是「仅日期」→ 全天事件。DTEND 取结束日期的次日零点，
    // 因为日历的区间是左闭右开；写成当天零点会让事件凭空消失。
    if (start.isDate && end.isDate) {
      final from = _parseDate(start.date);
      final to = _parseDate(end.date);
      if (from == null || to == null) return null;
      final inclusiveEnd = to.isBefore(from) ? from : to;
      final exclusiveEnd = inclusiveEnd.add(const Duration(days: 1));
      return (
        startMs: from.millisecondsSinceEpoch,
        endMs: exclusiveEnd.millisecondsSinceEpoch,
        allDay: true,
      );
    }

    // 至少一端带时刻 → 定时事件。缺的那端用另一端补齐，给一个
    // 最小可读时长，而不是 0 长度（0 长度事件在多数日历里不可见）。
    final startAt = _instantOf(start, timeZone, endOfDay: false);
    final endAt = _instantOf(end, timeZone, endOfDay: true);
    if (startAt == null || endAt == null) return null;
    final safeEnd = endAt.isAfter(startAt)
        ? endAt
        : startAt.add(const Duration(minutes: 30));
    return (
      startMs: startAt.millisecondsSinceEpoch,
      endMs: safeEnd.millisecondsSinceEpoch,
      allDay: false,
    );
  }

  /// 把一个排期值折算成绝对时刻。
  ///
  /// 仅日期时按本地日历日的开始或结束理解：作为起点用 00:00，
  /// 作为终点用 23:59。这样「只有截止日期」的任务会占满那一天。
  static DateTime? _instantOf(
    PlanValue value,
    String timeZone, {
    required bool endOfDay,
  }) {
    if (!value.isDate) {
      final at = DateTime.tryParse(value.at ?? '');
      return at?.toUtc();
    }
    final day = _parseDate(value.date);
    if (day == null) return null;
    return endOfDay
        ? day.add(const Duration(hours: 23, minutes: 59))
        : day;
  }

  static DateTime? _parseDate(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final parts = raw.split('-');
    if (parts.length != 3) return null;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final d = int.tryParse(parts[2]);
    if (y == null || m == null || d == null) return null;
    return DateTime(y, m, d);
  }

  /// 事件说明。带上来源标记，用户在系统日历里看到时知道这是同步来的。
  static String _description(Task task) {
    final lines = <String>[];
    if (task.body.trim().isNotEmpty) {
      // 日历的事件说明不渲染 Markdown，把标记符号去掉更易读。
      lines.add(task.body.replaceAll(RegExp(r'[#*`>_-]'), '').trim());
    }
    lines.add('由待办同步');
    return lines.join('\n\n');
  }

  /// 执行一次同步，返回实际做了什么。
  ///
  /// [existing] 是本地映射表（任务 → 事件）。不传就等于把日历里的
  /// 事件全部当成陌生事件：每轮都会重新插入一批，用户的日历里出现成对
  /// 的重复事件。所以这个参数是必需的，不是可选的优化。
  ///
  /// 顺序很重要：先写、再删。反过来的话，一旦中途失败，用户会看到
  /// 「事件全没了但任务还在」。
  Future<CalendarSyncReport> run(
    Iterable<Task> tasks, {
    CalendarLinks existing = const {},
  }) async {
    if (!calendar.supported) return const CalendarSyncReport(unsupported: true);
    if (!await calendar.hasAccess()) {
      return const CalendarSyncReport(noPermission: true);
    }

    final calendarId = await calendar.ensureCalendar(calendarName);
    final plans = plan(tasks, timeZone: timeZone, now: _now());

    // 只把日历里真实存在的事件当作可更新目标：用户可能已经把它删了，
    // 这时应该新建而不是拿一个失效 id 去 update。
    final live = await calendar.listEventIds();
    final links = <String, int>{};
    var created = 0;
    var updated = 0;
    final failures = <String>[];

    for (final plan in plans) {
      final known = existing[plan.taskId];
      final reusable = known != null && live.contains(known) ? known : null;
      try {
        final id = await calendar.upsertEvent(
          calendarId,
          CalendarEventDraft(
            title: plan.draft.title,
            startMs: plan.draft.startMs,
            endMs: plan.draft.endMs,
            allDay: plan.draft.allDay,
            timeZone: plan.draft.timeZone,
            description: plan.draft.description,
            eventId: reusable,
          ),
        );
        links[plan.taskId] = id;
        if (reusable == null) {
          created++;
        } else {
          updated++;
        }
      } catch (e) {
        // 单条失败不中断整轮：其余任务照常同步，失败项在下次同步重试。
        // 保留旧映射能避免下一轮把它当成新任务又插一条。
        if (known != null) links[plan.taskId] = known;
        failures.add('${plan.taskId}: $e');
      }
    }

    // 清理：本应用日历里、但这次没有对应任务的遗留事件。
    // 用「本轮写入的 id 集合」做差集，而不是按标题猜——同名任务很常见。
    final keep = links.values.toSet();
    var removed = 0;
    for (final id in live.difference(keep)) {
      try {
        await calendar.deleteEvent(id);
        removed++;
      } catch (e) {
        failures.add('event $id: $e');
      }
    }

    return CalendarSyncReport(
      created: created,
      updated: updated,
      removed: removed,
      total: plans.length,
      failures: failures,
      links: links,
    );
  }
}

/// 一次同步的结果。界面据此显示状态，失败项保留到下次重试。
@immutable
class CalendarSyncReport {
  const CalendarSyncReport({
    this.created = 0,
    this.updated = 0,
    this.removed = 0,
    this.total = 0,
    this.failures = const [],
    this.links = const {},
    this.unsupported = false,
    this.noPermission = false,
  });

  final int created;
  final int updated;
  final int removed;
  final int total;
  final List<String> failures;

  /// 本轮同步后「任务 → 事件 id」的最新映射，调用方据此落库。
  final CalendarLinks links;
  final bool unsupported;
  final bool noPermission;

  bool get ok => !unsupported && !noPermission && failures.isEmpty;
}
