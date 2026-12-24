import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:todolistclient/app/app_state.dart';
import 'package:todolistclient/data/api_client.dart';
import 'package:todolistclient/data/cache_db.dart';
import 'package:todolistclient/platform/notification_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('离线缓存', _cacheFallbackTests);
  group('本机提醒同步', _reminderSyncTests);
}

/// `AppState.cached` 的回退语义单测。
///
/// 这层逻辑决定「断网时用户看到什么」，四条分支都必须锁住：
///   1. 联网成功 → 返回新数据 + 写缓存
///   2. 联网失败 + 有缓存 → 返回缓存 + 标记离线，**不抛异常**
///   3. 联网失败 + 无缓存 → 抛出原始错误（不能伪装成空数据）
///   4. 401 → 直接抛，不读缓存（必须走重新登录）
void _cacheFallbackTests() {
  late CacheDb db;
  late AppState state;

  setUp(() {
    db = CacheDb.memory();
    state = AppState(cache: db);
    // 模拟已登录：设置缓存分区。真实流程里由 login/_attach 调
    // _setCacheScope，这里直接走同一个入口。
    state.debugSetCacheScope('http://h:1|admin');
  });

  tearDown(() async {
    await db.close();
    state.dispose();
  });

  test('联网成功时返回新数据并写缓存', () async {
    final v = await state.cached<Map<String, dynamic>>(
      key: 'k',
      fetch: () async => (value: {'v': 1}, snapshot: {'v': 1}),
      decode: (j) => (j! as Map).cast<String, dynamic>(),
    );
    expect(v['v'], 1);
    expect(state.showingCache, isFalse);
    expect(
      await db.get('http://h:1|admin', 'k'),
      isNotNull,
      reason: '成功读取后应已落缓存',
    );
  });

  test('断网且有缓存时返回缓存，并标记离线', () async {
    await db.put('http://h:1|admin', 'k', {'v': 'cached'});

    final v = await state.cached<Map<String, dynamic>>(
      key: 'k',
      fetch: () async => throw const ApiException(
        status: 0,
        code: 'client.network',
        message: '无法连接服务',
      ),
      decode: (j) => (j! as Map).cast<String, dynamic>(),
    );

    expect(v['v'], 'cached');
    expect(state.showingCache, isTrue, reason: '必须标记离线，界面要提示');
    expect(state.lastSyncedAt, isNotNull, reason: '界面要显示「数据截止到几点」');
  });

  test('断网且无缓存时抛出原始错误，不伪装成空数据', () async {
    await expectLater(
      state.cached<Map<String, dynamic>>(
        key: 'missing',
        fetch: () async => throw const ApiException(
          status: 0,
          code: 'client.network',
          message: '无法连接服务',
        ),
        decode: (j) => (j! as Map).cast<String, dynamic>(),
      ),
      throwsA(isA<ApiException>()),
    );
  });

  test('401 不读缓存，直接抛出让界面走重新登录', () async {
    // 先塞一份「看起来还活着」的缓存。
    await db.put('http://h:1|admin', 'k', {'v': 'stale'});

    await expectLater(
      state.cached<Map<String, dynamic>>(
        key: 'k',
        fetch: () async => throw const ApiException(
          status: 401,
          code: 'auth.unauthorized',
          message: '会话已失效',
        ),
        decode: (j) => (j! as Map).cast<String, dynamic>(),
      ),
      throwsA(isA<ApiException>()),
    );
  });

  test('无 scope 时不读也不写缓存', () async {
    state.debugSetCacheScope(null);

    final v = await state.cached<Map<String, dynamic>>(
      key: 'k',
      fetch: () async => (value: {'v': 9}, snapshot: {'v': 9}),
      decode: (j) => (j! as Map).cast<String, dynamic>(),
    );
    expect(v['v'], 9);
    // 未登录时不该往库里写任何东西——否则会把上一个账号的数据
    // 串给下一个。
    expect(await db.stats('http://h:1|admin'), (entries: 0, bytes: 0));
  });

  test('缓存结构不兼容时当未命中，不崩', () async {
    // 塞一个与 decode 期望不符的形状（列表而非 map）。
    await db.put('http://h:1|admin', 'k', [1, 2, 3]);

    await expectLater(
      state.cached<Map<String, dynamic>>(
        key: 'k',
        fetch: () async => throw const ApiException(
          status: 0,
          code: 'client.network',
          message: '无法连接服务',
        ),
        decode: (j) => (j! as Map).cast<String, dynamic>(),
      ),
      throwsA(isA<ApiException>()),
      reason: '解码失败应当作未命中，最终抛原始错误而不是类型异常',
    );
  });
}

void _reminderSyncTests() {
  late AppState state;
  late _TestNotifications notifications;
  late DateTime now;
  late DateTime future;
  late int firstId;
  late int secondId;
  late int secondPageError;
  late List<Map<String, Object?>> secondPageRules;

  Map<String, Object?> rule(
    String id,
    DateTime at, {
    bool enabled = true,
    DateTime? snoozedUntil,
  }) =>
      {
        'rule': {
          'id': id,
          'triggerKind': 'at_time',
          'enabled': enabled,
          if (snoozedUntil != null) 'snoozedUntil': snoozedUntil.toIso8601String(),
        },
        'fire': {'nextFireAt': at.toIso8601String()},
      };

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    now = DateTime.now().toUtc();
    future = now.add(const Duration(hours: 1));
    firstId = NotificationService.notificationId('first', 'a');
    secondId = NotificationService.notificationId('second', 'b');
    secondPageError = 0;
    secondPageRules = [
      rule('b', future),
      rule('disabled', future, enabled: false),
      rule('past', now.subtract(const Duration(hours: 1))),
      rule('far', now.add(const Duration(days: 31))),
    ];
    notifications = _TestNotifications();

    http.Response json(Object value, [int status = 200]) => http.Response.bytes(
      utf8.encode(jsonEncode(value)),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
    state = AppState(
      notifications: notifications,
      createClient: (url) => ApiClient(
        baseUrl: url,
        client: MockClient((request) async {
          switch (request.url.path) {
            case '/api/v1/meta':
              return json({'apiVersion': 'v1'});
            case '/api/v1/setup':
              return json({'needsSetup': false});
            case '/api/v1/sessions':
              return http.Response(
                '{}',
                200,
                headers: {
                  'set-cookie':
                      'tdc_session=test; Path=/, tdc_csrf=test; Path=/',
                },
              );
            case '/api/v1/me':
              return json({'username': 'admin'});
            case '/api/v1/sessions/current':
              return http.Response('', 204);
            case '/api/v1/tasks':
              final second = request.url.queryParameters['cursor'] == 'page-2';
              if (second && secondPageError != 0) {
                return json({'code': 'test.unavailable'}, secondPageError);
              }
              return json({
                'items': [
                  {'id': second ? 'second' : 'first', 'title': '没有排期的任务'},
                ],
                if (!second) 'nextCursor': 'page-2',
              });
            case '/api/v1/tasks/first/reminders':
              return json({
                'items': [rule('a', future)],
              });
            case '/api/v1/tasks/second/reminders':
              return json({'items': secondPageRules});
            default:
              throw StateError('非预期请求：${request.url}');
          }
        }),
      ),
    );
    expect(await state.connect('http://localhost:8787'), isTrue);
    expect(await state.login('admin', 'test'), isTrue);
    await state.syncReminders();
  });

  tearDown(() => state.dispose());

  test('读取所有页，未排期任务的绝对时间提醒照常登记', () async {
    expect(notifications.pending, {firstId: future, secondId: future});
    expect(state.scheduledCount, 2);
    expect(state.reminderSyncFailed, isFalse);
    final rescheduled = future.add(const Duration(hours: 1));
    secondPageRules = [rule('b', rescheduled)];
    await state.syncReminders();
    expect(notifications.pending, {firstId: future, secondId: rescheduled});
  });

  test('分页失败时保留旧安排，恢复后才移除已停用提醒', () async {
    secondPageRules = [rule('b', future, enabled: false)];
    secondPageError = 503;
    await state.syncReminders();
    expect(notifications.pending, {firstId: future, secondId: future});
    expect(state.scheduledCount, 2);
    expect(state.reminderSyncFailed, isTrue);
    secondPageError = 0;
    await state.syncReminders();
    expect(notifications.pending, {firstId: future});
    expect(state.reminderSyncFailed, isFalse);
  });

  test('延后中的提醒不登记本机通知，取消延后后恢复', () async {
    // 服务端延后期间不排作业，但 fire.nextFireAt 仍存在。
    // 本机若照它排，用户点了「延后」手机仍会按原时刻响。
    secondPageRules = [
      rule('b', future, snoozedUntil: future.add(const Duration(hours: 2))),
    ];
    await state.syncReminders();
    expect(notifications.pending.containsKey(secondId), isFalse);
    expect(notifications.pending.containsKey(firstId), isTrue);

    secondPageRules = [rule('b', future)];
    await state.syncReminders();
    expect(notifications.pending, {firstId: future, secondId: future});
  });

  test('同步遇到 401 时撤掉旧账号的安排', () async {
    secondPageError = 401;
    await state.syncReminders();
    expect(notifications.pending, isEmpty);
    expect(state.scheduledCount, 0);
    expect(state.stage, SessionStage.signedOut);
  });

  test('退出登录后不会留下旧账号的安排', () async {
    await state.logout();
    expect(notifications.pending, isEmpty);
    expect(state.stage, SessionStage.signedOut);
    await state.syncReminders();
    expect(notifications.pending, isEmpty);
  });

  // 点通知后的跳转。被测行为是「载荷交给谁、什么时候清掉」，
  // 与排程无关——混进同步用例会让人误以为跳转依赖同步成功。
  test('点通知后能取到任务标识，且只取一次', () {
    notifications.acceptPayload('task-a');
    expect(notifications.pendingTask.value, 'task-a');

    // 读一次就清空：重进主界面不该再弹一次同一个任务。
    expect(notifications.takePendingTask(), 'task-a');
    expect(notifications.pendingTask.value, isNull);
    expect(notifications.takePendingTask(), isNull);
  });

  test('空载荷被忽略，不会把上一轮的任务再弹出来', () {
    notifications.acceptPayload('task-a');
    expect(notifications.takePendingTask(), 'task-a');

    notifications.acceptPayload('');
    notifications.acceptPayload(null);
    expect(notifications.pendingTask.value, isNull);
    expect(notifications.takePendingTask(), isNull);
  });
}

class _TestNotifications extends NotificationService {
  final pending = <int, DateTime>{};

  @override
  bool get available => true;

  @override
  bool get granted => true;

  @override
  Future<void> refreshPermissions() async {}

  @override
  Future<Set<int>> pendingIds() async => pending.keys.toSet();

  @override
  Future<bool> schedule({
    required int id,
    required String title,
    required String body,
    required DateTime fireAt,
    required String payload,
  }) async {
    pending[id] = fireAt.toUtc();
    return true;
  }

  @override
  Future<void> cancel(int id) async => pending.remove(id);

  @override
  Future<void> cancelAll() async => pending.clear();
}
