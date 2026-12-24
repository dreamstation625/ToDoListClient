import 'api_client.dart';
import 'models.dart';

/// `/api/v1` 的端点包装。
///
/// 所有路径集中在这里，调用方只调方法，不拼字符串。散落拼路径的写法
/// 迟早会出现 `/api/v1/task/` 这种静默 404，而它在界面上只表现为
/// 「列表空了」，最难自查。
class Api {
  Api(this.client);

  final ApiClient client;

  /* --- 实例与账号 ----------------------------------------------------- */

  Future<InstanceMeta> meta() async {
    final r = await client.send('GET', '/api/v1/meta');
    return InstanceMeta.fromJson(r.asMap);
  }

  Future<SetupState> setupState() async {
    final r = await client.send('GET', '/api/v1/setup');
    return SetupState.fromJson(r.asMap);
  }

  Future<Account> me() async {
    final r = await client.send('GET', '/api/v1/me');
    return Account.fromJson(r.asMap);
  }

  /// 修改密码。
  ///
  /// 成功返回 204；成功后服务端保留当前会话、撤销其他设备的会话。
  /// `account.password_mismatch` 是 400 而不是 401——旧密码填错不能让
  /// 客户端当成会话失效跳回登录页（那会把用户当前页面的输入全丢掉）。
  Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    await client.send('POST', '/api/v1/me/password', body: {
      'currentPassword': currentPassword,
      'newPassword': newPassword,
    });
  }

  /// 登录。成功后 Cookie 与 CSRF 已由 [ApiClient] 捕获。
  Future<Account> login(String username, String password) async {
    await client.send('POST', '/api/v1/sessions', body: {
      'username': username,
      'password': password,
    });
    return me();
  }

  /// 首启建号。成功后直接下发会话，不需要再登录一次。
  Future<Account> createAccount({
    required String username,
    required String password,
    required String timeZone,
  }) async {
    await client.send('POST', '/api/v1/setup', body: {
      'username': username,
      'password': password,
      'timeZone': timeZone,
    });
    return me();
  }

  Future<void> logout() async {
    await client.send('DELETE', '/api/v1/sessions/current');
    client.clearSession();
  }

  Future<UserPreferences> patchPreferences({
    String? timeZone,
    String? theme,
    bool? ganttWarn,
    int? overdueLimit,
  }) async {
    final r = await client.send('PATCH', '/api/v1/preferences', body: {
      if (timeZone != null) 'timeZone': timeZone,
      if (theme != null) 'theme': theme,
      if (ganttWarn != null) 'ganttWarn': ganttWarn,
      if (overdueLimit != null) 'overdueLimit': overdueLimit,
    });
    return UserPreferences.fromJson(r.asMap);
  }

  /* --- 项目 ----------------------------------------------------------- */

  Future<List<Project>> projects() async =>
      projectsFrom(await projectsRaw());

  /// 原始响应。给离线缓存用，理由同 [myDayRaw]：
  /// 存服务端原样 JSON，避免为模型手写 toJson 时漏字段。
  Future<Map<String, dynamic>> projectsRaw() async {
    final r = await client.send('GET', '/api/v1/projects');
    return r.asMap;
  }

  static List<Project> projectsFrom(Map<String, dynamic> raw) =>
      (raw['items'] as List? ?? const [])
          .whereType<Map>()
          .map((e) => Project.fromJson(e.cast<String, dynamic>()))
          .toList();

  Future<Project> createProject(String name, {String? parentId}) async {
    final r = await client.send('POST', '/api/v1/projects', body: {
      'name': name,
      if (parentId != null) 'parentId': parentId,
    });
    // 新建接口返回的 Project 不带 children，这里补一个空列表让类型一致。
    return Project.fromJson({...r.asMap, 'children': const []});
  }

  Future<void> renameProject(String id, {required String name, required int version}) async {
    await client.send('PATCH', '/api/v1/projects/$id', body: {
      'name': name,
      'version': version,
    });
  }

  /// 删除项目。服务端要求项目为空（没有任务和子项目）才能删，
  /// 否则返回 409 + `project.not_empty`，`message` 里带剩余数量。
  /// `version` 走查询参数，与任务/提醒的删除一致。
  Future<void> deleteProject(String id, {required int version}) async {
    await client.send('DELETE', '/api/v1/projects/$id?version=$version');
  }

  /* --- 任务 ----------------------------------------------------------- */

  /// 查询任务。
  ///
  /// 空值一律不写进查询串：后端把 `?search=` 当成「检索空关键字」，
  /// 与「不筛选」不等价，会一条都查不到。
  Future<TaskListPage> tasks({
    String? projectId,
    bool includeSubprojects = false,
    List<TaskStatus> status = const [],
    int? priority,
    String? search,
    String? from,
    String? to,
    bool? overdue,
    String? sort,
    bool descending = false,
    int limit = 100,
    String? cursor,
  }) async {
    return TaskListPage.fromJson(await tasksRaw(
      projectId: projectId,
      includeSubprojects: includeSubprojects,
      status: status,
      priority: priority,
      search: search,
      from: from,
      to: to,
      overdue: overdue,
      sort: sort,
      descending: descending,
      limit: limit,
      cursor: cursor,
    ));
  }

  /// 任务列表的原始响应。给离线缓存用：存服务端原样 JSON，
  /// 理由同 [myDayRaw]（避免手写 toJson 漏字段）。
  Future<Map<String, dynamic>> tasksRaw({
    String? projectId,
    bool includeSubprojects = false,
    List<TaskStatus> status = const [],
    int? priority,
    String? search,
    String? from,
    String? to,
    bool? overdue,
    String? sort,
    bool descending = false,
    int limit = 100,
    String? cursor,
  }) async {
    final q = <String, String>{
      if (projectId != null && projectId.isNotEmpty) 'projectId': projectId,
      if (includeSubprojects) 'includeSubprojects': 'true',
      if (status.isNotEmpty) 'status': status.map((s) => s.wire).join(','),
      if (priority != null) 'priority': '$priority',
      if (search != null && search.isNotEmpty) 'search': search,
      if (from != null && from.isNotEmpty) 'from': from,
      if (to != null && to.isNotEmpty) 'to': to,
      if (overdue == true) 'overdue': 'true',
      if (sort != null && sort.isNotEmpty) 'sort': sort,
      if (descending) 'order': 'desc',
      'limit': '$limit',
      if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
    };
    final r = await client.send('GET', '/api/v1/tasks${_qs(q)}');
    return r.asMap;
  }

  Future<Task> task(String id) async {
    final r = await client.send('GET', '/api/v1/tasks/$id');
    return Task.fromJson(r.asMap);
  }

  /// 单条任务的原始响应。给离线缓存用。
  Future<Map<String, dynamic>> taskRaw(String id) async {
    final r = await client.send('GET', '/api/v1/tasks/$id');
    return r.asMap;
  }

  Future<Task> createTask({
    required String title,
    String? body,
    String? projectId,
    String? parentId,
    int? priority,
    PlanValue? plannedStart,
    PlanValue? plannedEnd,
    int? estimateMinutes,
  }) async {
    final r = await client.send('POST', '/api/v1/tasks', body: {
      'title': title,
      if (body != null && body.isNotEmpty) 'body': body,
      if (projectId != null) 'projectId': projectId,
      if (parentId != null) 'parentId': parentId,
      if (priority != null) 'priority': priority,
      if (plannedStart != null) 'plannedStart': plannedStart.toJson(),
      if (plannedEnd != null) 'plannedEnd': plannedEnd.toJson(),
      if (estimateMinutes != null) 'estimateMinutes': estimateMinutes,
    });
    return Task.fromJson(r.asMap);
  }

  /// 部分更新。字段缺省表示保留当前值；要清空可选字段得显式传 null，
  /// 所以这里用 `clearX` 布尔而不是「传 null 表示不改」。
  Future<Task> patchTask(
    String id, {
    required int version,
    String? title,
    String? body,
    int? priority,
    PlanValue? plannedStart,
    PlanValue? plannedEnd,
    int? estimateMinutes,
    bool clearPlannedStart = false,
    bool clearPlannedEnd = false,
    bool clearEstimate = false,
    String? projectId,
  }) async {
    final r = await client.send('PATCH', '/api/v1/tasks/$id', body: {
      'version': version,
      if (title != null) 'title': title,
      if (body != null) 'body': body,
      if (priority != null) 'priority': priority,
      if (projectId != null) 'projectId': projectId,
      if (clearPlannedStart) 'plannedStart': null,
      if (plannedStart != null) 'plannedStart': plannedStart.toJson(),
      if (clearPlannedEnd) 'plannedEnd': null,
      if (plannedEnd != null) 'plannedEnd': plannedEnd.toJson(),
      if (clearEstimate) 'estimateMinutes': null,
      if (estimateMinutes != null) 'estimateMinutes': estimateMinutes,
    });
    return Task.fromJson(r.asMap);
  }

  Future<void> deleteTask(String id, {required int version}) async {
    await client.send('DELETE', '/api/v1/tasks/$id?version=$version');
  }

  /// 状态转换。
  ///
  /// 三个独立端点而不是一个「改状态」接口：完成动作要写截止快照并
  /// 推算下一次重复，和排期一起提交会隐含顺序约定。开工还要查依赖图。
  Future<Task> complete(String id) async =>
      Task.fromJson((await client.send('POST', '/api/v1/tasks/$id/complete')).asMap);

  Future<Task> cancel(String id) async =>
      Task.fromJson((await client.send('POST', '/api/v1/tasks/$id/cancel')).asMap);

  Future<Task> reopen(String id) async =>
      Task.fromJson((await client.send('POST', '/api/v1/tasks/$id/reopen')).asMap);

  Future<Task> start(String id) async =>
      Task.fromJson((await client.send('POST', '/api/v1/tasks/$id/start')).asMap);

  /* --- 我的一天 ------------------------------------------------------- */

  Future<MyDay> myDay({String? date}) async =>
      MyDay.fromJson(await myDayRaw(date: date));

  /// 「我的一天」的原始响应。
  ///
  /// 单独暴露一份原始 map 是给离线缓存用的：缓存要存服务端原样的 JSON，
  /// 而不是从 [MyDay] 反向序列化。反向序列化要为 20 个字段手写
  /// toJson，漏一个的表现是「离线时该字段变成默认值」——最难查的一类
  /// bug，而且只在断网时才出现。
  Future<Map<String, dynamic>> myDayRaw({String? date}) async {
    final r = await client.send('GET', '/api/v1/my-day${_qs({if (date != null) 'date': date})}');
    return r.asMap;
  }

  Future<MyDay> myDayPick(String taskId, {String? date}) async {
    final r = await client.send('POST', '/api/v1/my-day/pick', body: {
      'taskId': taskId,
      if (date != null) 'date': date,
    });
    return MyDay.fromJson(r.asMap);
  }

  /// 手动加入今天。语义上就是 [myDayPick]，单独取名只是为了调用点读得顺。
  Future<MyDay> pickToday(String taskId) => myDayPick(taskId);

  /// 只压制当天，不删任务、不改状态。第二天仍在区间内会重新出现。
  Future<MyDay> myDayDismiss(String taskId, {String? date}) async {
    final r = await client.send('POST', '/api/v1/my-day/dismiss', body: {
      'taskId': taskId,
      if (date != null) 'date': date,
    });
    return MyDay.fromJson(r.asMap);
  }

  /// 移出手动加入今天的那一条。
  ///
  /// 服务端直接返回变更后的整份首页，直接解析它而不是再发一次 GET：
  /// 两次往返之间数据可能已经变了，而且离线时第一次成功、第二次白发。
  Future<MyDay> myDayRemove(String taskId) async {
    final r = await client.send('DELETE', '/api/v1/my-day/$taskId');
    return MyDay.fromJson(r.asMap);
  }

  Future<MyDay> carryOver({
    required String from,
    required String to,
    required List<String> taskIds,
  }) async {
    final r = await client.send('POST', '/api/v1/my-day/carry-over', body: {
      'from': from,
      'to': to,
      'taskIds': taskIds,
    });
    final map = r.asMap;
    return MyDay.fromJson((map['myDay'] as Map?)?.cast<String, dynamic>() ?? const {});
  }

  /* --- 日历 ----------------------------------------------------------- */

  Future<CalendarWindow> calendar({
    required String from,
    required String to,
    required String timeZone,
    String? projectId,
    bool includeSubprojects = false,
  }) async {
    final r = await client.send(
      'GET',
      '/api/v1/calendar${_qs({
        'from': from,
        'to': to,
        'timeZone': timeZone,
        if (projectId != null) 'projectId': projectId,
        if (includeSubprojects) 'includeSubprojects': 'true',
      })}',
    );
    return CalendarWindow.fromJson(r.asMap);
  }

  /// 日历窗口的原始响应。给离线缓存用。
  Future<Map<String, dynamic>> calendarRaw({
    required String from,
    required String to,
    required String timeZone,
    String? projectId,
    bool includeSubprojects = false,
  }) async {
    final r = await client.send(
      'GET',
      '/api/v1/calendar${_qs({
        'from': from,
        'to': to,
        'timeZone': timeZone,
        if (projectId != null) 'projectId': projectId,
        if (includeSubprojects) 'includeSubprojects': 'true',
      })}',
    );
    return r.asMap;
  }

  /* --- 统计 ----------------------------------------------------------- */

  Future<StatsSummary> statsSummary({required String from, required String to}) async {
    final r = await client.send('GET', '/api/v1/stats/summary${_qs({'from': from, 'to': to})}');
    return StatsSummary.fromJson(r.asMap);
  }

  Future<StatsTrend> statsTrend({
    required String from,
    required String to,
    String unit = 'day',
  }) async {
    final r = await client.send(
      'GET',
      '/api/v1/stats/trend${_qs({'from': from, 'to': to, 'unit': unit})}',
    );
    return StatsTrend.fromJson(r.asMap);
  }

  Future<StatsCompletion> statsCompletion({required String from, required String to}) async {
    final r = await client.send(
      'GET',
      '/api/v1/stats/completion${_qs({'from': from, 'to': to})}',
    );
    return StatsCompletion.fromJson(r.asMap);
  }

  /* --- 工时 ----------------------------------------------------------- */

  /// 登记一笔工时。
  ///
  /// 注意方向不对称：**请求里字段叫 `date`，响应里叫 `logDate`**。
  /// 这不是笔误，实测服务端就是如此（`date` 进、`logDate` 出）。
  /// 客户端必须按各自方向拼与读，把响应当请求用会静默丢掉日期。
  ///
  /// `date` 是本地日历日 `YYYY-MM-DD`，不是时间戳。传时间戳会让
  /// 「23:00 加班」在东八区落成前一天，日汇总错一天且没有报错。
  Future<WorkLog> addWorkLog(
    String taskId, {
    required String date,
    required int minutes,
    String? note,
  }) async {
    final r = await client.send('POST', '/api/v1/tasks/$taskId/work-logs', body: {
      'date': date,
      'minutes': minutes,
      if (note != null && note.isNotEmpty) 'note': note,
    });
    return WorkLog.fromJson(r.asMap);
  }

  /// 列出任务的工时与合计。
  ///
  /// 列表与合计同源返回：拆成两次请求会让数字在慢网下先出现再跳。
  /// 合计只含本任务，不含子任务（子任务工时由它自己的记录承载）。
  Future<({List<WorkLog> items, int totalMinutes})> workLogs(String taskId) async {
    final r = await client.send('GET', '/api/v1/tasks/$taskId/work-logs');
    final map = r.asMap;
    return (
      items: (map['items'] as List? ?? const [])
          .whereType<Map>()
          .map((e) => WorkLog.fromJson(e.cast<String, dynamic>()))
          .toList(),
      totalMinutes: (map['totalMinutes'] as num?)?.toInt() ?? 0,
    );
  }

  /// 修改一笔工时。
  ///
  /// `version` 在**请求体**里而不是查询参数（删除才用查询参数）。
  /// 只改给定字段：`note` 传空串表示清空，不传表示不改，两者必须区分，
  /// 所以这里用 nullable 参数而不是「空串等于没填」。
  Future<WorkLog> patchWorkLog(
    String id, {
    required int version,
    String? date,
    int? minutes,
    String? note,
  }) async {
    final r = await client.send('PATCH', '/api/v1/work-logs/$id', body: {
      'version': version,
      if (date != null) 'date': date,
      if (minutes != null) 'minutes': minutes,
      if (note != null) 'note': note,
    });
    return WorkLog.fromJson(r.asMap);
  }

  /// 删除一笔工时。
  ///
  /// 工时真删、不进回收站。`version` 走查询参数——DELETE 带正文
  /// 在部分代理与 fetch 实现里会被丢弃。
  Future<void> deleteWorkLog(String id, {required int version}) async {
    await client.send('DELETE', '/api/v1/work-logs/$id?version=$version');
  }

  /* --- 通知 ----------------------------------------------------------- */

  Future<({List<Map<String, dynamic>> items, int unread})> notifications() async {
    final r = await client.send('GET', '/api/v1/notifications');
    final map = r.asMap;
    return (
      items: (map['items'] as List? ?? const [])
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList(),
      unread: (map['unread'] as num?)?.toInt() ?? 0,
    );
  }

  Future<void> markAllRead() async {
    await client.send('POST', '/api/v1/notifications/read-all');
  }

  /// 标一条为已读。返回（该条通知，未读总数）。
  ///
  /// 后端是幂等的：重复标已读不报错也不改时间戳，所以这里不需要
  /// 「只在未读时才发」的前置判断。返回未读数是为了让红点与服务端同源，
  /// 本地自己减一会和列表对不上。
  Future<(Map<String, dynamic>, int)> markNotificationRead(String id) async {
    final r = await client.send('POST', '/api/v1/notifications/$id/read');
    final map = r.asMap;
    return (
      (map['item'] as Map?)?.cast<String, dynamic>() ?? const <String, dynamic>{},
      (map['unread'] as num?)?.toInt() ?? 0,
    );
  }

  /* --- 甘特图 --------------------------------------------------------- */

  /// 甘特窗口。窗口左闭右开 `[from, to)`。
  ///
  /// 不分页：一个屏幕能显示的任务有限，翻页会让「整个项目的全貌」失去意义。
  Future<GanttWindow> gantt({
    required String projectId,
    required String from,
    required String to,
    required String timeZone,
    bool includeSubprojects = false,
  }) async {
    final r = await client.send(
      'GET',
      '/api/v1/gantt${_qs({
        'projectId': projectId,
        'from': from,
        'to': to,
        'timeZone': timeZone,
        if (includeSubprojects) 'includeSubprojects': 'true',
      })}',
    );
    return GanttWindow.fromJson(r.asMap);
  }

  Future<Map<String, dynamic>> ganttRaw({
    required String projectId,
    required String from,
    required String to,
    required String timeZone,
    bool includeSubprojects = false,
  }) async {
    final r = await client.send(
      'GET',
      '/api/v1/gantt${_qs({
        'projectId': projectId,
        'from': from,
        'to': to,
        'timeZone': timeZone,
        if (includeSubprojects) 'includeSubprojects': 'true',
      })}',
    );
    return r.asMap;
  }

  /* --- 依赖与冲突 ----------------------------------------------------- */

  /// 查询任务两侧的依赖。
  Future<TaskDependencies> dependencies(String taskId) async {
    final r = await client.send('GET', '/api/v1/tasks/$taskId/dependencies');
    return TaskDependencies.fromJson(r.asMap);
  }

  /// 建立依赖：前置完成 → 后续开始。
  ///
  /// 只传 `predecessorId`，后续默认是路径任务。这样在任务 B 的详情页里
  /// 挑前置时不必重复 B 的编号。
  ///
  /// 自指、重复边、成环都会被服务端拒绝（400 / 409）。成环会让整条链
  /// 永远无法开工，必须在这里挡住。
  Future<void> addDependency({
    required String taskId,
    required String predecessorId,
  }) async {
    await client.send('POST', '/api/v1/tasks/$taskId/dependencies', body: {
      'predecessorId': predecessorId,
    });
  }

  /// 删除依赖。前置放查询参数（一条边有两个端点，路径只能承载一个）。
  /// 删除不存在的边是幂等的，同样返回 204。
  Future<void> removeDependency({
    required String taskId,
    required String predecessorId,
  }) async {
    await client.send(
      'DELETE',
      '/api/v1/tasks/$taskId/dependencies${_qs({'predecessorId': predecessorId})}',
    );
  }

  /// 排期冲突检查。
  Future<ConflictResult> conflicts(String taskId) async {
    final r = await client.send('GET', '/api/v1/tasks/$taskId/conflicts');
    return ConflictResult.fromJson(r.asMap);
  }

  /* --- 重复任务 ------------------------------------------------------- */

  /// 列出重复系列。可按资源过滤。
  Future<List<RecurrenceSeries>> recurrenceSeries({
    String? resourceType,
    String? resourceId,
  }) async {
    final r = await client.send(
      'GET',
      '/api/v1/recurrence-series${_qs({
        if (resourceType != null && resourceType.isNotEmpty) 'resourceType': resourceType,
        if (resourceId != null && resourceId.isNotEmpty) 'resourceId': resourceId,
      })}',
    );
    return (r.asMap['items'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => RecurrenceSeries.fromJson(e.cast<String, dynamic>()))
        .toList();
  }

  /// 为任务建立重复系列。
  ///
  /// `rule` 传 map（请求与响应同形，读出来改一个字段再写回不用转换）。
  /// `allDay` 必须显式传：光看规则推不出实例该用「周三一整天」还是
  /// 「周三 09:00」，而精度决定生成的计划值是日期还是时刻。
  Future<RecurrenceSeries> createRecurrence({
    required String taskId,
    required Map<String, dynamic> rule,
    required String anchorAt,
    required String timeZone,
    String? projectId,
    bool? allDay,
  }) async {
    final r = await client.send('POST', '/api/v1/recurrence-series', body: {
      'resourceType': 'task',
      'resourceId': taskId,
      if (projectId != null && projectId.isNotEmpty) 'projectId': projectId,
      'rule': rule,
      'timeZone': timeZone,
      'anchorAt': anchorAt,
      if (allDay != null) 'allDay': allDay,
    });
    return RecurrenceSeries.fromJson(r.asMap);
  }

  /// 预览将要发生的时刻，不落库。
  ///
  /// 返回 `completionBased` 为真时 `occurrences` 必然为空——完成后重复
  /// 没有未来。界面要提示「完成后自动生成下一次」，而不是画一条空时间轴：
  /// 空数组本身会被误读成「没有安排」。
  Future<({List<RecurrenceOccurrence> occurrences, bool completionBased})> previewRecurrence({
    required Map<String, dynamic> rule,
    required String anchorAt,
    required String timeZone,
    required bool allDay,
    String? from,
    String? to,
    int limit = 20,
  }) async {
    final r = await client.send('POST', '/api/v1/recurrence-series/preview', body: {
      'rule': rule,
      'anchorAt': anchorAt,
      'timeZone': timeZone,
      // 从库里读出的系列必须显式传 allDay：anchorAt 在库里一律是 RFC 3339，
      // 靠格式推断会把日期精度的系列判成分钟精度。
      'allDay': allDay,
      if (from != null) 'from': from,
      if (to != null) 'to': to,
      'limit': limit,
    });
    final map = r.asMap;
    return (
      occurrences: (map['occurrences'] as List? ?? const [])
          .whereType<Map>()
          .map((e) => RecurrenceOccurrence.fromJson(e.cast<String, dynamic>()))
          .toList(),
      completionBased: map['completionBased'] == true,
    );
  }

  Future<List<RecurrenceOccurrence>> occurrences(String seriesId) async {
    final r = await client.send('GET', '/api/v1/recurrence-series/$seriesId/occurrences');
    return (r.asMap['items'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => RecurrenceOccurrence.fromJson(e.cast<String, dynamic>()))
        .toList();
  }

  Future<RecurrenceSeries> pauseRecurrence(String id) async {
    final r = await client.send('POST', '/api/v1/recurrence-series/$id/pause');
    return RecurrenceSeries.fromJson(r.asMap);
  }

  Future<RecurrenceSeries> resumeRecurrence(String id) async {
    final r = await client.send('POST', '/api/v1/recurrence-series/$id/resume');
    return RecurrenceSeries.fromJson(r.asMap);
  }

  // 注意：**服务端没有「删除系列」端点**（只有 GET / pause / resume）。
  //
  // 实测 DELETE /recurrence-series/{id} 返回 405，后端路由表里也确实只有
  // 六个（list / create / preview / get / pause / resume）。
  // 所以「取消重复」目前只能用暂停代替——界面上不提供删除，避免做出
  // 一个点了必然失败的按钮。这属于服务端能力缺口，已记入开发文档台账。

  /* --- 提醒 ----------------------------------------------------------- */

  /// 列出任务的提醒规则。
  ///
  /// 每条都带 `fire`：`nextFireAt` 有值表示会响，`skipReason` 非空表示
  /// **有规则但不会响**。后者必须让用户看见，否则设了提醒收不到也查不出原因。
  Future<List<Reminder>> reminders(String taskId) async {
    final r = await client.send('GET', '/api/v1/tasks/$taskId/reminders');
    return (r.asMap['items'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Reminder.fromJson(e.cast<String, dynamic>()))
        .toList();
  }

  /// 新建提醒。
  Future<Reminder> createReminder(
    String taskId, {
    required TriggerKind triggerKind,
    required List<String> channels,
    int? offsetMinutes,
    String? atLocal,
    bool enabled = true,
  }) async {
    final r = await client.send('POST', '/api/v1/tasks/$taskId/reminders', body: {
      'triggerKind': triggerKind.wire,
      'channels': channels,
      if (offsetMinutes != null) 'offsetMinutes': offsetMinutes,
      if (atLocal != null && atLocal.isNotEmpty) 'atLocal': atLocal,
      'enabled': enabled,
    });
    return Reminder.fromJson(r.asMap);
  }

  /// 修改提醒。
  ///
  /// **完整替换语义**：`triggerKind` 与 `channels` 必须给全。这几项互相
  /// 约束（切到 `at_time` 时 `offsetMinutes` 会被清掉），部分更新会造出
  /// 「用户以为保留了旧提前量、实际已被清空」的状态。
  Future<Reminder> patchReminder(
    String id, {
    required TriggerKind triggerKind,
    required List<String> channels,
    required int version,
    int? offsetMinutes,
    String? atLocal,
    bool enabled = true,
  }) async {
    final r = await client.send('PATCH', '/api/v1/reminders/$id', body: {
      'triggerKind': triggerKind.wire,
      'channels': channels,
      'version': version,
      'enabled': enabled,
      if (offsetMinutes != null) 'offsetMinutes': offsetMinutes,
      if (atLocal != null && atLocal.isNotEmpty) 'atLocal': atLocal,
    });
    return Reminder.fromJson(r.asMap);
  }

  /// 删除提醒。`version` 走查询参数（与工时的删除一致：
  /// DELETE 带正文在部分代理与 fetch 实现里会被丢弃）。
  Future<void> deleteReminder(String id, {required int version}) async {
    await client.send('DELETE', '/api/v1/reminders/$id?version=$version');
  }

  /// 临时延后一条提醒到 [until]（UTC）。`until` 为 null 表示取消延后。
  ///
  /// 这个动作不改规则本身、不动 `version`：两台设备先后点延后不该冲突。
  Future<Reminder> snoozeReminder(String id, {DateTime? until}) async {
    final r = await client.send('POST', '/api/v1/reminders/$id/snooze', body: {
      'until': until == null
          ? ''
          : until.toUtc().toIso8601String().replaceFirst(RegExp(r'\.\d+'), ''),
    });
    return Reminder.fromJson(r.asMap);
  }

  /// 某任务的提醒发送历史，最近的在前面。
  Future<List<ReminderJob>> reminderJobs(String taskId, {int limit = 30}) async {
    final r = await client.send(
      'GET',
      '/api/v1/tasks/$taskId/reminder-jobs?limit=$limit',
    );
    return (r.asMap['items'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => ReminderJob.fromJson(e.cast<String, dynamic>()))
        .toList();
  }

  /* --- 回收站 --------------------------------------------------------- */

  /// 列出回收站。
  ///
  /// 与任务列表是两个端点而不是 `includeDeleted` 开关：两者可见范围、
  /// 排序语义都不同，混在一起迟早出现「某处忘了排除已删除」。
  Future<({List<TrashedTask> items, int total, String? nextCursor})> trash({
    String? projectId,
    String? search,
    int limit = 50,
    String? cursor,
  }) async {
    final r = await client.send(
      'GET',
      '/api/v1/trash${_qs({
        if (projectId != null && projectId.isNotEmpty) 'projectId': projectId,
        if (search != null && search.isNotEmpty) 'search': search,
        'limit': '$limit',
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      })}',
    );
    final map = r.asMap;
    return (
      items: (map['items'] as List? ?? const [])
          .whereType<Map>()
          .map((e) => TrashedTask.fromJson(e.cast<String, dynamic>()))
          .toList(),
      total: (map['total'] as num?)?.toInt() ?? 0,
      nextCursor: map['nextCursor'] as String?,
    );
  }

  /// 从回收站恢复。
  ///
  /// **不传 version**：对象处于已删除状态，前端手上那份的版本号已经
  /// 因为删除动作递增过，再要求回传只会制造无意义的 409。
  Future<Task> restoreTrashed(String id) async {
    final r = await client.send('POST', '/api/v1/trash/$id/restore');
    return Task.fromJson(r.asMap);
  }

  /// 彻底删除单条。不可撤销，子任务在同一事务内一并删除。
  Future<void> purgeTrashed(String id) async {
    await client.send('DELETE', '/api/v1/trash/$id');
  }

  /// 清空回收站（一批）。返回本次实际删除条数，0 表示已清空。
  ///
  /// 服务端一次只清一批，所以界面要循环调用直到返回 0，
  /// 否则用户点一次「清空」看起来只删掉了一部分。
  Future<int> purgeAllTrash({String? projectId}) async {
    final r = await client.send(
      'DELETE',
      '/api/v1/trash${_qs({if (projectId != null && projectId.isNotEmpty) 'projectId': projectId})}',
    );
    return (r.asMap['purged'] as num?)?.toInt() ?? 0;
  }

  /* --- 附件 ----------------------------------------------------------- */

  /// 列出任务附件。任务不存在会 404（而不是空列表）——这个区别有意义：
  /// 「没有附件」与「任务没了」要能分开。
  Future<List<Attachment>> attachments(String taskId) async {
    final r = await client.send('GET', '/api/v1/tasks/$taskId/attachments');
    final map = r.asMap;
    return (map['items'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Attachment.fromJson(e.cast<String, dynamic>()))
        .toList();
  }

  /// 上传一个附件。
  ///
  /// 单文件上传时响应体是附件对象，多文件时是 `{items: [...]}`。
  /// 这里只传一个文件，仍然两种形状都兼容——后端的形状取决于
  /// 请求里有几个 `file` 字段，客户端不该假设它一定是单对象。
  Future<Attachment> uploadAttachment(
    String taskId, {
    required String filename,
    required List<int> bytes,
  }) async {
    final r = await client.sendMultipart(
      'POST',
      '/api/v1/tasks/$taskId/attachments',
      files: [(field: 'file', filename: filename, bytes: bytes)],
    );
    final map = r.asMap;
    final items = map['items'];
    if (items is List && items.isNotEmpty) {
      return Attachment.fromJson((items.first as Map).cast<String, dynamic>());
    }
    return Attachment.fromJson(map);
  }

  /// 移除附件。
  ///
  /// 正文仍用 `attachment://<id>` 引用它时，不带 force 会返回 409，
  /// `fields.references` 给出引用处数。这里把这个数字透出去，
  /// 让界面能问一句「正文里还有 3 处引用，仍要删除吗」，
  /// 而不是笼统地报「冲突」。
  Future<void> deleteAttachment(String id, {bool force = false}) async {
    await client.send('DELETE', '/api/v1/attachments/$id${force ? '?force=1' : ''}');
  }

  /// 下载附件原始字节。
  Future<List<int>> downloadAttachment(String id) async {
    final r = await client.send('GET', '/api/v1/attachments/$id', raw: true);
    return r.bytes ?? const [];
  }

  /// 下载预览产物（Office 文件是转换后的 PDF，图片等是原文件）。
  ///
  /// 与 [downloadAttachment] 分开是因为两者端点不同、失败语义也不同：
  /// 预览在格式不支持时返回 415，原件下载不会。
  Future<List<int>> downloadPreview(String id) async {
    final r = await client.send(
      'GET',
      '/api/v1/attachments/$id/preview',
      raw: true,
    );
    return r.bytes ?? const [];
  }

  /// 把相对路径（`/api/v1/attachments/xxx`）拼成可直接请求的绝对地址。
  ///
  /// 后端刻意返回相对路径，这样实例挂在反代子路径下也能工作。
  /// 拼装放在这一层，界面不需要知道 baseUrl。
  String absoluteUrl(String path) {
    if (path.startsWith('http://') || path.startsWith('https://')) return path;
    final base = client.baseUrl;
    return path.startsWith('/') ? '$base$path' : '$base/$path';
  }

  String _qs(Map<String, String> params) {
    if (params.isEmpty) return '';
    final encoded = params.entries
        .map((e) => '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}')
        .join('&');
    return '?$encoded';
  }
}
