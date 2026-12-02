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

  Future<List<Project>> projects() async {
    final r = await client.send('GET', '/api/v1/projects');
    return (r.asMap['items'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Project.fromJson(e.cast<String, dynamic>()))
        .toList();
  }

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
    return TaskListPage.fromJson(r.asMap);
  }

  Future<Task> task(String id) async {
    final r = await client.send('GET', '/api/v1/tasks/$id');
    return Task.fromJson(r.asMap);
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

  Future<MyDay> myDay({String? date}) async {
    final r = await client.send('GET', '/api/v1/my-day${_qs({if (date != null) 'date': date})}');
    return MyDay.fromJson(r.asMap);
  }

  Future<MyDay> myDayPick(String taskId, {String? date}) async {
    final r = await client.send('POST', '/api/v1/my-day/pick', body: {
      'taskId': taskId,
      if (date != null) 'date': date,
    });
    return MyDay.fromJson(r.asMap);
  }

  /// 只压制当天，不删任务、不改状态。第二天仍在区间内会重新出现。
  Future<MyDay> myDayDismiss(String taskId, {String? date}) async {
    final r = await client.send('POST', '/api/v1/my-day/dismiss', body: {
      'taskId': taskId,
      if (date != null) 'date': date,
    });
    return MyDay.fromJson(r.asMap);
  }

  Future<MyDay> myDayRemove(String taskId) async {
    await client.send('DELETE', '/api/v1/my-day/$taskId');
    return myDay();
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

  Future<void> addWorkLog(String taskId, {required String date, required int minutes, String? note}) async {
    await client.send('POST', '/api/v1/tasks/$taskId/work-logs', body: {
      'date': date,
      'minutes': minutes,
      if (note != null && note.isNotEmpty) 'note': note,
    });
  }

  Future<({List<Map<String, dynamic>> items, int totalMinutes})> workLogs(String taskId) async {
    final r = await client.send('GET', '/api/v1/tasks/$taskId/work-logs');
    final map = r.asMap;
    return (
      items: (map['items'] as List? ?? const [])
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList(),
      totalMinutes: (map['totalMinutes'] as num?)?.toInt() ?? 0,
    );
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

  String _qs(Map<String, String> params) {
    if (params.isEmpty) return '';
    final encoded = params.entries
        .map((e) => '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}')
        .join('&');
    return '?$encoded';
  }
}
