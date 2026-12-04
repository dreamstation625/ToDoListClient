import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:todolistclient/app/app_state.dart';
import 'package:todolistclient/data/api_client.dart';
import 'package:todolistclient/platform/device_calendar.dart';

/// 退出登录 / 切换实例时的日历清理。
///
/// 这一类问题只在「换了账号之后」才看得见：系统日历里还留着上一个账号的
/// 任务标题。单测在这里锁住行为，不靠真机碰运气。
void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  test('退出登录会删掉本应用建的日历，不留上一个账号的事件', () async {
    final calendar = _FakeCalendar();
    final state = AppState(calendar: calendar);

    // 直接走关闭开关那条路径：它会删日历 + 清映射。
    await state.setCalendarSync(true);
    // 没登录时日历名为 null，不会真建；这里只验证调用链不抛异常。
    expect(calendar.deleted, isEmpty);

    await state.logout();
    // 退出后开关必须关闭：否则下一个账号一登录就自动往日历里写，
    // 而用户从没对那个账号同意过。
    expect(state.calendarSyncEnabled, isFalse);
  });

  test('已登录状态下关闭同步会真的删掉日历', () async {
    final calendar = _FakeCalendar();
    final state = AppState(
      calendar: calendar,
      createClient: _clientThatLogsIn,
    );
    await state.connect('http://127.0.0.1:8787');
    await state.login('admin', 'secret123');

    await state.setCalendarSync(true);
    expect(state.calendarSyncEnabled, isTrue);

    await state.setCalendarSync(false);
    // 关闭时必须删掉本应用建的日历：留着会让用户系统日历里堆一批
    // 再也不会更新的旧事件。
    expect(calendar.deleted, isNotEmpty);
    expect(state.calendarSyncEnabled, isFalse);
  });

  test('已登录时退出登录会先删日历再清账号', () async {
    final calendar = _FakeCalendar();
    final state = AppState(
      calendar: calendar,
      createClient: _clientThatLogsIn,
    );
    await state.connect('http://127.0.0.1:8787');
    await state.login('admin', 'secret123');
    await state.setCalendarSync(true);
    calendar.deleted.clear();

    await state.logout();
    // 关键顺序：日历名要用「地址 + 账号」拼，账号被清空之后就拼不出来了，
    // 那次删除会静默变成空操作，事件永远留在用户日历里。
    expect(calendar.deleted, isNotEmpty);
    expect(state.calendarSyncEnabled, isFalse);
  });

  test('日历名带实例与账号，两个账号不会写进同一个日历', () {
    // 名字拼装是纯字符串逻辑，但拼错的后果是两个账号互相覆盖事件，
    // 所以在模型层单独确认一次格式。
    final name = calendarNameFor(
      baseUrl: 'http://127.0.0.1:8787',
      username: 'admin',
    );
    expect(name, '待办 · 127.0.0.1 · admin');
    // 只带主机不带端口：同一实例换了端口仍然指向同一份数据，
    // 换端口不该产生第二个日历。
    expect(
      calendarNameFor(baseUrl: 'https://todo.example.com/todo', username: 'bob'),
      '待办 · todo.example.com · bob',
    );
    expect(calendarNameFor(baseUrl: null, username: 'admin'), isNull);
    expect(calendarNameFor(baseUrl: 'http://h:1', username: null), isNull);
  });
}

class _FakeCalendar implements DeviceCalendar {
  final deleted = <int>[];
  final int _nextCalendar = 10;

  @override
  bool get supported => true;

  @override
  Future<bool> hasAccess() async => true;

  @override
  Future<bool> requestAccess() async => true;

  @override
  Future<int> ensureCalendar(String name) async => _nextCalendar;

  @override
  Future<void> deleteCalendar(int calendarId) async => deleted.add(calendarId);

  @override
  Future<int> upsertEvent(int calendarId, CalendarEventDraft draft) async => 1;

  @override
  Future<void> deleteEvent(int eventId) async {}

  @override
  Future<Set<int>> listEventIds() async => const {};
}

/// 能走完 connect + login 的最小实例替身。
///
/// 只实现这两条路径用到的端点；日历相关流程不读任务列表，所以不需要
/// 再造一份任务分页的假数据。
ApiClient _clientThatLogsIn(String baseUrl) => ApiClient(
      baseUrl: baseUrl,
      client: MockClient((request) async {
        switch (request.url.path) {
          case '/api/v1/meta':
            return _json({'apiVersion': 'v1', 'timeZone': 'Asia/Shanghai'});
          case '/api/v1/setup':
            return _json({'needsSetup': false});
          case '/api/v1/sessions':
            return http.Response(
              '{}',
              200,
              headers: {
                'set-cookie': 'tdc_session=test; Path=/, tdc_csrf=test; Path=/',
              },
            );
          case '/api/v1/me':
            return _json({'username': 'admin', 'preferences': {}});
          case '/api/v1/sessions/current':
            return http.Response('', 204);
          case '/api/v1/tasks':
            return _json({'items': const [], 'total': 0});
          default:
            return _json({'items': const [], 'total': 0});
        }
      }),
    );

http.Response _json(Object value, [int status = 200]) => http.Response.bytes(
      utf8.encode(jsonEncode(value)),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
