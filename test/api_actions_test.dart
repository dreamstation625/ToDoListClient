import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:todolistclient/data/api.dart';
import 'package:todolistclient/data/api_client.dart';
import 'package:todolistclient/data/models.dart';

/// 新增动作的接口契约测试。
///
/// 这几条锁的是「请求的形状」：服务端对字段名与路径很敏感，
/// 拼错时往往不是报错，而是静默成功但什么都没改。
/// 用 MockClient 断言发出去的 method / path / body。
void main() {
  late List<http.Request> requests;
  late Map<String, Object?> nextBody;
  late int nextStatus;
  late Api api;

  http.Response json(Object value, [int status = 200]) => http.Response.bytes(
        utf8.encode(jsonEncode(value)),
        status,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );

  setUp(() {
    requests = [];
    nextBody = {};
    nextStatus = 200;
    final client = ApiClient(
      baseUrl: 'http://127.0.0.1:8787',
      client: MockClient((req) async {
        requests.add(req);
        return json(nextBody, nextStatus);
      }),
    );
    // 会话与 CSRF 令牌正常由登录时从 Set-Cookie 捕获；这里直接喂给
    // 客户端，否则写请求会被 _requireCsrf 本地拦下。
    client.restoreSession({'cookie.tdc_session': 's', 'csrf': 'c'});
    api = Api(client);
  });

  test('修改密码 POST /me/password 带 currentPassword 与 newPassword', () async {
    await api.changePassword(currentPassword: 'old-password-1', newPassword: 'new-password-1');
    expect(requests, hasLength(1));
    final r = requests.single;
    expect(r.method, 'POST');
    expect(r.url.path, '/api/v1/me/password');
    final body = jsonDecode(r.body) as Map<String, dynamic>;
    expect(body['currentPassword'], 'old-password-1');
    expect(body['newPassword'], 'new-password-1');
  });

  test('旧密码错误是 400 而不是 401，不触发会话失效', () async {
    nextStatus = 400;
    nextBody = {
      'code': 'account.password_mismatch',
      'message': '当前密码不正确',
      'fields': {'currentPassword': '不正确'},
    };
    try {
      await api.changePassword(currentPassword: 'wrong', newPassword: 'new-password-1');
      fail('应当抛出 ApiException');
    } on ApiException catch (e) {
      expect(e.status, 400);
      expect(e.isUnauthorized, isFalse);
      expect(e.code, 'account.password_mismatch');
    }
  });

  test('删除项目 DELETE /projects/{id}?version=，version 走查询参数', () async {
    await api.deleteProject('p1', version: 4);
    final r = requests.single;
    expect(r.method, 'DELETE');
    expect(r.url.path, '/api/v1/projects/p1');
    expect(r.url.queryParameters['version'], '4');
    expect(r.body, isEmpty);
  });

  test('有任务的项目删除返回 409 project.not_empty，message 可直出', () async {
    nextStatus = 409;
    nextBody = {
      'code': 'project.not_empty',
      'message': '项目下还有 2 个任务和 0 个子项目，需要先迁出',
    };
    try {
      await api.deleteProject('p1', version: 4);
      fail('应当抛出 ApiException');
    } on ApiException catch (e) {
      expect(e.isConflict, isTrue);
      expect(e.code, 'project.not_empty');
      expect(e.message, contains('2 个任务'));
    }
  });

  test('延后提醒 POST /reminders/{id}/snooze，until 为 UTC RFC 3339', () async {
    final until = DateTime.utc(2026, 12, 24, 1, 0, 0);
    await api.snoozeReminder('r1', until: until);
    final r = requests.single;
    expect(r.method, 'POST');
    expect(r.url.path, '/api/v1/reminders/r1/snooze');
    final body = jsonDecode(r.body) as Map<String, dynamic>;
    expect(body['until'], '2026-12-24T01:00:00Z');
  });

  test('本地时间转成 UTC 后再提交', () async {
    final local = DateTime(2026, 12, 24, 9, 0);
    await api.snoozeReminder('r1', until: local);
    final body = jsonDecode(requests.single.body) as Map<String, dynamic>;
    expect(body['until'], endsWith('Z'));
    expect(DateTime.parse(body['until'] as String).isUtc, isTrue);
    expect(
      DateTime.parse(body['until'] as String).toLocal(),
      local,
      reason: '延后到本地 09:00 必须落成同一个绝对时刻',
    );
  });

  test('取消延后传空串而不是 null', () async {
    await api.snoozeReminder('r1');
    final body = jsonDecode(requests.single.body) as Map<String, dynamic>;
    expect(body.containsKey('until'), isTrue);
    expect(body['until'], '');
  });

  test('提醒发送历史 GET /tasks/{id}/reminder-jobs 并解析状态与错误', () async {
    nextBody = {
      'items': [
        {
          'id': 'j1',
          'reminderId': 'r1',
          'fireAt': '2026-12-20T01:00:00Z',
          'channel': 'email',
          'state': 'failed',
          'attempts': 3,
          'lastError': 'smtp: 550 拒绝收件人',
        },
        {
          'id': 'j2',
          'reminderId': '',
          'fireAt': '2026-12-20T02:00:00Z',
          'channel': 'inapp',
          'state': 'canceled',
          'attempts': 1,
        },
      ],
    };
    final jobs = await api.reminderJobs('t1');
    expect(requests.single.url.path, '/api/v1/tasks/t1/reminder-jobs');
    expect(requests.single.url.queryParameters['limit'], '30');
    expect(jobs, hasLength(2));
    expect(jobs[0].state, ReminderJobState.failed);
    expect(jobs[0].lastError, 'smtp: 550 拒绝收件人');
    expect(jobs[0].attempts, 3);
    expect(jobs[0].isNudge, isFalse);
    expect(jobs[1].state, ReminderJobState.canceled);
    expect(jobs[1].isNudge, isTrue, reason: 'reminderId 为空是逾期催办作业');
    expect(jobs[1].lastError, isNull);
  });

  test('我的一天移出返回整份首页，不额外再发一次 GET', () async {
    nextBody = {
      'date': '2026-12-20',
      'items': <Map<String, dynamic>>[],
      'scheduledCount': 0,
      'overdueCount': 0,
      'overdueTotal': 0,
      'hasMoreOverdue': false,
      'carriedOver': <Map<String, dynamic>>[],
    };
    final day = await api.myDayRemove('t1');
    expect(requests, hasLength(1), reason: '移出接口本身就返回整份首页');
    expect(requests.single.method, 'DELETE');
    expect(requests.single.url.path, '/api/v1/my-day/t1');
    expect(day.date, '2026-12-20');
  });

  test('手动加入今天 POST /my-day/pick 带 taskId', () async {
    nextBody = {
      'date': '2026-12-20',
      'items': <Map<String, dynamic>>[],
      'scheduledCount': 0,
      'overdueCount': 0,
      'overdueTotal': 0,
      'hasMoreOverdue': false,
      'carriedOver': <Map<String, dynamic>>[],
    };
    await api.pickToday('t9');
    final r = requests.single;
    expect(r.method, 'POST');
    expect(r.url.path, '/api/v1/my-day/pick');
    expect(jsonDecode(r.body)['taskId'], 't9');
  });

  group('Reminder 模型', () {
    test('解析 snoozedUntil 并判定延后中', () {
      final future = DateTime.now().add(const Duration(hours: 3)).toUtc();
      final r = Reminder.fromJson({
        'rule': {
          'id': 'r1',
          'triggerKind': 'at_time',
          'snoozedUntil': future.toIso8601String(),
          'channels': ['inapp'],
          'enabled': true,
          'version': 2,
        },
        'fire': {'nextFireAt': future.toIso8601String()},
      });
      expect(r.snoozedUntil, isNotNull);
      expect(r.isSnoozed, isTrue);
    });

    test('snoozedUntil 在过去不算延后中', () {
      final past = DateTime.now().subtract(const Duration(hours: 3)).toUtc();
      final r = Reminder.fromJson({
        'rule': {'id': 'r1', 'snoozedUntil': past.toIso8601String(), 'enabled': true},
      });
      expect(r.isSnoozed, isFalse);
    });

    test('没有 snoozedUntil 不算延后中', () {
      final r = Reminder.fromJson({'rule': {'id': 'r1', 'enabled': true}});
      expect(r.snoozedUntil, isNull);
      expect(r.isSnoozed, isFalse);
    });
  });
}
