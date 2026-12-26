import 'dart:async';

import 'package:flutter/material.dart';

import 'client_version.dart';
import '../data/api.dart';
import '../data/api_client.dart';
import '../data/cache_db.dart';
import '../data/local_store.dart';
import '../data/models.dart';
import '../data/update_check.dart';
import '../platform/calendar_sync.dart';
import '../platform/device_calendar.dart';
import '../platform/notification_service.dart';
import '../platform/startup_manager.dart';
import '../platform/tray_manager.dart';

/// 会话状态机。
///
/// 状态不是「登录 / 未登录」两态，因为客户端还有一步「先填服务地址」。
/// 三态各有独立的界面：
///   - [SessionStage.connecting] 还没有可用实例，走连接页
///   - [SessionStage.signedOut]  实例已知但没登录，走登录页
///   - [SessionStage.ready]      有会话，走主界面
enum SessionStage { connecting, signedOut, ready }

/// 本应用在系统日历里使用的日历名。
///
/// 带账号与主机名，两个账号在同一个实例上同步时不会写进同一个日历。
/// 刻意只用 host 不带端口：同一实例换了端口仍指向同一份数据，换端口
/// 不该在系统日历里多出一个日历。任一项缺失时返回 null——名字不完整
/// 就宁可不建，也不要写出一个会跟别的账号撞车的日历。
String? calendarNameFor({required String? baseUrl, required String? username}) {
  if (baseUrl == null || baseUrl.isEmpty) return null;
  if (username == null || username.isEmpty) return null;
  final host = Uri.tryParse(baseUrl)?.host;
  if (host == null || host.isEmpty) return null;
  return '待办 · $host · $username';
}

/// 应用级状态。
///
/// 用 [ChangeNotifier] 而不是引状态管理框架：这里的状态边界很清楚
/// （一个实例、一个账号、一批缓存），框架带来的抽象在这个规模上
/// 只会让人多翻一层文件才能回答「这个值是谁改的」。
class AppState extends ChangeNotifier {
  AppState({
    LocalStore? store,
    CacheDb? cache,
    NotificationService? notifications,
    DeviceCalendar? calendar,
    StartupManager? startup,
    TrayManager? tray,
    ApiClient Function(String baseUrl)? createClient,
    UpdateChecker? updateChecker,
  })  : _store = store ?? LocalStore(),
        _cache = cache,
        _createClient = createClient ?? ((url) => ApiClient(baseUrl: url)),
        notifications = notifications ?? NotificationService(),
        calendar = calendar ?? PlatformCalendar(),
        startup = startup ?? PlatformStartup(),
        tray = tray ?? PlatformTray(),
        updateChecker = updateChecker ?? UpdateChecker();

  /// 本机定时通知。同步成功后据此重排未来的提醒。
  final NotificationService notifications;

  /// 系统日历。仅在用户主动开启后写入。
  final DeviceCalendar calendar;

  /// 开机自启动（目前仅 Windows）。状态以系统为准，不落盘。
  final StartupManager startup;

  /// 系统托盘与「关闭窗口时隐藏到托盘」（目前仅 Windows）。
  final TrayManager tray;

  /// 检查客户端自身的新版本。测试里可注入假客户端。
  final UpdateChecker updateChecker;

  final LocalStore _store;
  final ApiClient Function(String baseUrl) _createClient;

  /// 离线缓存。可能为 null（库打不开时），所有调用都要容错——
  /// 缓存不可用只是退化为纯在线，不该让应用起不来。
  CacheDb? _cache;

  /// 当前缓存分区：`实例地址|账号`。
  ///
  /// 文档第 4 节要求按「归一化地址与账号」隔离。未登录时为 null，
  /// 此时不读写缓存——避免把上一个账号的数据串给下一个。
  String? _cacheScope;

  String? get cacheScope => _cacheScope;

  /// 本机偏好存储。计时起点这类「属于这台设备、不属于服务端」的状态放这里。
  LocalStore get store => _store;

  /// 最近一次读缓存的时间，界面据此显示「离线，数据截止到几点」。
  DateTime? _lastSyncedAt;
  DateTime? get lastSyncedAt => _lastSyncedAt;

  /// 冷启动时是否因为连不上服务而直接进入离线模式。
  ///
  /// 与 [showingCache] 分开：后者是「这次读的是缓存」，
  /// 前者是「启动时就知道连不上」。设置页据此提示「当前为离线启动」。
  bool _offlineAtBoot = false;
  bool get offlineAtBoot => _offlineAtBoot;

  /// 当前是否处于「读到的是缓存」状态。
  bool _showingCache = false;
  bool get showingCache => _showingCache;

  /// 打开缓存库。失败时静默降级为纯在线。
  Future<void> initCache() async {
    if (_cache != null) return;
    try {
      _cache = await CacheDb.open();
      // 顺手清掉一个月前的条目：用户可能连过很多实例，那些 scope
      // 永远等不到 clearScope。
      await _cache!.pruneOlderThan(const Duration(days: 30));
    } catch (_) {
      _cache = null;
    }
  }

  /// 读数据，带缓存回退。
  ///
  /// `fetch` 同时返回「解析好的模型」与「要存进缓存的快照」。
  /// 两件事分开返回是有意的：快照应当是**服务端原始响应**，
  /// 而不是从模型反向序列化——后者要为每个模型手写 toJson，
  /// 漏一个字段的表现是「断网时该字段静默变成默认值」。
  ///
  /// 语义刻意定成这样：
  ///   - 联网成功 → 写缓存、清「离线」标记、返回新数据；
  ///   - 联网失败且缓存里有 → 返回缓存并置「离线」标记，**不抛异常**；
  ///   - 联网失败且缓存里没有 → 原样抛出，让界面显示真实原因。
  ///
  /// 第三条很重要：不能把「没缓存」伪装成「空列表」，否则用户会以为
  /// 数据被删了。文档第 6 节要求「对未缓存的内容显示原因」。
  ///
  /// `401` 一律直接抛出，不读缓存：会话失效时必须走重新登录，
  /// 拿旧缓存顶上去会让用户以为自己还在登录状态。
  Future<T> cached<T>({
    required String key,
    required Future<({T value, Object snapshot})> Function() fetch,
    required T Function(Object? json) decode,
  }) async {
    final cache = _cache;
    final scope = _cacheScope;

    try {
      final fresh = await fetch();
      if (cache != null && scope != null) {
        try {
          await cache.put(scope, key, fresh.snapshot);
        } catch (_) {
          // 写缓存失败不影响这次读取。
        }
      }
      _showingCache = false;
      _lastSyncedAt = DateTime.now();
      return fresh.value;
    } on ApiException catch (e) {
      if (e.isUnauthorized) rethrow;
      final hit = await _readCache(cache, scope, key, decode);
      if (hit != null) {
        _showingCache = true;
        _lastSyncedAt = hit.syncedAt;
        return hit.data;
      }
      rethrow;
    } catch (_) {
      final hit = await _readCache(cache, scope, key, decode);
      if (hit != null) {
        _showingCache = true;
        _lastSyncedAt = hit.syncedAt;
        return hit.data;
      }
      rethrow;
    }
  }

  /// 读缓存并解码。解码由调用方提供——Dart 不能按类型参数运行时分派，
  /// 所以不能在这里「猜」该怎么把 JSON 变回 T。
  Future<({T data, DateTime? syncedAt})?> _readCache<T>(
    CacheDb? cache,
    String? scope,
    String key,
    T Function(Object? json) decode,
  ) async {
    if (cache == null || scope == null) return null;
    try {
      final hit = await cache.getWithTime(scope, key);
      if (hit.data == null) return null;
      return (data: decode(hit.data), syncedAt: hit.syncedAt);
    } catch (_) {
      // 解码失败说明缓存结构与当前模型不兼容（改过字段）。
      // 当未命中处理，下次联网会覆盖掉。
      return null;
    }
  }

  SessionStage _stage = SessionStage.connecting;
  SessionStage get stage => _stage;

  BaseUrl? _baseUrl;
  BaseUrl? get baseUrl => _baseUrl;

  ApiClient? _apiClient;
  Api? _api;
  Api get api {
    final a = _api;
    if (a == null) {
      throw StateError('尚未连接实例，不能调用接口');
    }
    return a;
  }

  bool get hasApi => _api != null;

  InstanceMeta? _meta;
  InstanceMeta? get meta => _meta;

  SetupState? _setup;
  SetupState? get setup => _setup;

  Account? _account;
  Account? get account => _account;
  String? get username => _account?.username;

  /// 时区。所有日期展示与构造都读它，避免各处自己取系统时区。
  String get timeZone => _account?.preferences.timeZone ?? _meta?.timeZone ?? 'Asia/Shanghai';

  ThemeMode _themeMode = ThemeMode.system;
  ThemeMode get themeMode => _themeMode;

  /// 实例是否可用（能连上且 API 版本认得）。
  bool _reachable = false;
  bool get reachable => _reachable;

  /// 客户端自身的版本号，例如 `v0.0.1` 或预发布 `v0.0.2-pre.7`。
  ///
  /// 来自安装包（Android versionName / Windows exe ProductVersion），
  /// 由构建时的 `--build-name` 决定；正式版与发布 tag 一致。
  /// 读不到时为 null，界面整块省略而不是显示占位符。
  String? _clientVersion;
  String? get clientVersion => _clientVersion;

  @visibleForTesting
  void debugSetClientVersion(String? version) {
    _clientVersion = version;
  }

  /* --- 检查更新 ------------------------------------------------------- */

  /// GitHub 加速源前缀（如 `https://gh-proxy.com/`）。空串表示直连官方。
  String _updateMirror = '';
  String get updateMirror => _updateMirror;

  UpdateInfo? _updateInfo;
  UpdateInfo? get updateInfo => _updateInfo;

  bool _updateChecking = false;
  bool get updateChecking => _updateChecking;

  /// 确认更新检查用的加速源；加载偏好时调用，改设置后也调用。
  Future<void> loadUpdateMirror() async {
    try {
      _updateMirror = await _store.readUpdateMirror();
    } catch (_) {
      _updateMirror = '';
    }
    updateChecker.mirror = _updateMirror;
  }

  /// 保存新的加速源（空串表示直连）。输入不合法返回 false。
  ///
  /// 归一化（补协议、去尾斜杠、统一结尾 `/`）在 [normalizeMirror] 里；
  /// 保存后清掉上一次检查结果，让用户重新查一次。
  Future<bool> setUpdateMirror(String input) async {
    final normalized = normalizeMirror(input);
    if (normalized == null) return false;
    _updateMirror = normalized;
    updateChecker.mirror = normalized;
    _updateInfo = null;
    try {
      await _store.saveUpdateMirror(normalized);
    } catch (_) {
      // 落盘失败不改内存值：下次启动会回到旧值，与界面「已保存」不符，
      // 但这条路径极少见；至少本次会话内查的是新地址。
    }
    notifyListeners();
    return true;
  }

  /// 检查是否有新版本。失败折叠成 unavailable，不抛异常。
  ///
  /// [force] 为 true 时忽略结果缓存（面板里的「重新检查」）。
  Future<UpdateInfo> checkForUpdate({bool force = false}) async {
    if (_updateChecking) return _updateInfo ?? _emptyUpdate();
    _updateChecking = true;
    notifyListeners();
    try {
      final info = await updateChecker.check(_clientVersion, force: force);
      _updateInfo = info;
      return info;
    } finally {
      _updateChecking = false;
      notifyListeners();
    }
  }

  UpdateInfo _emptyUpdate() => UpdateInfo(
        status: UpdateStatus.unavailable,
        current: _clientVersion ?? '',
      );

  /* --- 开机自启动 ------------------------------------------------------ */

  StartupStatus? _startupStatus;
  StartupStatus? get startupStatus => _startupStatus;

  bool _startupBusy = false;
  bool get startupBusy => _startupBusy;

  /// 从系统读一次当前状态。只在设置页可见且平台支持时调用。
  Future<void> loadStartupStatus() async {
    if (!startup.supported) {
      _startupStatus = StartupStatus.unsupported;
      notifyListeners();
      return;
    }
    _startupStatus = await startup.getStatus();
    notifyListeners();
  }

  /// 请求开启 / 关闭开机自启动。返回操作后的真实状态。
  ///
  /// 不落盘本地偏好：状态在系统里（MSIX 的 StartupTask 或 Run 注册表项），
  /// 以系统回报为准；用户也可能在任务管理器里改过。
  Future<StartupStatus> setStartupEnabled(bool enabled) async {
    if (!startup.supported) {
      _startupStatus = StartupStatus.unsupported;
      notifyListeners();
      return StartupStatus.unsupported;
    }
    if (_startupBusy) return _startupStatus ?? StartupStatus.unavailable;
    _startupBusy = true;
    notifyListeners();
    try {
      final status = await startup.setEnabled(enabled);
      _startupStatus = status;
      return status;
    } finally {
      _startupBusy = false;
      notifyListeners();
    }
  }

  /* --- 关闭窗口时隐藏到托盘 ---------------------------------------------- */

  /// 关闭窗口时是否隐藏到托盘。默认 true（托盘常驻，关闭不退出）。
  /// 与开机自启动不同，这是本机偏好：落盘在 SharedPreferences。
  bool _closeToTray = true;
  bool get closeToTray => _closeToTray;

  /// 读本机偏好并通知原生侧。启动时调一次，保证托盘行为与设置一致。
  Future<void> loadTrayPreference() async {
    try {
      _closeToTray = await _store.readCloseToTray();
    } catch (_) {
      _closeToTray = true;
    }
    await tray.setCloseToTray(_closeToTray);
  }

  /// 修改「关闭窗口时隐藏到托盘」并落盘。界面立即切换，不等原生回复。
  Future<void> setCloseToTray(bool enabled) async {
    _closeToTray = enabled;
    notifyListeners();
    try {
      await _store.saveCloseToTray(enabled);
    } catch (_) {
      // 落盘失败时本次会话内仍按新值生效，下次启动回到旧值。
    }
    await tray.setCloseToTray(enabled);
  }

  String? _lastError;
  String? get lastError => _lastError;

  bool _busy = false;
  bool get busy => _busy;

  /// 数据版本号。任何写操作后自增，各页面据此决定要不要重取。
  ///
  /// 不用细粒度缓存失效：一次完成操作会同时影响项目计数、我的一天、
  /// 统计三处，逐个维护依赖关系只会变成「某个角落显示旧数据」。
  int _revision = 0;
  int get revision => _revision;

  Future<void>? _reminderSync;
  bool _reminderSyncRequested = false;
  bool _clearPendingReminders = false;
  int _reminderSession = 0;
  bool _disposed = false;

  int _scheduledCount = 0;
  int get scheduledCount => _scheduledCount;
  bool _reminderSyncFailed = false;
  bool get reminderSyncFailed => _reminderSyncFailed;

  /// 串行更新；一轮同步期间的修改合并到下一轮，避免较旧的结果覆盖新安排。
  Future<void> syncReminders() {
    if (_disposed) return Future.value();
    _reminderSyncRequested = true;
    return _reminderSync ??= _drainReminderSync();
  }

  Future<void> _drainReminderSync() async {
    try {
      while (_reminderSyncRequested && !_disposed) {
        _reminderSyncRequested = false;
        await _syncRemindersOnce();
      }
    } finally {
      _reminderSync = null;
    }
  }

  Future<void> _syncRemindersOnce() async {
    final api = _api;
    final session = _reminderSession;
    bool isCurrent() => !_disposed && session == _reminderSession && identical(api, _api);
    final previous = (notifications.available, notifications.granted,
        notifications.androidChannelBlocked, notifications.exactAlarmAllowed,
        _scheduledCount, _reminderSyncFailed);
    try {
      await notifications.refreshPermissions();
      if (!isCurrent() || !notifications.available) return;
      if (_clearPendingReminders) {
        _clearPendingReminders = false;
        try {
          await notifications.cancelAll();
        } catch (_) {
          _clearPendingReminders = true;
          rethrow;
        }
      }
      if (!isCurrent() || api == null || _stage != SessionStage.ready) return;
      if (!notifications.granted) {
        _scheduledCount = 0;
        _reminderSyncFailed = false;
        return;
      }

      final pending = await notifications.pendingIds();
      if (!isCurrent()) return;
      _scheduledCount = pending.length;
      final now = DateTime.now();
      final horizon = now.add(const Duration(days: 30));
      final desired = <int, ({Task task, Reminder rule, DateTime at})>{};
      final cursors = <String>{};
      String? cursor;
      do {
        final page = await api.tasks(
          status: const [TaskStatus.notStarted, TaskStatus.inProgress],
          cursor: cursor,
        );
        if (!isCurrent()) return;
        // 不按任务排期过滤：未排期的任务也可以有绝对时间提醒。
        const batchSize = 4;
        for (var i = 0; i < page.items.length; i += batchSize) {
          final batch = page.items.skip(i).take(batchSize);
          final lists = await Future.wait(batch.map((task) async {
            try {
              return (task: task, rules: await api.reminders(task.id));
            } on ApiException catch (e) {
              if (e.code != 'task.not_found') rethrow;
              // 列出以后才被删除的任务明确没有待排提醒。
              return (task: task, rules: const <Reminder>[]);
            }
          }));
          if (!isCurrent()) return;
          for (final item in lists) {
            for (final rule in item.rules) {
              final at = rule.nextFireAt;
              // 临时延后的规则服务端不会排作业，本机也不能照 nextFireAt 响：
              // 否则「延后到明天」之后手机本机通知仍按原时刻弹出。
              if (!rule.enabled || rule.isSnoozed || !rule.willFire || at == null ||
                  !at.isAfter(now) || at.isAfter(horizon)) {
                continue;
              }
              final id = NotificationService.notificationId(item.task.id, rule.id);
              desired[id] = (task: item.task, rule: rule, at: at);
            }
          }
        }
        cursor = page.nextCursor;
        if (cursor == '') cursor = null;
        if (cursor != null && !cursors.add(cursor)) {
          throw StateError('提醒同步遇到重复的任务分页游标');
        }
      } while (cursor != null);

      // 只有完整读取成功后才移除过期的安排，避免断网或只读到一页就丢提醒。
      if (_reminderSyncRequested) return;
      final applyAt = DateTime.now();
      final candidates = desired.entries.where((e) => e.value.at.isAfter(applyAt)).toList()
        ..sort((a, b) => a.value.at.compareTo(b.value.at));
      final limit = notifications.pendingLimit;
      final selected = limit == null ? candidates : candidates.take(limit).toList();
      final selectedIds = {for (final entry in selected) entry.key};
      for (final id in pending.difference(selectedIds)) {
        if (!isCurrent() || _reminderSyncRequested) return;
        await notifications.cancel(id);
      }
      final failedIds = <int>{};
      for (final entry in selected) {
        if (!isCurrent() || _reminderSyncRequested) return;
        final item = entry.value;
        if (!await notifications.schedule(
          id: entry.key,
          title: item.task.title,
          body: _reminderBody(item.rule),
          fireAt: item.at,
          payload: item.task.id,
        )) {
          failedIds.add(entry.key);
        }
      }
      if (!isCurrent()) return;
      final actual = await notifications.pendingIds();
      if (!isCurrent()) return;
      _scheduledCount = actual.length;
      final checkedAt = DateTime.now();
      _reminderSyncFailed = selected.any((entry) =>
          entry.value.at.isAfter(checkedAt) &&
          (failedIds.contains(entry.key) || !actual.contains(entry.key)));
    } catch (e) {
      if (!isCurrent()) return;
      if (e is ApiException && e.isUnauthorized) {
        // 清理也由同一个队列执行，不能在当前轮里等待它。
        unawaited(handleUnauthorized());
        return;
      }
      _reminderSyncFailed = true;
      debugPrint('同步本机通知失败: $e');
    } finally {
      if (isCurrent() && previous != (notifications.available, notifications.granted,
          notifications.androidChannelBlocked, notifications.exactAlarmAllowed,
          _scheduledCount, _reminderSyncFailed)) {
        notifyListeners();
      }
    }
  }

  Future<void> _clearSessionReminders() {
    _reminderSession++;
    _clearPendingReminders = true;
    _scheduledCount = 0;
    _reminderSyncFailed = false;
    return syncReminders();
  }

  /// 通知正文。按触发方式给一句短描述，不重复标题。
  static String _reminderBody(Reminder r) => switch (r.triggerKind) {
        TriggerKind.beforeStart => '任务即将开始',
        TriggerKind.beforeEnd => '任务即将截止',
        TriggerKind.atTime => '提醒时间到了',
      };

  void bumpRevision({bool remindersChanged = false}) {
    if (_disposed) return;
    _revision++;
    if (remindersChanged && _stage == SessionStage.ready) {
      unawaited(syncReminders());
      // 排期或状态变了，日历也要跟着改。两者互不依赖，各自排队。
      unawaited(syncCalendar());
    }
    notifyListeners();
  }

  /* --- 系统日历同步 --------------------------------------------------- */

  /// 用户是否已开启自动同步。默认关闭：写别人的日历需要明确同意。
  bool _calendarSyncEnabled = false;
  bool get calendarSyncEnabled => _calendarSyncEnabled;

  /// 最近一次同步结果。null 表示本次会话还没同步过。
  CalendarSyncReport? _calendarReport;
  CalendarSyncReport? get calendarReport => _calendarReport;

  /// 读取持久化的开关状态。启动时调一次。
  Future<void> loadCalendarPreference() async {
    try {
      _calendarSyncEnabled = await _store.readCalendarSync();
    } catch (e) {
      debugPrint('读取日历同步开关失败: $e');
    }
  }

  /// 写开关状态。失败只记录，不改内存里的值——界面已经切过去了，
  /// 为一次落盘失败把开关弹回去更让人困惑；下次启动读到旧值时
  /// 用户会看到开关回到关闭，那是真实状态。
  Future<void> _saveCalendarPreference(bool enabled) async {
    try {
      await _store.saveCalendarSync(enabled);
    } catch (e) {
      debugPrint('保存日历同步开关失败: $e');
    }
  }

  /// 开启或关闭自动同步。
  ///
  /// 开启时先要权限：用户拒绝就不再打开开关，避免出现「开着但一直失败」
  /// 的假状态。关闭时清掉映射并删掉本应用建的日历——留着会让用户
  /// 的系统日历里堆一批再也不更新的旧事件。
  Future<bool> setCalendarSync(bool enabled) async {
    if (enabled) {
      if (!calendar.supported) return false;
      final granted = await calendar.hasAccess() || await calendar.requestAccess();
      if (!granted) {
        _calendarSyncEnabled = false;
        _calendarReport = const CalendarSyncReport(noPermission: true);
        notifyListeners();
        return false;
      }
    }

    _calendarSyncEnabled = enabled;
    await _saveCalendarPreference(enabled);
    notifyListeners();

    if (enabled) {
      await syncCalendar();
    } else {
      await _teardownCalendar();
    }
    return _calendarSyncEnabled == enabled;
  }

  /// 关闭同步后的清理：删日历、清映射。
  Future<void> _teardownCalendar() async {
    final scope = _cacheScope;
    try {
      // 日历 id 不单独存，按账户类型找回来再删。多实例共用一个日历名
      // 会互相覆盖，所以名字里带上实例与账号。
      if (calendar.supported) {
        final name = _calendarName();
        if (name != null) {
          final id = await calendar.ensureCalendar(name);
          if (id > 0) await calendar.deleteCalendar(id);
        }
      }
    } catch (e) {
      debugPrint('删除系统日历失败: $e');
    }
    if (scope != null) {
      try {
        await _cache?.clearCalendarLinks(scope);
      } catch (e) {
        debugPrint('清理日历映射失败: $e');
      }
    }
    _calendarReport = null;
    notifyListeners();
  }

  /// 日历名。带实例与账号，避免同一台设备上两个账号互相覆盖事件。
  String? _calendarName() => calendarNameFor(
        baseUrl: _baseUrl?.value,
        username: _account?.username,
      );

  /// 执行一次日历同步。
  ///
  /// 与提醒同步一样串行、可合并：同一时刻只跑一轮，期间的请求合并进
  /// 下一轮。两者共用任务列表，但没有先后依赖——日历不开就不跑。
  Future<void> syncCalendar() {
    if (_disposed || !_calendarSyncEnabled) return Future.value();
    _calendarSyncRequested = true;
    return _calendarSync ??= _drainCalendarSync();
  }

  Future<void> _drainCalendarSync() async {
    try {
      while (_calendarSyncRequested && !_disposed) {
        _calendarSyncRequested = false;
        await _syncCalendarOnce();
      }
    } finally {
      _calendarSync = null;
    }
  }

  Future<void> _syncCalendarOnce() async {
    final api = _api;
    final scope = _cacheScope;
    final name = _calendarName();
    final tz = _account?.preferences.timeZone;
    if (api == null || scope == null || name == null || _stage != SessionStage.ready) {
      return;
    }

    try {
      // 复用提醒同步那套分页读取：任务集合必须与服务端一致，
      // 否则会出现「日历里有、列表里没有」的幽灵事件。
      //
      // 用 map 按 id 去重而不是 List：服务端在翻页期间有新写入时，
      // 同一条任务可能出现在两页里；日历按任务建事件，重复收集就会
      // 给同一个任务建两条事件（提醒那边用 map 覆盖，不会暴露这个问题）。
      final tasks = <String, Task>{};
      String? cursor;
      final seen = <String>{};
      do {
        final page = await api.tasks(
          status: const [TaskStatus.notStarted, TaskStatus.inProgress],
          cursor: cursor,
        );
        for (final task in page.items) {
          tasks[task.id] = task;
        }
        cursor = page.nextCursor;
        if (cursor == '') cursor = null;
        if (cursor != null && !seen.add(cursor)) {
          throw StateError('日历同步遇到重复的分页游标');
        }
      } while (cursor != null);

      final sync = CalendarSync(
        calendar: calendar,
        calendarName: name,
        timeZone: tz == null || tz.isEmpty ? 'Asia/Shanghai' : tz,
      );
      // 先读映射再同步：否则每一轮都会把已有事件当成陌生事件，
      // 在用户的日历里插出一批重复项。
      final known = await _cache?.readCalendarLinks(scope) ?? const <String, int>{};
      final report = await sync.run(tasks.values, existing: known);

      // 以本轮结果为准回写：成功项更新 id，失败项保留旧映射以免下轮重复新建，
      // 已无对应任务的项删掉。
      if (_cache != null) {
        for (final entry in report.links.entries) {
          if (known[entry.key] != entry.value) {
            await _cache!.putCalendarLink(scope, entry.key, entry.value);
          }
        }
        for (final taskId in known.keys) {
          if (!report.links.containsKey(taskId)) {
            await _cache!.deleteCalendarLink(scope, taskId);
          }
        }
      }

      _calendarReport = report;
    } catch (e) {
      if (!_disposed) {
        debugPrint('同步系统日历失败: $e');
        _calendarReport = CalendarSyncReport(failures: ['$e']);
      }
    } finally {
      if (!_disposed) notifyListeners();
    }
  }

  Future<void>? _calendarSync;
  bool _calendarSyncRequested = false;

  /* --- 启动 ----------------------------------------------------------- */

  /// 冷启动：读上次的实例地址与会话，能恢复就直接进主界面。
  Future<void> boot() async {
    _themeMode = _parseTheme(await _store.readThemeMode());
    await loadCalendarPreference();
    // 版本号与实例无关：连接页/登录页就要显示它，所以不等会话恢复。
    // 读取失败保持 null，界面整块隐藏。
    _clientVersion ??= await loadClientVersion();
    // 检查更新用的 GitHub 加速源，同样与实例无关。
    await loadUpdateMirror();
    // 关闭窗口是否隐藏到托盘：本机偏好，同时要通知原生侧。
    await loadTrayPreference();
    // 开机自启动状态在系统里（注册表 / StartupTask），启动时读一次，
    // 让设置页第一次打开就有真实值。不支持的平台不调通道。
    if (startup.supported) {
      try {
        _startupStatus = await startup.getStatus();
      } catch (_) {
        // 读不到不影响启动；设置页会重新读一次。
      }
    }

    final saved = await _store.readLastBaseUrl();
    if (saved != null) {
      final base = BaseUrl.tryParse(saved);
      if (base != null) {
        // _attach 内部已经按「有没有恢复出会话」设过 _stage。
        // 这里**不能**再无条件覆盖：那样每次冷启动都会被按回登录页，
        // 而会话其实已经恢复成功——用户看到的是「总是要重新登录」。
        await _attach(base, restore: true);
        notifyListeners();
        return;
      }
    }

    // 没有保存过地址，或者地址已经不可解析：走连接页。
    _stage = SessionStage.connecting;
    unawaited(_clearSessionReminders());
    notifyListeners();
  }

  /* --- 连接实例 ------------------------------------------------------- */

  /// 校验地址并读取实例信息。不登录，只确认「这里是不是一个可用的实例」。
  Future<bool> connect(String rawUrl) async {
    final base = BaseUrl.tryParse(rawUrl);
    if (base == null) {
      _lastError = '地址格式不对。需要形如 http://主机:端口 或 https://域名';
      notifyListeners();
      return false;
    }
    return _attach(base, restore: true);
  }

  Future<bool> _attach(BaseUrl base, {required bool restore}) async {
    _busy = true;
    _lastError = null;
    notifyListeners();

    try {
      final client = _createClient(base.value);
      final api = Api(client);

      // 先读 meta 与 setup：两个都免鉴权，用来确认「这是个 ToDoListCloud
      // 实例」以及「要不要建号」。换了地址就重建 client，不复用旧的
      // Cookie——那会把上一个实例的会话发给新实例。
      final meta = await api.meta();
      final setup = await api.setupState();

      _apiClient = client;
      _api = api;
      _baseUrl = base;
      _meta = meta;
      _setup = setup;
      _reachable = true;

      if (restore) {
        await _tryRestoreSession(base);
      }

      await _store.saveLastBaseUrl(base.value);
      _stage = _account != null ? SessionStage.ready : SessionStage.signedOut;
      unawaited(_account != null ? syncReminders() : _clearSessionReminders());
      if (_account != null) unawaited(syncCalendar());
      return true;
    } on ApiException catch (e) {
      _reachable = false;

      // 连不上但本机有已存会话时，**进入离线模式而不是回连接页**。
      //
      // 这是「断网重启可读」这条发布底线的实现位置。原来这里无条件
      // 清空 api 并回到 connecting，结果是断网冷启动必然掉回连接页，
      // 本地缓存再完整也看不到。
      //
      // 判定条件刻意保守：只有网络层失败（status == 0）才走这条路。
      // 401/403/404 说明地址是通的、只是这个实例不认我们，
      // 那种情况必须回连接页让用户重新选。
      if (e.status == 0 && restore) {
        final offline = await _tryOfflineBoot(base);
        if (offline) {
          _lastError = null;
          return true;
        }
      }

      _lastError = _describeConnectError(e, base);
      _apiClient = null;
      _api = null;
      _baseUrl = null;
      _meta = null;
      _setup = null;
      _resetAccount();
      _stage = SessionStage.connecting;
      return false;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// 断网冷启动：用本地会话进主页，界面读缓存。
  ///
  /// 返回 false 表示没有可用会话，调用方应回连接页。
  ///
  /// 这里仍然建 ApiClient 并恢复 Cookie：一旦网络恢复，第一次写请求
  /// 就能带着原会话直接成功，不需要用户重新登录。`_reachable = false`
  /// 让界面知道当前是离线状态。
  Future<bool> _tryOfflineBoot(BaseUrl base) async {
    final lastUser = await _store.readLastUser(base.value);
    if (lastUser == null) return false;

    final saved = await _store.readSession(base.value, lastUser);
    if (saved == null || saved.isEmpty) return false;

    final client = _createClient(base.value);
    client.restoreSession(saved);
    final api = Api(client);

    _apiClient = client;
    _api = api;
    _baseUrl = base;
    _meta = null;
    _setup = null;
    _account = Account(
      username: lastUser,
      preferences: UserPreferences.fallback,
    );
    _setCacheScope(base, lastUser);
    _offlineAtBoot = true;
    _stage = SessionStage.ready;
    unawaited(syncReminders());
    return true;
  }

  /// 连不上时给一句能指导下一步的话，而不是抛原始异常文本。
  String _describeConnectError(ApiException e, BaseUrl base) {
    if (e.isNetwork) {
      final hint = base.isHttps ? '' : '。局域网内请确认手机与实例在同一网络';
      return '连不上 ${base.origin}$hint';
    }
    if (e.code == 'client.tls') return e.message;
    if (e.code == 'client.bad_response') return e.message;
    return '这个地址返回的不是 ToDoListCloud 实例（HTTP ${e.status}）';
  }

  Future<void> _tryRestoreSession(BaseUrl base) async {
    final lastUser = await _store.readLastUser(base.value);
    if (lastUser == null) return;

    final saved = await _store.readSession(base.value, lastUser);
    if (saved == null || saved.isEmpty) return;

    final api = _api;
    if (api == null) return;
    api.client.restoreSession(saved);
    try {
      // 用 /me 验证会话是否还有效。失效时服务端返回 401，
      // 此时不要报错——静默回到登录页，这是最常见的正常路径。
      final account = await api.me();
      _account = account;
      _setCacheScope(base, account.username);
    } on ApiException catch (e) {
      // **只有 401 才算会话失效。**
      //
      // 这里曾经不看状态码就清会话，后果是断网冷启动直接掉回连接页——
      // 明明本地有完整缓存却一条也看不到，「断网重启可读」这条发布
      // 底线就此失守。网络错误（status == 0）、5xx、超时都只说明
      // 「现在验证不了」，不代表「会话没了」。
      if (e.isUnauthorized) {
        api.client.clearSession();
        await _store.clearSession(base.value, lastUser);
        return;
      }

      // 验证不了但会话还在：按「离线可用」处理。
      //
      // 用本地存的上次账号名重建一个最小 Account，让界面能进主页
      // 并读缓存。preferences 缺失时各字段回落到实例时区等默认值，
      // 不影响浏览已同步内容。
      _account = Account(
        username: lastUser,
        preferences: UserPreferences.fallback,
      );
      _setCacheScope(base, lastUser);
      _offlineAtBoot = true;
      _lastError = null;
    }
  }

  /* --- 登录与退出 ----------------------------------------------------- */

  Future<bool> login(String username, String password) async {
    final api = _api;
    final base = _baseUrl;
    if (api == null || base == null) return false;

    _busy = true;
    _lastError = null;
    notifyListeners();
    try {
      final account = await api.login(username, password);
      _account = account;
      _setCacheScope(base, account.username);
      _stage = SessionStage.ready;
      await _store.saveSession(base.value, account.username, api.client.exportSession());
      await _store.saveLastUser(base.value, account.username);
      _themeMode = _parseTheme(account.preferences.theme);
      // 登录后立刻按当前实例重排通知。放这里而不是 boot：
      // 缓存分区（scope）已经建好，且用户刚完成一次明确的动作，
      // 此时安排通知最不容易被当成「莫名其妙弹东西」。
      unawaited(syncReminders());
      return true;
    } on ApiException catch (e) {
      _lastError = switch (e.status) {
        401 => '用户名或密码不对',
        429 => '尝试次数过多，请稍后再试',
        _ => e.message,
      };
      return false;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<bool> createFirstAccount({
    required String username,
    required String password,
    required String timeZone,
  }) async {
    final api = _api;
    final base = _baseUrl;
    if (api == null || base == null) return false;

    _busy = true;
    _lastError = null;
    notifyListeners();
    try {
      final account = await api.createAccount(
        username: username,
        password: password,
        timeZone: timeZone,
      );
      _account = account;
      _setCacheScope(base, account.username);
      _stage = SessionStage.ready;
      await _store.saveSession(base.value, account.username, api.client.exportSession());
      await _store.saveLastUser(base.value, account.username);
      unawaited(syncReminders());
      if (_setup != null) {
        _setup = SetupState(
          needsSetup: false,
          defaultUsername: _setup!.defaultUsername,
          defaultTimeZone: _setup!.defaultTimeZone,
          bootstrapConfigured: _setup!.bootstrapConfigured,
        );
      }
      return true;
    } on ApiException catch (e) {
      _lastError = e.status == 409 ? '实例已完成初始化，请直接登录' : e.message;
      return false;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// 退出。清理本机会话与缓存，但保留地址——下次打开直接是登录页。
  Future<void> logout() async {
    final api = _api;
    final base = _baseUrl;
    final user = _account?.username;

    // 先清日历：_resetAccount 之后就拿不到账号名，日历名拼不出来，
    // 这个账号的事件会永远留在系统日历里。
    final teardown = _teardownCalendar();

    if (api != null) {
      try {
        await api.logout();
      } on Exception {
        // 后端离线、超时或会话已失效时，照样清理本机。
      }
    }
    _apiClient?.clearSession();
    _resetAccount();
    _stage = SessionStage.signedOut;
    // 关掉开关：下一个账号登录时不该自动往日历里写，
    // 用户从没对那个账号同意过。
    _calendarSyncEnabled = false;
    await _saveCalendarPreference(false);
    final clearing = _clearSessionReminders();
    bumpRevision();
    if (base != null && user != null) {
      await _store.clearSession(base.value, user);
    }
    await teardown;
    await clearing;
  }

  void _resetAccount() {
    _account = null;
    // 隔离旧账号的数据，但保留其磁盘缓存，供该账号下次离线读取。
    _cacheScope = null;
    _offlineAtBoot = false;
    _showingCache = false;
    _lastSyncedAt = null;
  }

  /// 设缓存分区。
  ///
  /// 键用「归一化地址 + 账号」，与文档第 4 节的隔离要求一致。
  /// 地址用 `base.value`（已归一化，不含尾斜杠），避免
  /// `http://h:1` 与 `http://h:1/` 被当成两个实例。
  void _setCacheScope(BaseUrl base, String username) {
    _cacheScope = '${base.value}|$username';
  }

  /// 直接设缓存分区。**仅供测试**。
  ///
  /// 生产路径必须走 [_setCacheScope]（由 login / _attach 调用），
  /// 因为它同时保证地址已归一化。测试里没有真实的登录流程，
  /// 又需要验证「有 scope / 无 scope」两种行为，所以开这个口子。
  @visibleForTesting
  void debugSetCacheScope(String? scope) {
    _cacheScope = scope;
  }

  /// 直接挂上一个已连好的 Api，跳过 connect。**仅供测试**。
  ///
  /// 生产路径必须走 [_attach]：它要读 meta/setup 确认实例、恢复会话、
  /// 建立缓存分区，这些在测试里全是干扰（`_tryRestoreSession` 会去碰
  /// 安全存储，在测试环境直接卡住）。
  ///
  /// 需要它的场景：widget 测试要渲染依赖 `state.api` 的页面，
  /// 又不关心登录流程。只挂 api 与地址，其余状态保持默认。
  @visibleForTesting
  void debugAttachApi(String baseUrl, Api api) {
    _api = api;
    _baseUrl = BaseUrl.tryParse(baseUrl);
    _reachable = true;
  }

  /// 切换实例：断开当前实例，回到连接页。原实例数据不再显示。
  Future<void> forgetInstance() async {
    final api = _api;
    final base = _baseUrl;
    final user = _account?.username;
    // 与 logout 同理：必须在清空账号之前把日历拆掉。
    final teardown = _teardownCalendar();
    if (api != null) {
      try {
        await api.logout();
      } on Exception {
        // 切换实例不依赖旧实例在线。
      }
    }
    _apiClient?.close();
    _apiClient = null;
    _api = null;
    _baseUrl = null;
    _meta = null;
    _setup = null;
    _resetAccount();
    _reachable = false;
    _stage = SessionStage.connecting;
    _calendarSyncEnabled = false;
    await _saveCalendarPreference(false);
    final clearing = _clearSessionReminders();
    if (base != null && user != null) {
      await _store.clearSession(base.value, user);
    }
    await _store.saveLastBaseUrl('');
    bumpRevision();
    await teardown;
    await clearing;
  }

  /* --- 偏好 ----------------------------------------------------------- */

  Future<void> setThemeMode(ThemeMode mode) async {
    _themeMode = mode;
    notifyListeners();
    await _store.saveThemeMode(_themeName(mode));
    final api = _api;
    if (api == null || _account == null) return;
    try {
      final prefs = await api.patchPreferences(theme: _themeName(mode));
      _account = Account(username: _account!.username, preferences: prefs);
      notifyListeners();
    } on ApiException {
      // 主题是视觉偏好，同步失败不回滚——界面在用户眼前闪一下更糟。
    }
  }

  Future<void> setTimeZone(String tz) async {
    final api = _api;
    if (api == null || _account == null) return;
    final prefs = await api.patchPreferences(timeZone: tz);
    _account = Account(username: _account!.username, preferences: prefs);
    bumpRevision(remindersChanged: true);
  }

  Future<void> setOverdueLimit(int limit) async {
    final api = _api;
    if (api == null || _account == null) return;
    final prefs = await api.patchPreferences(overdueLimit: limit);
    _account = Account(username: _account!.username, preferences: prefs);
    bumpRevision();
  }

  /// 修改密码。成功后服务端保留当前会话、撤销其他设备会话，
  /// 本机无需重新登录；由调用方给出提示。
  Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    final api = _api;
    if (api == null) return;
    await api.changePassword(
      currentPassword: currentPassword,
      newPassword: newPassword,
    );
  }

  /// 会话失效的兜底处理：任何页面遇到 401 都调它。
  Future<void> handleUnauthorized() async {
    if (_disposed || _stage != SessionStage.ready) return;
    final base = _baseUrl;
    final user = _account?.username;
    _apiClient?.clearSession();
    _resetAccount();
    _stage = SessionStage.signedOut;
    _lastError = '会话已失效，请重新登录';
    final clearing = _clearSessionReminders();
    notifyListeners();
    if (base != null && user != null) {
      try {
        await _store.clearSession(base.value, user);
      } catch (e) {
        debugPrint('清除已失效的会话失败: $e');
      }
    }
    await clearing;
  }

  static ThemeMode _parseTheme(String v) => switch (v) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      };

  static String _themeName(ThemeMode m) => switch (m) {
        ThemeMode.light => 'light',
        ThemeMode.dark => 'dark',
        ThemeMode.system => 'system',
      };

  @override
  void dispose() {
    _disposed = true;
    _apiClient?.close();
    notifications.dispose();
    super.dispose();
  }
}
