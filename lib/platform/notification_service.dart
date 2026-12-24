import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;

/// 安排本机通知，以服务端给出的绝对时刻为准。
class NotificationService {
  NotificationService({FlutterLocalNotificationsPlugin? plugin})
    : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _plugin;
  Future<void>? _initialization;
  bool _available = false;
  bool _granted = false;
  bool _androidChannelBlocked = false;
  bool _exactAlarmAllowed = true;
  static const _channelId = 'reminders';
  static const _channelName = '任务提醒';
  static const _channelDescription = '任务与日程到点提醒';

  /// 用户点开的通知所指向的任务。
  ///
  /// 只在这里缓冲、不直接开界面：通知可能在应用还没启动完、
  /// 甚至还没登录时就被点开。真正的跳转由主框架在会话就绪后取走。
  /// 冷启动（进程被杀）与热启动（应用在后台）走的是两条不同的
  /// 平台通道，两条都往这里投，界面只认一个入口。
  final ValueNotifier<String?> pendingTask = ValueNotifier(null);

  bool get available => _available;
  bool get granted => _granted && !_androidChannelBlocked;
  bool get androidChannelBlocked => _androidChannelBlocked;
  bool get exactAlarmAllowed => _exactAlarmAllowed;
  bool get supportsAndroidSettings =>
      available && defaultTargetPlatform == TargetPlatform.android;
  int? get pendingLimit =>
      defaultTargetPlatform == TargetPlatform.iOS ? 64 : null;

  AndroidFlutterLocalNotificationsPlugin? get _android => _plugin
      .resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin
      >();
  IOSFlutterLocalNotificationsPlugin? get _ios => _plugin
      .resolvePlatformSpecificImplementation<
        IOSFlutterLocalNotificationsPlugin
      >();
  MacOSFlutterLocalNotificationsPlugin? get _macOS => _plugin
      .resolvePlatformSpecificImplementation<
        MacOSFlutterLocalNotificationsPlugin
      >();

  // 登录或恢复会话的同步必须等待同一次初始化完成。
  Future<void> init() => _initialization ??= _init();

  Future<void> _init() async {
    if (kIsWeb) return;
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
      case TargetPlatform.iOS:
      case TargetPlatform.macOS:
      case TargetPlatform.windows:
        break;
      default:
        return;
    }
    const darwin = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    );
    try {
      _available =
          await _plugin.initialize(
            settings: const InitializationSettings(
              // 通知小图标必须是单色 drawable：直接给彩色启动图标时
              // Android 5.0+ 会把它整块涂白，通知栏只剩一个白方块。
              // ic_stat_todo 是用品牌云朵轮廓做的白色单色位图。
              android: AndroidInitializationSettings('ic_stat_todo'),
              iOS: darwin,
              macOS: darwin,
              windows: WindowsInitializationSettings(
                appName: '待办',
                appUserModelId: 'com.dreamstation625.todolistclient',
                guid: 'a7f3c1e2-8b4d-4f6a-9c2e-5d1b8a3f7c60',
              ),
            ),
            // 应用在运行时点通知，从这里进来。
            onDidReceiveNotificationResponse: _onTap,
          ) ==
          true;
      if (_available && defaultTargetPlatform == TargetPlatform.android) {
        await _android?.createNotificationChannel(
          const AndroidNotificationChannel(
            _channelId,
            _channelName,
            description: _channelDescription,
            importance: Importance.high,
          ),
        );
      }
      // 冷启动：进程是被点通知唤起来的，任务标识只能从这里取。
      // 必须在 initialize 之后读，插件才有通道可问。
      await _readLaunchPayload();
    } catch (e) {
      debugPrint('通知初始化失败: $e');
    }
  }

  /// 点通知的回调。平台可能给空 payload（例如旧的已排通知），忽略即可。
  void _onTap(NotificationResponse response) => acceptPayload(response.payload);

  /// 接收一次「用户点了哪条提醒」。
  ///
  /// 公开而非仅内部使用：冷启动通道（[getNotificationAppLaunchDetails]）
  /// 与点击通道的载荷格式必须一致，测试要能直接喂同一个入口，
  /// 否则两条通道各自拼串、字段漂移时只会在真机上暴露。
  void acceptPayload(String? taskId) {
    if (taskId == null || taskId.isEmpty) return;
    pendingTask.value = taskId;
  }

  /// 冷启动时取「是哪条通知把应用点开的」。
  ///
  /// 只在 `didNotificationLaunchApp` 为真时投递：Android 上这个通道
  /// 在普通手动启动时也可能带着上次的 payload 返回，不看这个标志
  /// 的表现是「每次开应用都自动弹出某个任务」。
  Future<void> _readLaunchPayload() async {
    try {
      final details = await _plugin.getNotificationAppLaunchDetails();
      if (details == null || !details.didNotificationLaunchApp) return;
      acceptPayload(details.notificationResponse?.payload);
    } catch (e) {
      debugPrint('读取通知启动信息失败: $e');
    }
  }

  /// 取走待跳转的任务标识。读一次就清空，避免重进主界面时重复弹窗。
  String? takePendingTask() {
    final id = pendingTask.value;
    if (id != null) pendingTask.value = null;
    return id;
  }

  void dispose() => pendingTask.dispose();

  Future<void> refreshPermissions() async {
    await init();
    if (!available) return;
    try {
      switch (defaultTargetPlatform) {
        case TargetPlatform.android:
          _granted = await _android?.areNotificationsEnabled() ?? false;
          _exactAlarmAllowed =
              await _android?.canScheduleExactNotifications() ?? false;
          final channels = await _android?.getNotificationChannels();
          _androidChannelBlocked =
              channels?.any(
                (channel) =>
                    channel.id == _channelId &&
                    channel.importance == Importance.none,
              ) ??
              false;
        case TargetPlatform.iOS:
          _granted = (await _ios?.checkPermissions())?.isEnabled ?? false;
        case TargetPlatform.macOS:
          _granted = (await _macOS?.checkPermissions())?.isEnabled ?? false;
        case TargetPlatform.windows:
          _granted = true;
        default:
          break;
      }
    } catch (e) {
      debugPrint('读取通知权限失败: $e');
    }
  }

  /// 只响应设置页上的显式操作，不在启动时弹系统权限框。
  Future<void> requestPermissions() async {
    await init();
    if (!available) return;
    try {
      switch (defaultTargetPlatform) {
        case TargetPlatform.android:
          if (androidChannelBlocked) {
            await _android?.openAppNotificationSettings();
            break;
          }
          final granted = await _android?.requestNotificationsPermission();
          if (granted == false) await _android?.openAppNotificationSettings();
        case TargetPlatform.iOS:
          await _ios?.requestPermissions(alert: true, badge: true, sound: true);
        case TargetPlatform.macOS:
          await _macOS?.requestPermissions(
            alert: true,
            badge: true,
            sound: true,
          );
        default:
          break;
      }
    } catch (e) {
      debugPrint('请求通知权限失败: $e');
    }
  }

  Future<void> requestExactAlarms() async {
    await init();
    if (!available || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _android?.requestExactAlarmsPermission();
    } catch (e) {
      debugPrint('请求精确闹钟权限失败: $e');
    }
  }

  /// 通知权限不可用、提醒已过期或系统拒绝排程时返回 false。
  Future<bool> schedule({
    required int id,
    required String title,
    required String body,
    required DateTime fireAt,
    required String payload,
  }) async {
    if (!available || !granted || !fireAt.isAfter(DateTime.now())) return false;
    const details = NotificationDetails(
      android: AndroidNotificationDetails(
        _channelId,
        _channelName,
        channelDescription: _channelDescription,
        importance: Importance.high,
        priority: Priority.high,
      ),
      iOS: DarwinNotificationDetails(),
      macOS: DarwinNotificationDetails(),
      windows: WindowsNotificationDetails(),
    );

    // UTC 保留同一个绝对时刻，不受设备时区切换或夏令时重叠影响。
    final when = tz.TZDateTime.from(fireAt, tz.UTC);
    Future<void> submit(AndroidScheduleMode mode) => _plugin.zonedSchedule(
      id: id,
      title: title,
      body: body,
      scheduledDate: when,
      notificationDetails: details,
      androidScheduleMode: mode,
      payload: payload,
    );

    try {
      // Windows 的定时通知不会以相同 tag 覆盖，先撤销旧安排。
      if (defaultTargetPlatform == TargetPlatform.windows) await cancel(id);
      if (defaultTargetPlatform == TargetPlatform.android &&
          exactAlarmAllowed) {
        try {
          await submit(AndroidScheduleMode.exactAllowWhileIdle);
          return true;
        } on PlatformException catch (e) {
          if (e.code != 'exact_alarms_not_permitted') rethrow;
          // 权限可能在状态查询后被撤销。
          _exactAlarmAllowed = false;
        }
      }
      await submit(AndroidScheduleMode.inexactAllowWhileIdle);
      return true;
    } catch (e) {
      debugPrint('安排通知失败 (id=$id): $e');
      return false;
    }
  }

  Future<void> cancel(int id) => _plugin.cancel(id: id);

  Future<void> cancelAll() => _plugin.cancelAll();

  Future<Set<int>> pendingIds() async => {
    for (final request in await _plugin.pendingNotificationRequests())
      request.id,
  };

  /// 由「任务 + 规则」推导稳定的 Android 31 位通知 ID。
  static int notificationId(String taskId, String reminderId) {
    var h = 0;
    for (final c in '$taskId/$reminderId'.codeUnits) {
      h = (h * 31 + c) & 0x7fffffff;
    }
    return h;
  }
}
