/// 领域模型，与 `/api/v1` 的 JSON 一一对应。
///
/// 手写而不是从 OpenAPI 生成：生成器会把 `type: [object, 'null']`
/// 这类可空表达生成成难读的联合类型，而这里需要的是「这个字段为空
/// 意味着什么」的显式判断。凡是容易读错的字段都在注释里写清楚。
library;

/// 任务状态。四个值是互斥的，不是标志位。
enum TaskStatus {
  notStarted('not_started'),
  inProgress('in_progress'),
  completed('completed'),
  canceled('canceled');

  const TaskStatus(this.wire);

  /// 与后端一致的字符串值。
  final String wire;

  static TaskStatus parse(String? v) => switch (v) {
        'in_progress' => TaskStatus.inProgress,
        'completed' => TaskStatus.completed,
        'canceled' => TaskStatus.canceled,
        _ => TaskStatus.notStarted,
      };

  String get label => switch (this) {
        TaskStatus.notStarted => '待开始',
        TaskStatus.inProgress => '进行中',
        TaskStatus.completed => '已完成',
        TaskStatus.canceled => '已取消',
      };

  /// 未完成。取消不算未完成——它在统计里是独立的一类。
  bool get isOpen => this == TaskStatus.notStarted || this == TaskStatus.inProgress;

  bool get isClosed => !isOpen;
}

/// 计划时间点的精度。
enum PlanKind {
  date('date'),
  dateTime('date_time');

  const PlanKind(this.wire);
  final String wire;

  static PlanKind parse(String? v) =>
      v == 'date_time' ? PlanKind.dateTime : PlanKind.date;
}

/// 计划时间点。
///
/// 两种精度共用一个结构：`kind == date` 时读 [date]，否则读 [at]。
/// 混用是允许的——「27 日开始、29 日 14:30 截止」很常见，
/// 不要试图把两端统一成同一种精度。
class PlanValue {
  const PlanValue({
    required this.kind,
    this.date,
    this.at,
    required this.timeZone,
  });

  const PlanValue.date(String this.date, {required this.timeZone})
      : kind = PlanKind.date,
        at = null;

  const PlanValue.instant(String this.at, {required this.timeZone})
      : kind = PlanKind.dateTime,
        date = null;

  final PlanKind kind;

  /// 本地日历日 `YYYY-MM-DD`，仅 [PlanKind.date]。
  final String? date;

  /// UTC 绝对时刻，仅 [PlanKind.dateTime]。
  final String? at;

  /// 解释这个值所用的时区。
  final String timeZone;

  bool get isDate => kind == PlanKind.date;

  /// 用于比较的规范化键。两端精度不同也算不同——但比较同一侧的两个值时
  /// 必须用它，不能直接比 `==`，因为 `PlanValue` 没有覆写相等。
  String get key => kind == PlanKind.date ? 'd:$date' : 't:$at';

  Map<String, dynamic> toJson() => {
        'kind': kind.wire,
        if (kind == PlanKind.date) 'date': date,
        if (kind == PlanKind.dateTime) 'at': at,
        'timeZone': timeZone,
      };

  static PlanValue? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final m = raw.cast<String, dynamic>();
    final kind = PlanKind.parse(m['kind'] as String?);
    final tz = (m['timeZone'] as String?) ?? 'Asia/Shanghai';
    if (kind == PlanKind.date) {
      final d = m['date'] as String?;
      if (d == null || d.isEmpty) return null;
      return PlanValue.date(d, timeZone: tz);
    }
    final at = m['at'] as String?;
    if (at == null || at.isEmpty) return null;
    return PlanValue.instant(at, timeZone: tz);
  }
}

class Label {
  const Label({
    required this.id,
    required this.name,
    required this.color,
    required this.version,
  });

  final String id;
  final String name;

  /// 形如 `#f00` 或 `#ff0000`。解析失败时由界面回落到墨色。
  final String color;
  final int version;

  static Label fromJson(Map<String, dynamic> m) => Label(
        id: m['id'] as String? ?? '',
        name: m['name'] as String? ?? '',
        color: m['color'] as String? ?? '',
        version: (m['version'] as num?)?.toInt() ?? 0,
      );
}

class Task {
  const Task({
    required this.id,
    required this.projectId,
    required this.parentId,
    required this.title,
    required this.body,
    required this.status,
    required this.priority,
    required this.plannedStart,
    required this.plannedEnd,
    required this.completedAt,
    required this.completedDueAt,
    required this.canceledAt,
    required this.estimateMinutes,
    required this.version,
    required this.createdAt,
    required this.updatedAt,
    required this.overdue,
    required this.labels,
    required this.childCount,
    required this.doneChildCount,
  });

  final String id;
  final String projectId;

  /// 只允许一级子任务，所以这里要么是空，要么是某个顶层任务的 id。
  final String? parentId;

  final String title;

  /// Markdown 源码。
  final String body;

  final TaskStatus status;

  /// -2..2，0 表示未设置。
  final int priority;

  final PlanValue? plannedStart;
  final PlanValue? plannedEnd;

  final DateTime? completedAt;

  /// 完成那一刻的截止快照。统计「是否按时」用它，而不是当前 [plannedEnd]——
  /// 完成后改期不该改写历史判断。
  final DateTime? completedDueAt;

  final DateTime? canceledAt;
  final int? estimateMinutes;
  final int version;
  final DateTime createdAt;
  final DateTime updatedAt;

  /// 由服务端按当前时间算出。客户端不要自己算——时区口径一错就整体偏一天。
  final bool overdue;

  final List<Label> labels;
  final int childCount;
  final int doneChildCount;

  bool get isSubtask => parentId != null;
  bool get hasChildren => childCount > 0;

  /// 有子任务时用「2/3」表达进度；父任务自身状态与子任务各自维护。
  double get childProgress => childCount == 0 ? 0 : doneChildCount / childCount;

  static Task fromJson(Map<String, dynamic> m) => Task(
        id: m['id'] as String? ?? '',
        projectId: m['projectId'] as String? ?? '',
        parentId: m['parentId'] as String?,
        title: m['title'] as String? ?? '',
        body: m['body'] as String? ?? '',
        status: TaskStatus.parse(m['status'] as String?),
        priority: (m['priority'] as num?)?.toInt() ?? 0,
        plannedStart: PlanValue.fromJson(m['plannedStart']),
        plannedEnd: PlanValue.fromJson(m['plannedEnd']),
        completedAt: _dt(m['completedAt']),
        completedDueAt: _dt(m['completedDueAt']),
        canceledAt: _dt(m['canceledAt']),
        estimateMinutes: (m['estimateMinutes'] as num?)?.toInt(),
        version: (m['version'] as num?)?.toInt() ?? 0,
        createdAt: _dt(m['createdAt']) ?? DateTime.now(),
        updatedAt: _dt(m['updatedAt']) ?? DateTime.now(),
        overdue: m['overdue'] == true,
        labels: (m['labels'] as List?)
                ?.whereType<Map>()
                .map((e) => Label.fromJson(e.cast<String, dynamic>()))
                .toList() ??
            const [],
        childCount: (m['childCount'] as num?)?.toInt() ?? 0,
        doneChildCount: (m['doneChildCount'] as num?)?.toInt() ?? 0,
      );

  /// 就地更新，用于状态转换后就地替换列表项而不重排。
  Task copyWith({
    TaskStatus? status,
    PlanValue? plannedStart,
    PlanValue? plannedEnd,
    String? title,
    String? body,
    int? priority,
    int? estimateMinutes,
    int? version,
    bool? overdue,
    DateTime? completedAt,
    DateTime? canceledAt,
    int? doneChildCount,
  }) =>
      Task(
        id: id,
        projectId: projectId,
        parentId: parentId,
        title: title ?? this.title,
        body: body ?? this.body,
        status: status ?? this.status,
        priority: priority ?? this.priority,
        plannedStart: plannedStart ?? this.plannedStart,
        plannedEnd: plannedEnd ?? this.plannedEnd,
        completedAt: completedAt ?? this.completedAt,
        completedDueAt: completedDueAt,
        canceledAt: canceledAt ?? this.canceledAt,
        estimateMinutes: estimateMinutes ?? this.estimateMinutes,
        version: version ?? this.version,
        createdAt: createdAt,
        updatedAt: updatedAt,
        overdue: overdue ?? this.overdue,
        labels: labels,
        childCount: childCount,
        doneChildCount: doneChildCount ?? this.doneChildCount,
      );
}

/// 「我的一天」里一条命中的规则。
enum MyDaySource {
  scheduled('scheduled', '今日计划'),
  overdue('overdue', '逾期'),
  event('event', '日程'),
  picked('picked', '手动加入');

  const MyDaySource(this.wire, this.label);
  final String wire;
  final String label;

  static MyDaySource? parse(String? v) {
    for (final s in values) {
      if (s.wire == v) return s;
    }
    return null;
  }
}

class MyDayItem {
  const MyDayItem({required this.task, required this.sources, required this.picked});

  final Task task;

  /// 可能同时命中多条规则。界面要说清「为什么它在这里」。
  final List<MyDaySource> sources;
  final bool picked;

  static MyDayItem fromJson(Map<String, dynamic> m) => MyDayItem(
        task: Task.fromJson(m),
        sources: (m['sources'] as List?)
                ?.map((e) => MyDaySource.parse('$e'))
                .whereType<MyDaySource>()
                .toList() ??
            const [],
        picked: m['picked'] == true,
      );
}

class MyDay {
  const MyDay({
    required this.date,
    required this.items,
    required this.scheduledCount,
    required this.overdueCount,
    required this.overdueTotal,
    required this.hasMoreOverdue,
    required this.carriedOver,
  });

  final String date;
  final List<MyDayItem> items;
  final int scheduledCount;
  final int overdueCount;

  /// 逾期总数。可能大于 [overdueCount]——首页只展示到偏好上限。
  final int overdueTotal;
  final bool hasMoreOverdue;

  /// 昨天手动加入且仍未完成的，用于首次打开首页时提示一次。
  final List<MyDayItem> carriedOver;

  /// 逾期优先：「今天计划」且同时逾期的归到逾期组，逾期更需要被看见。
  List<MyDayItem> get overdue =>
      items.where((i) => i.sources.contains(MyDaySource.overdue)).toList();

  /// 今天计划（不含逾期、不含手动加入）。
  List<MyDayItem> get scheduled => items
      .where((i) =>
          i.sources.contains(MyDaySource.scheduled) &&
          !i.sources.contains(MyDaySource.overdue))
      .toList();

  /// 手动加入且不命中任何自动规则的条目。
  ///
  /// 与 Web 版的分组口径一致：已知同时命中 scheduled/overdue 的不重复
  /// 展示在「手动加入」组里，而是留在它本来的组中。
  List<MyDayItem> get picked => items
      .where((i) =>
          i.picked &&
          !i.sources.contains(MyDaySource.scheduled) &&
          !i.sources.contains(MyDaySource.overdue))
      .toList();

  static MyDay fromJson(Map<String, dynamic> m) => MyDay(
        date: m['date'] as String? ?? '',
        items: (m['items'] as List?)
                ?.whereType<Map>()
                .map((e) => MyDayItem.fromJson(e.cast<String, dynamic>()))
                .toList() ??
            const [],
        scheduledCount: (m['scheduledCount'] as num?)?.toInt() ?? 0,
        overdueCount: (m['overdueCount'] as num?)?.toInt() ?? 0,
        overdueTotal: (m['overdueTotal'] as num?)?.toInt() ?? 0,
        hasMoreOverdue: m['hasMoreOverdue'] == true,
        carriedOver: (m['carriedOver'] as List?)
                ?.whereType<Map>()
                .map((e) => MyDayItem.fromJson(e.cast<String, dynamic>()))
                .toList() ??
            const [],
      );
}

class Project {
  const Project({
    required this.id,
    required this.parentId,
    required this.name,
    required this.isInbox,
    required this.sortOrder,
    required this.version,
    required this.children,
  });

  final String id;
  final String? parentId;
  final String name;

  /// 收件箱是系统内置项目，不可改名不可删除。
  final bool isInbox;
  final int sortOrder;
  final int version;
  final List<Project> children;

  bool get hasChildren => children.isNotEmpty;

  static Project fromJson(Map<String, dynamic> m) => Project(
        id: m['id'] as String? ?? '',
        parentId: m['parentId'] as String?,
        name: m['name'] as String? ?? '',
        isInbox: m['isInbox'] == true,
        sortOrder: (m['sortOrder'] as num?)?.toInt() ?? 0,
        version: (m['version'] as num?)?.toInt() ?? 0,
        children: (m['children'] as List?)
                ?.whereType<Map>()
                .map((e) => Project.fromJson(e.cast<String, dynamic>()))
                .toList() ??
            const [],
      );
}

class TaskListPage {
  const TaskListPage({required this.items, required this.total, required this.nextCursor});

  final List<Task> items;
  final int total;

  /// 空表示没有下一页。翻页时原样回传，不要自己拼游标。
  final String? nextCursor;

  static TaskListPage fromJson(Map<String, dynamic> m) => TaskListPage(
        items: (m['items'] as List?)
                ?.whereType<Map>()
                .map((e) => Task.fromJson(e.cast<String, dynamic>()))
                .toList() ??
            const [],
        total: (m['total'] as num?)?.toInt() ?? 0,
        nextCursor: m['nextCursor'] as String?,
      );
}

/// 日历上的一条内容：任务或日程。
class CalendarEntry {
  const CalendarEntry({
    required this.type,
    required this.id,
    required this.title,
    required this.status,
    required this.allDay,
    required this.startAt,
    required this.endAt,
    required this.startDateLocal,
    required this.endDateLocal,
    required this.virtual,
    required this.overdue,
  });

  final String type;
  final String? id;
  final String title;
  final TaskStatus? status;
  final bool allDay;
  final DateTime? startAt;
  final DateTime? endAt;

  /// 服务端按窗口时区算好的本地日期，直接用来决定落哪一格。
  /// **不要**拿 [startAt] 自己换算——锚点是周三 00:00 东八区，
  /// 它的 UTC 时刻是周二 16:00Z，漏一次时区就整体偏一天。
  final String startDateLocal;
  final String endDateLocal;

  final bool virtual;

  /// 逾期标记。服务端在日历条目上带出，用于区分「今天到期」与「已经迟了」。
  final bool overdue;

  bool get isEvent => type == 'event';

  static CalendarEntry fromJson(Map<String, dynamic> m) => CalendarEntry(
        type: m['type'] as String? ?? 'task',
        id: (m['id'] as String?)?.isEmpty == true ? null : m['id'] as String?,
        title: m['title'] as String? ?? '',
        status: m['status'] == null ? null : TaskStatus.parse(m['status'] as String?),
        allDay: m['allDay'] == true,
        startAt: _dt(m['startAt']),
        endAt: _dt(m['endAt']),
        startDateLocal: m['startDateLocal'] as String? ?? '',
        endDateLocal: m['endDateLocal'] as String? ?? '',
        virtual: m['virtual'] == true,
        overdue: m['overdue'] == true,
      );
}

class CalendarWindow {
  const CalendarWindow({
    required this.from,
    required this.to,
    required this.items,
    required this.today,
    required this.truncated,
  });

  final String from;
  final String to;
  final List<CalendarEntry> items;

  /// 窗口时区下的今天，用于高亮。
  final String today;

  /// 撞上查询上限时为真，[items] 只是一部分。界面必须说出来，
  /// 否则「某几个月的格子空着」看起来像那段时间真没安排。
  final bool truncated;

  /// 按开始日期分桶。跨日条目只落在起始格。
  Map<String, List<CalendarEntry>> groupByDate() {
    final map = <String, List<CalendarEntry>>{};
    for (final e in items) {
      (map[e.startDateLocal] ??= []).add(e);
    }
    for (final list in map.values) {
      list.sort((a, b) {
        if (a.allDay != b.allDay) return a.allDay ? -1 : 1;
        final at = a.startAt, bt = b.startAt;
        if (at != null && bt != null) return at.compareTo(bt);
        return a.title.compareTo(b.title);
      });
    }
    return map;
  }

  static CalendarWindow fromJson(Map<String, dynamic> m) => CalendarWindow(
        from: m['from'] as String? ?? '',
        to: m['to'] as String? ?? '',
        items: (m['items'] as List?)
                ?.whereType<Map>()
                .map((e) => CalendarEntry.fromJson(e.cast<String, dynamic>()))
                .toList() ??
            const [],
        today: m['today'] as String? ?? '',
        truncated: m['truncated'] == true,
      );
}

class StatsSummary {
  const StatsSummary({
    required this.from,
    required this.to,
    required this.total,
    required this.open,
    required this.completed,
    required this.canceled,
    required this.overdue,
    required this.withDue,
    required this.onTime,
    required this.late,
    required this.workMinutes,
    required this.estimateMinutes,
  });

  final String from;
  final String to;
  final int total;
  final int open;
  final int completed;
  final int canceled;
  final int overdue;

  /// 有截止时间的任务数，是 [overdue] 的分母。
  final int withDue;

  /// 按时完成的条数。分母是「已完成且有截止快照」的，不是全部已完成。
  final int onTime;
  final int late;
  final int workMinutes;
  final int estimateMinutes;

  /// 完成率的分母要减掉取消——主动放弃不该显示成效率下降。
  double get completionRate {
    final denom = total - canceled;
    return denom <= 0 ? 0 : completed / denom;
  }

  /// 按时率。分母为零时返回 null，界面显示「无数据」而不是 0%。
  double? get onTimeRate {
    final denom = onTime + late;
    return denom == 0 ? null : onTime / denom;
  }

  static StatsSummary fromJson(Map<String, dynamic> m) {
    final range = (m['range'] as Map?)?.cast<String, dynamic>() ?? const {};
    int n(String k) => (m[k] as num?)?.toInt() ?? 0;
    return StatsSummary(
      from: range['from'] as String? ?? '',
      to: range['to'] as String? ?? '',
      total: n('total'),
      open: n('open'),
      completed: n('completed'),
      canceled: n('canceled'),
      overdue: n('overdue'),
      withDue: n('withDue'),
      onTime: n('onTime'),
      late: n('late'),
      workMinutes: n('workMinutes'),
      estimateMinutes: n('estimateMinutes'),
    );
  }
}

class StatsBucket {
  const StatsBucket({required this.date, required this.created, required this.completed});

  /// 桶的起始本地日期；按周聚合时是那周的周一。
  final String date;
  final int created;
  final int completed;

  static StatsBucket fromJson(Map<String, dynamic> m) => StatsBucket(
        date: m['date'] as String? ?? '',
        created: (m['created'] as num?)?.toInt() ?? 0,
        completed: (m['completed'] as num?)?.toInt() ?? 0,
      );
}

class StatsTrend {
  const StatsTrend({required this.unit, required this.buckets});

  final String unit;

  /// 铺满整个窗口，缺失的桶补 0 而不是省略——中间少一天会让折线
  /// 把两端直接连起来，看起来像那天有数据。
  final List<StatsBucket> buckets;

  static StatsTrend fromJson(Map<String, dynamic> m) => StatsTrend(
        unit: m['unit'] as String? ?? 'day',
        buckets: (m['buckets'] as List?)
                ?.whereType<Map>()
                .map((e) => StatsBucket.fromJson(e.cast<String, dynamic>()))
                .toList() ??
            const [],
      );
}

class ProjectBreakdown {
  const ProjectBreakdown({
    required this.projectId,
    required this.projectName,
    required this.total,
    required this.completed,
    required this.canceled,
    required this.rate,
  });

  final String projectId;
  final String projectName;
  final int total;
  final int completed;
  final int canceled;
  final double rate;

  static ProjectBreakdown fromJson(Map<String, dynamic> m) => ProjectBreakdown(
        projectId: m['projectId'] as String? ?? '',
        projectName: m['projectName'] as String? ?? '',
        total: (m['total'] as num?)?.toInt() ?? 0,
        completed: (m['completed'] as num?)?.toInt() ?? 0,
        canceled: (m['canceled'] as num?)?.toInt() ?? 0,
        rate: (m['rate'] as num?)?.toDouble() ?? 0,
      );
}

class StatsCompletion {
  const StatsCompletion({
    required this.overall,
    required this.onTimeRate,
    required this.projects,
  });

  final double overall;
  final double onTimeRate;
  final List<ProjectBreakdown> projects;

  static StatsCompletion fromJson(Map<String, dynamic> m) => StatsCompletion(
        overall: (m['overall'] as num?)?.toDouble() ?? 0,
        onTimeRate: (m['onTimeRate'] as num?)?.toDouble() ?? 0,
        projects: (m['projects'] as List?)
                ?.whereType<Map>()
                .map((e) => ProjectBreakdown.fromJson(e.cast<String, dynamic>()))
                .toList() ??
            const [],
      );
}

class InstanceMeta {
  const InstanceMeta({
    required this.version,
    required this.apiVersion,
    required this.timeZone,
    required this.officePreview,
    required this.frontendPresent,
  });

  final String version;
  final String apiVersion;
  final String timeZone;

  /// 实例能否把 Office 文档转成可预览格式。为 false 时只提供下载。
  final bool officePreview;
  final bool frontendPresent;

  static InstanceMeta fromJson(Map<String, dynamic> m) => InstanceMeta(
        version: m['version'] as String? ?? '',
        apiVersion: m['apiVersion'] as String? ?? '',
        timeZone: m['timeZone'] as String? ?? 'Asia/Shanghai',
        officePreview: m['officePreview'] == true,
        frontendPresent: m['frontendPresent'] == true,
      );
}

class SetupState {
  const SetupState({
    required this.needsSetup,
    required this.defaultUsername,
    required this.defaultTimeZone,
    required this.bootstrapConfigured,
  });

  final bool needsSetup;
  final String defaultUsername;
  final String defaultTimeZone;
  final bool bootstrapConfigured;

  static SetupState fromJson(Map<String, dynamic> m) => SetupState(
        needsSetup: m['needsSetup'] == true,
        defaultUsername: m['defaultUsername'] as String? ?? 'admin',
        defaultTimeZone: m['defaultTimeZone'] as String? ?? 'Asia/Shanghai',
        bootstrapConfigured: m['bootstrapConfigured'] == true,
      );
}

class UserPreferences {
  const UserPreferences({
    required this.timeZone,
    required this.theme,
    required this.ganttWarn,
    required this.overdueLimit,
  });

  final String timeZone;

  /// light / dark / system。
  final String theme;
  final bool ganttWarn;
  final int overdueLimit;

  static const fallback = UserPreferences(
    timeZone: 'Asia/Shanghai',
    theme: 'system',
    ganttWarn: true,
    overdueLimit: 10,
  );

  static UserPreferences fromJson(Map<String, dynamic> m) => UserPreferences(
        timeZone: m['timeZone'] as String? ?? 'Asia/Shanghai',
        theme: m['theme'] as String? ?? 'system',
        ganttWarn: m['ganttWarn'] != false,
        overdueLimit: (m['overdueLimit'] as num?)?.toInt() ?? 10,
      );
}

class Account {
  const Account({required this.username, required this.preferences});

  final String username;
  final UserPreferences preferences;

  static Account fromJson(Map<String, dynamic> m) => Account(
        username: m['username'] as String? ?? '',
        preferences: UserPreferences.fromJson(
          (m['preferences'] as Map?)?.cast<String, dynamic>() ?? const {},
        ),
      );
}

/// 甘特图上的一条。
class GanttBar {
  const GanttBar({
    required this.id,
    required this.projectId,
    required this.title,
    required this.status,
    required this.startDate,
    required this.endDate,
    required this.startAt,
    required this.endAt,
    required this.allDay,
    required this.unplanned,
    required this.conflict,
    required this.virtual,
    required this.occurrenceKey,
  });

  final String id;
  final String projectId;
  final String title;
  final TaskStatus status;

  /// 日期精度时的本地日期；分钟精度时为 null。
  final String? startDate;

  /// 日期精度时的本地日期（**含这一天**，不是排他次日）。
  final String? endDate;

  /// 绝对时刻，无排期的一端为 null。
  final DateTime? startAt;
  final DateTime? endAt;

  /// 这条任务的排期是日期精度。
  final bool allDay;

  /// 开始或完成缺一端，画不成一条完整的条。
  final bool unplanned;

  /// 与同项目其它任务重叠。
  final bool conflict;

  /// 尚未物化的重复发生。**没有 id**，必须靠它判断是预览而不是事实。
  final bool virtual;

  /// 虚拟发生的稳定标识。
  final String? occurrenceKey;

  bool get scheduled => startAt != null && endAt != null;

  static GanttBar fromJson(Map<String, dynamic> m) => GanttBar(
        id: '${m['id'] ?? ''}',
        projectId: '${m['projectId'] ?? ''}',
        title: '${m['title'] ?? ''}',
        status: TaskStatus.parse(m['status'] as String?),
        startDate: m['startDate'] as String?,
        endDate: m['endDate'] as String?,
        startAt: _dt(m['startAt']),
        endAt: _dt(m['endAt']),
        allDay: m['allDay'] == true,
        unplanned: m['unplanned'] == true,
        conflict: m['conflict'] == true,
        virtual: m['virtual'] == true,
        occurrenceKey: m['occurrenceKey'] as String?,
      );
}

/// 甘特窗口。
///
/// 四组数据语义完全不同，不能混着用：
///   - [bars]：窗口内有排期的任务，[GanttBar.conflict] 标出重叠的；
///   - [unplanned]：缺一端排期、画不成完整条的任务；
///   - [virtual]：尚未物化的重复发生（没有 id，拖动应「建任务」而非「改期」）；
///   - [warnings]：前置计划完成晚于后续计划开始。
///
/// [warnEnabled] 关闭时 [warnings] **仍然返回**，只是界面不显示——
/// 「不显示」和「不知道」是两件事。
class GanttWindow {
  const GanttWindow({
    required this.projectId,
    required this.from,
    required this.to,
    required this.bars,
    required this.unplanned,
    required this.virtual,
    required this.warnings,
    required this.warnEnabled,
  });

  final String projectId;
  final String from;
  final String to;
  final List<GanttBar> bars;
  final List<GanttBar> unplanned;
  final List<GanttBar> virtual;
  final List<({String predecessorId, String successorId, String reason, bool missing})> warnings;
  final bool warnEnabled;

  static GanttWindow fromJson(Map<String, dynamic> m) {
    List<GanttBar> bars(Object? v) => (v as List? ?? const [])
        .whereType<Map>()
        .map((e) => GanttBar.fromJson(e.cast<String, dynamic>()))
        .toList();
    return GanttWindow(
      projectId: '${m['projectId'] ?? ''}',
      from: '${m['from'] ?? ''}',
      to: '${m['to'] ?? ''}',
      bars: bars(m['bars']),
      unplanned: bars(m['unplanned']),
      virtual: bars(m['virtual']),
      warnings: (m['warnings'] as List? ?? const []).whereType<Map>().map((e) {
        final w = e.cast<String, dynamic>();
        return (
          predecessorId: '${w['predecessorId'] ?? ''}',
          successorId: '${w['successorId'] ?? ''}',
          reason: '${w['reason'] ?? ''}',
          missing: w['missing'] == true,
        );
      }).toList(),
      warnEnabled: m['warnEnabled'] != false,
    );
  }
}

/// 依赖图上的一个邻接任务。
class DependencyNode {
  const DependencyNode({
    required this.id,
    required this.title,
    required this.status,
    required this.projectId,
  });

  final String id;
  final String title;
  final TaskStatus status;
  final String projectId;

  bool get open => status == TaskStatus.notStarted || status == TaskStatus.inProgress;

  static DependencyNode fromJson(Map<String, dynamic> m) => DependencyNode(
        id: '${m['id'] ?? ''}',
        title: '${m['title'] ?? ''}',
        status: TaskStatus.parse(m['status'] as String?),
        projectId: '${m['projectId'] ?? ''}',
      );
}

/// 任务两侧的依赖。
///
/// [predecessors] 是「我被人挡着」，[successors] 是「我挡着别人」——
/// 两个方向必须分开，混成一个列表后界面就分不清该显示「等待」还是「阻塞」。
class TaskDependencies {
  const TaskDependencies({
    required this.predecessors,
    required this.successors,
    required this.blocked,
    required this.blocking,
  });

  final List<DependencyNode> predecessors;
  final List<DependencyNode> successors;

  /// 还有未完成（且未取消）的前置，当前任务不能开工。
  final bool blocked;

  /// 当前任务还没完成，挡着后续任务。
  final bool blocking;

  static TaskDependencies fromJson(Map<String, dynamic> m) => TaskDependencies(
        predecessors: (m['predecessors'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => DependencyNode.fromJson(e.cast<String, dynamic>()))
            .toList(),
        successors: (m['successors'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => DependencyNode.fromJson(e.cast<String, dynamic>()))
            .toList(),
        blocked: m['blocked'] == true,
        blocking: m['blocking'] == true,
      );
}

/// 一条排期冲突。
class ScheduleConflict {
  const ScheduleConflict({
    required this.taskId,
    required this.title,
    required this.start,
    required this.end,
    required this.reason,
  });

  final String taskId;
  final String title;

  /// 冲突区间，UTC；[end] 排他。
  final DateTime? start;
  final DateTime? end;

  /// 可读原因，直接展示。
  final String reason;

  static ScheduleConflict fromJson(Map<String, dynamic> m) => ScheduleConflict(
        taskId: '${m['taskId'] ?? ''}',
        title: '${m['title'] ?? ''}',
        start: _dt(m['start']),
        end: _dt(m['end']),
        reason: '${m['reason'] ?? ''}',
      );
}

/// 排期冲突检查结果。
class ConflictResult {
  const ConflictResult({
    required this.conflicts,
    required this.unscheduled,
    required this.warnEnabled,
    required this.conflictReason,
  });

  final List<ScheduleConflict> conflicts;

  /// 为真表示**判断不了**而不是「没有冲突」——任务缺了开始或完成的一端。
  /// 界面上这必须是两句不同的话，不能合并成「无冲突」。
  final bool unscheduled;

  /// 个人偏好里甘特冲突提示的开关，只影响显示，不影响检测。
  final bool warnEnabled;

  /// unscheduled 为真时解释原因。
  final String conflictReason;

  static ConflictResult fromJson(Map<String, dynamic> m) => ConflictResult(
        conflicts: (m['conflicts'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => ScheduleConflict.fromJson(e.cast<String, dynamic>()))
            .toList(),
        unscheduled: m['unscheduled'] == true,
        warnEnabled: m['warnEnabled'] != false,
        conflictReason: '${m['conflictReason'] ?? ''}',
      );
}

/// 重复规则的类型。
enum RecurrenceKind {
  daily('daily', '每天'),
  weekly('weekly', '每周'),
  monthly('monthly', '每月'),
  yearly('yearly', '每年'),
  monthlyLastWeekday('monthly_last_weekday', '每月最后一个工作日'),
  afterCompletion('after_completion', '完成后');

  const RecurrenceKind(this.wire, this.label);

  final String wire;
  final String label;

  static RecurrenceKind parse(String? v) => switch (v) {
        'daily' => RecurrenceKind.daily,
        'weekly' => RecurrenceKind.weekly,
        'monthly' => RecurrenceKind.monthly,
        'yearly' => RecurrenceKind.yearly,
        'monthly_last_weekday' => RecurrenceKind.monthlyLastWeekday,
        _ => RecurrenceKind.afterCompletion,
      };
}

/// 重复规则。
///
/// 存成原始 map 而不是逐字段展开：字段集随 [kind] 变化（weekly 要
/// weekdays、yearly 要 month），逐字段展开会造出一堆「这个 kind 下
/// 无意义但恒为 null」的字段。规则对象可以直接回传给服务端
/// （请求与响应同形），所以保留 map 也省一次转换。
class RecurrenceRule {
  const RecurrenceRule(this.raw);

  final Map<String, dynamic> raw;

  RecurrenceKind get kind => RecurrenceKind.parse(raw['kind'] as String?);
  int get interval => (raw['interval'] as num?)?.toInt() ?? 1;
  List<int> get weekdays =>
      (raw['weekdays'] as List?)?.map((e) => (e as num).toInt()).toList() ?? const [];
  int? get dayOfMonth => (raw['dayOfMonth'] as num?)?.toInt();
  int? get month => (raw['month'] as num?)?.toInt();
  String? get until => raw['until'] as String?;
  int? get count => (raw['count'] as num?)?.toInt();

  static RecurrenceRule fromJson(Object? v) =>
      RecurrenceRule(v is Map ? v.cast<String, dynamic>() : const {});

  /// 人读的规则描述。界面里要能一眼看懂「每两周的周一三五」。
  String describe() {
    final n = interval;
    return switch (kind) {
      RecurrenceKind.daily => n == 1 ? '每天' : '每 $n 天',
      RecurrenceKind.weekly =>
        n == 1 ? '每周${_weekdayText()}' : '每 $n 周${_weekdayText()}',
      RecurrenceKind.monthly => n == 1 ? '每月 ${dayOfMonth ?? 1} 日' : '每 $n 个月 ${dayOfMonth ?? 1} 日',
      RecurrenceKind.yearly => '每年 ${month ?? 1} 月 ${dayOfMonth ?? 1} 日',
      RecurrenceKind.monthlyLastWeekday => '每月最后一个工作日',
      RecurrenceKind.afterCompletion => '完成后 ${n == 1 ? '' : '$n '}'
          '${raw['unit'] == 'hour' ? '小时' : '天'}',
    };
  }

  String _weekdayText() {
    const names = ['一', '二', '三', '四', '五', '六', '日'];
    final days = weekdays.where((d) => d >= 1 && d <= 7).toList()..sort();
    if (days.isEmpty) return '';
    return days.map((d) => '周${names[d - 1]}').join('、');
  }
}

/// 一条重复系列。
class RecurrenceSeries {
  const RecurrenceSeries({
    required this.id,
    required this.resourceId,
    required this.projectId,
    required this.rule,
    required this.timeZone,
    required this.anchorAt,
    required this.state,
    required this.nextRunAt,
    required this.untilAt,
  });

  final String id;

  /// 模板任务或日程。
  final String resourceId;

  /// 与模板分开存：改了模板所在项目，已生成的实例不该搬家。
  final String? projectId;

  final RecurrenceRule rule;
  final String timeZone;

  /// 起点。库里一律存 RFC 3339。
  final String anchorAt;

  /// active / paused。
  final String state;

  final DateTime? nextRunAt;
  final DateTime? untilAt;

  bool get paused => state == 'paused';

  static RecurrenceSeries fromJson(Map<String, dynamic> m) => RecurrenceSeries(
        id: '${m['id'] ?? ''}',
        resourceId: '${m['resourceId'] ?? ''}',
        projectId: m['projectId'] as String?,
        rule: RecurrenceRule.fromJson(m['rule']),
        timeZone: '${m['timeZone'] ?? 'Asia/Shanghai'}',
        anchorAt: '${m['anchorAt'] ?? ''}',
        state: '${m['state'] ?? 'active'}',
        nextRunAt: _dt(m['nextRunAt']),
        untilAt: _dt(m['untilAt']),
      );
}

/// 一次「将要发生」或「已经发生」。
class RecurrenceOccurrence {
  const RecurrenceOccurrence({
    required this.occurrenceKey,
    required this.plannedAt,
    required this.plannedDate,
    required this.resourceId,
  });

  /// 稳定标识，用于去重。一经生成不再变化，即使用户改期也不改。
  final String occurrenceKey;

  final DateTime? plannedAt;

  /// 系列时区下的本地日期，**由服务端算好**。
  ///
  /// 不让客户端拿 plannedAt 自己换算：锚点是「周三 00:00 Asia/Shanghai」，
  /// 它的 UTC 时刻是「周二 16:00Z」，任何一处漏了时区都会把这一天显示成
  /// 前一天，而且只在非 UTC 时区才复现。
  final String plannedDate;

  /// 物化出来的任务或日程；null 表示还没生成。
  final String? resourceId;

  static RecurrenceOccurrence fromJson(Map<String, dynamic> m) => RecurrenceOccurrence(
        occurrenceKey: '${m['occurrenceKey'] ?? ''}',
        plannedAt: _dt(m['plannedAt']),
        plannedDate: '${m['plannedDate'] ?? ''}',
        resourceId: m['resourceId'] as String?,
      );
}

/// 提醒的触发方式。
enum TriggerKind {
  beforeStart('before_start', '开始前'),
  beforeEnd('before_end', '截止前'),
  atTime('at_time', '指定时刻');

  const TriggerKind(this.wire, this.label);

  final String wire;
  final String label;

  static TriggerKind parse(String? v) => switch (v) {
        'before_start' => TriggerKind.beforeStart,
        'before_end' => TriggerKind.beforeEnd,
        _ => TriggerKind.atTime,
      };
}

/// 一条提醒规则，附带「会不会响」的派生信息。
///
/// [nextFireAt] 与 [skipReason] 互斥，后者非空**不是错误**——它是
/// 「有规则但不会响」的正常状态（任务还没排期、规则被停用）。
/// 界面必须显示出来，否则用户设了提醒却永远收不到，也查不出原因。
class Reminder {
  const Reminder({
    required this.id,
    required this.triggerKind,
    required this.offsetMinutes,
    required this.atLocal,
    required this.channels,
    required this.enabled,
    required this.version,
    required this.nextFireAt,
    required this.skipReason,
    this.snoozedUntil,
  });

  final String id;
  final TriggerKind triggerKind;

  /// 提前量，仅 before_* 使用。0 是合法值（正好在那一刻）。
  final int? offsetMinutes;

  /// 一列两种含义：`at_time` 时是绝对时刻（RFC 3339）；
  /// `before_*` 时是日期精度排期的本地提醒时刻（HH:MM）。
  final String? atLocal;

  /// 保序：用户勾选的顺序就是他的优先级。
  final List<String> channels;

  final bool enabled;
  final int version;

  /// 下一次触发的绝对时刻（UTC）。与 [skipReason] 互斥。
  final DateTime? nextFireAt;

  /// 算不出触发时刻的原因；非空表示这条提醒不会响。
  final String? skipReason;

  /// 「临时忽略到某个时刻」。非空且在未来时这条规则不会排作业。
  final DateTime? snoozedUntil;

  bool get willFire => nextFireAt != null && skipReason == null;

  bool get isSnoozed =>
      snoozedUntil != null && snoozedUntil!.isAfter(DateTime.now());

  static Reminder fromJson(Map<String, dynamic> m) {
    final rule = (m['rule'] as Map?)?.cast<String, dynamic>() ?? m;
    final fire = (m['fire'] as Map?)?.cast<String, dynamic>() ?? const {};
    return Reminder(
      id: '${rule['id'] ?? ''}',
      triggerKind: TriggerKind.parse(rule['triggerKind'] as String?),
      offsetMinutes: (rule['offsetMinutes'] as num?)?.toInt(),
      atLocal: rule['atLocal'] as String?,
      channels: (rule['channels'] as List?)?.map((e) => '$e').toList() ?? const [],
      enabled: rule['enabled'] != false,
      version: (rule['version'] as num?)?.toInt() ?? 0,
      nextFireAt: _dt(fire['nextFireAt']),
      skipReason: fire['skipReason'] as String?,
      snoozedUntil: _dt(rule['snoozedUntil']),
    );
  }
}

/// 一次提醒发送作业的状态。
///
/// 单独枚举而不是裸字符串：`canceled` 是「已失效」不是「失败」，
/// 混在一起会让用户看到一堆莫名的失败记录。
enum ReminderJobState {
  pending('pending', '等待发送'),
  sending('sending', '发送中'),
  sent('sent', '已发送'),
  failed('failed', '发送失败'),
  canceled('canceled', '已失效');

  const ReminderJobState(this.wire, this.label);
  final String wire;
  final String label;

  static ReminderJobState parse(String? v) {
    for (final s in values) {
      if (s.wire == v) return s;
    }
    return ReminderJobState.pending;
  }
}

/// 提醒的发送历史（`/tasks/{id}/reminder-jobs`）。
///
/// 回答「这条提醒为什么没发出去」的唯一材料：`lastError` 是给人看的
/// 原因，`attempts` 是重试了几次。`reminderId` 为空表示这是逾期催办
/// 作业（没有对应的提醒规则）。
class ReminderJob {
  const ReminderJob({
    required this.id,
    required this.reminderId,
    required this.fireAt,
    required this.channel,
    required this.state,
    required this.attempts,
    required this.lastError,
    required this.updatedAt,
  });

  final String id;
  final String reminderId;
  final DateTime? fireAt;
  final String channel;
  final ReminderJobState state;
  final int attempts;
  final String? lastError;
  final DateTime? updatedAt;

  /// 没有对应规则的催办作业。
  bool get isNudge => reminderId.isEmpty;

  static ReminderJob fromJson(Map<String, dynamic> m) => ReminderJob(
        id: '${m['id'] ?? ''}',
        reminderId: '${m['reminderId'] ?? ''}',
        fireAt: _dt(m['fireAt']),
        channel: '${m['channel'] ?? ''}',
        state: ReminderJobState.parse(m['state'] as String?),
        attempts: (m['attempts'] as num?)?.toInt() ?? 0,
        lastError: (m['lastError'] as String?)?.isEmpty == true
            ? null
            : m['lastError'] as String?,
        updatedAt: _dt(m['updatedAt']),
      );
}

/// 回收站里的一条任务。
///
/// 在 [Task] 之上补了删除信息，但**不是** Task 的子类：回收站的字段集
/// 比 Task 窄（没有 labels、childCount、overdue 等），硬套继承会让
/// 那些字段恒为默认值，界面误用时看不出问题。
///
/// 跟随父任务一起被删的子任务不单独出现在列表里，只在 [deletedByTask]
/// 上标出它是跟着哪条父任务进来的；恢复父任务会连带恢复它们。
class TrashedTask {
  const TrashedTask({
    required this.id,
    required this.projectId,
    required this.parentId,
    required this.title,
    required this.status,
    required this.deletedAt,
    required this.deletedByTask,
  });

  final String id;
  final String projectId;
  final String? parentId;
  final String title;
  final TaskStatus status;
  final DateTime? deletedAt;

  /// 非空表示它是跟着这条父任务一起被删的，不能单独恢复。
  final String? deletedByTask;

  bool get isChild => deletedByTask != null;

  static TrashedTask fromJson(Map<String, dynamic> m) => TrashedTask(
        id: '${m['id'] ?? ''}',
        projectId: '${m['projectId'] ?? ''}',
        parentId: m['parentId'] as String?,
        title: '${m['title'] ?? ''}',
        status: TaskStatus.parse(m['status'] as String?),
        deletedAt: _dt(m['deletedAt']),
        deletedByTask: m['deletedByTask'] as String?,
      );
}

/// 一笔工时记录。
///
/// 响应里的日期字段是 `logDate`，而创建/修改时请求体里叫 `date`。
/// 这个不对称是服务端契约本身如此，不是笔误——所以模型只认 `logDate`，
/// 由 [Api] 负责在发请求时改写成 `date`。
class WorkLog {
  const WorkLog({
    required this.id,
    required this.taskId,
    required this.logDate,
    required this.minutes,
    required this.note,
    required this.version,
    required this.createdAt,
  });

  final String id;
  final String taskId;

  /// 本地日历日 `YYYY-MM-DD`。不是时刻——存日期才能让「23:00 加班」
  /// 仍然落在当天。
  final String logDate;

  final int minutes;
  final String note;
  final int version;
  final DateTime? createdAt;

  static WorkLog fromJson(Map<String, dynamic> m) => WorkLog(
        id: '${m['id'] ?? ''}',
        taskId: '${m['taskId'] ?? ''}',
        logDate: '${m['logDate'] ?? ''}',
        minutes: (m['minutes'] as num?)?.toInt() ?? 0,
        note: '${m['note'] ?? ''}',
        version: (m['version'] as num?)?.toInt() ?? 0,
        createdAt: _dt(m['createdAt']),
      );
}

/// Office 预览的可用状态。
/// 只有 [ready] 能在线看，其余一律只能下载。这个区别必须在界面上
/// 表现出来：上传成功不等于能预览，用户点「预览」失败会以为是 bug。
enum PreviewState {
  ready('ready'),
  pending('pending'),
  failed('failed'),
  unsupported('unsupported');

  const PreviewState(this.wire);

  final String wire;

  static PreviewState parse(String? v) => switch (v) {
        'ready' => PreviewState.ready,
        'pending' => PreviewState.pending,
        'failed' => PreviewState.failed,
        _ => PreviewState.unsupported,
      };

  String get label => switch (this) {
        PreviewState.ready => '可预览',
        PreviewState.pending => '转换中',
        PreviewState.failed => '转换失败',
        PreviewState.unsupported => '仅下载',
      };
}

/// 任务附件。
///
/// `url` 与 `previewUrl` 都是**相对路径**（后端刻意如此，方便实例挂在
/// 反代子路径下）。下载或预览时必须拼上实例 baseUrl，不能当成绝对地址。
class Attachment {
  const Attachment({
    required this.id,
    required this.taskId,
    required this.name,
    required this.mediaType,
    required this.sizeBytes,
    required this.previewState,
    required this.createdAt,
    required this.url,
    required this.previewUrl,
  });

  final String id;
  final String taskId;

  /// 原文件名。同一任务内唯一。
  final String name;

  /// 由扩展名归一化得到，不采信客户端声明的类型。
  final String mediaType;
  final int sizeBytes;
  final PreviewState previewState;
  final DateTime? createdAt;

  /// 下载地址，恒存在。
  final String url;

  /// 仅 [previewState] 为 ready 时非空。
  final String? previewUrl;

  bool get canPreview => previewState == PreviewState.ready && (previewUrl?.isNotEmpty ?? false);

  static Attachment fromJson(Map<String, dynamic> m) => Attachment(
        id: '${m['id'] ?? ''}',
        taskId: '${m['taskId'] ?? ''}',
        name: '${m['name'] ?? ''}',
        mediaType: '${m['mediaType'] ?? 'application/octet-stream'}',
        sizeBytes: (m['sizeBytes'] as num?)?.toInt() ?? 0,
        previewState: PreviewState.parse(m['previewState'] as String?),
        createdAt: _dt(m['createdAt']),
        url: '${m['url'] ?? ''}',
        previewUrl: m['previewUrl'] as String?,
      );

  /// 人读的文件大小。1024 进制，与文件管理器一致。
  String get sizeLabel {
    if (sizeBytes < 1024) return '$sizeBytes B';
    if (sizeBytes < 1024 * 1024) return '${(sizeBytes / 1024).toStringAsFixed(1)} KB';
    if (sizeBytes < 1024 * 1024 * 1024) {
      return '${(sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(sizeBytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }

  /// 是否是可内联显示的图片。用来决定列表里要不要给缩略图位置。
  bool get isImage => mediaType.startsWith('image/');
}

DateTime? _dt(Object? v) {
  if (v is! String || v.isEmpty) return null;
  return DateTime.tryParse(v)?.toLocal();
}
