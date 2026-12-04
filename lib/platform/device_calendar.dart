import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 一条要写进系统日历的事件。
///
/// 时间统一用「UTC 毫秒 + 时区名」表达，而不是传 [DateTime]：
/// 跨平台通道上 `DateTime` 会被拆成不明确的复合结构，夏令时切换日
/// 尤其容易把 09:00 漂成 08:00 或 10:00。
@immutable
class CalendarEventDraft {
  const CalendarEventDraft({
    required this.title,
    required this.startMs,
    required this.endMs,
    required this.allDay,
    required this.timeZone,
    this.description,
    this.reminderMinutes,
    this.eventId,
  });

  final String title;

  /// 事件的起止（UTC 毫秒）。全天事件时是本地日历日对应的 UTC 午夜。
  final int startMs;
  final int endMs;

  /// 仅日期排期的事件：系统按「全天」显示，不显示具体时刻。
  final bool allDay;

  /// IANA 时区名。全天事件固定 `UTC`，由系统按设备时区展示。
  final String timeZone;

  final String? description;

  /// 相对事件开始的提前量（分钟）。null 表示这条事件不挂日历提醒。
  final int? reminderMinutes;

  /// 已有事件 id；null 表示新建。
  final int? eventId;

  Map<String, Object?> toMap() => {
        'title': title,
        'startMs': startMs,
        'endMs': endMs,
        'allDay': allDay,
        'timeZone': timeZone,
        if (description != null) 'description': description,
        if (reminderMinutes != null) 'reminderMinutes': reminderMinutes,
        if (eventId != null) 'eventId': eventId,
      };
}

/// 系统日历能力。
///
/// 做成接口而不是直接调通道：同步逻辑（挑哪些任务、写哪些事件、删哪些
/// 残留）是纯计算，必须能脱离真机测。通道细节留在 [PlatformCalendar]。
abstract class DeviceCalendar {
  /// 当前平台是否具备日历能力。桌面端与 Web 恒为 false。
  bool get supported;

  /// 申请读写权限。返回是否已获得。
  Future<bool> requestAccess();

  /// 当前是否已有权限（不弹框）。
  Future<bool> hasAccess();

  /// 找到或创建本应用的专用日历，返回日历 id。
  Future<int> ensureCalendar(String name);

  /// 删除本应用的专用日历（含其中全部事件）。
  Future<void> deleteCalendar(int calendarId);

  /// 新增或更新一条事件，返回事件 id。
  Future<int> upsertEvent(int calendarId, CalendarEventDraft draft);

  Future<void> deleteEvent(int eventId);

  /// 本应用日历内的全部事件 id，用于清理不再对应任何任务的事件。
  Future<Set<int>> listEventIds();
}

/// Android 实现：走 `todolistclient/calendar` 通道，底层是 Calendar Provider。
///
/// 没有 iOS 分支：EventKit 需要 macOS + Xcode 才能编译验证，当前环境
/// 无法产出可信结果。iOS 上 [supported] 返回 false，界面据此不展示入口，
/// 而不是给一个点了会报错的按钮。
class PlatformCalendar implements DeviceCalendar {
  PlatformCalendar({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('todolistclient/calendar');

  final MethodChannel _channel;

  @override
  bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  Future<bool> requestAccess() async {
    if (!supported) return false;
    // 权限申请走原生：MethodChannel 里没法弹系统权限框，
    // 交给 MainActivity 的 requestPermissions 后再回读状态。
    final granted = await _channel.invokeMethod<bool>('requestAccess');
    return granted ?? false;
  }

  @override
  Future<bool> hasAccess() async {
    if (!supported) return false;
    try {
      return await _channel.invokeMethod<bool>('hasAccess') ?? false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<int> ensureCalendar(String name) async {
    final id = await _channel.invokeMethod<num>('ensureCalendar', {'name': name});
    return id?.toInt() ?? 0;
  }

  @override
  Future<void> deleteCalendar(int calendarId) =>
      _channel.invokeMethod<void>('deleteCalendar', {'calendarId': calendarId});

  @override
  Future<int> upsertEvent(int calendarId, CalendarEventDraft draft) async {
    final id = await _channel.invokeMethod<num>('upsertEvent', {
      'calendarId': calendarId,
      ...draft.toMap(),
    });
    return id?.toInt() ?? 0;
  }

  @override
  Future<void> deleteEvent(int eventId) =>
      _channel.invokeMethod<void>('deleteEvent', {'eventId': eventId});

  @override
  Future<Set<int>> listEventIds() async {
    final ids = await _channel.invokeMethod<List<Object?>>('listOwnEvents');
    return {
      for (final id in ids ?? const <Object?>[])
        if (id is num) id.toInt(),
    };
  }
}
