import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../data/api.dart';
import '../data/api_client.dart';
import '../data/models.dart';

/// 无人值守自检。
///
/// 用法：
///   todolistclient.exe --selftest --base=http://host:port --user=admin --pass=xxx --report=out.json
///
/// 为什么要有这个东西：客户端是 GUI 程序，验收时「能不能连上、能不能登录、
/// 我的一天有没有数据」这几件事只能靠人点。在只有远程 shell 的环境里
/// （CI、服务器、远端测试机）连截图都拿不到，就没法判断问题出在程序、
/// 网络还是服务端。
///
/// 这里把同样的动作在无界面下跑一遍，把每一步的耗时、HTTP 状态、
/// 解析出的条数写进 JSON。它是**诊断工具**，不替代界面验收——
/// 界面是否好看、动效是否顺，仍然要人看。
///
/// 刻意不碰 Flutter 绑定与安全存储：只用 `Api` + `ApiClient`（纯 Dart +
/// http）。这样它既能在 Flutter 进程里跑，也能被 `dart test` 直接调用。
class SelfTest {
  SelfTest({
    required this.baseUrl,
    required this.username,
    required this.password,
  });

  final String baseUrl;
  final String username;
  final String password;

  final _steps = <Map<String, Object?>>[];
  final _failures = <String>[];

  /// 逐步执行并把结果收集起来。任何一步失败都记录但不中断，
  /// 这样一次运行就能看到「哪些能用、哪些不能用」的全貌。
  Future<Map<String, Object?>> run() async {
    final client = ApiClient(baseUrl: baseUrl);
    final api = Api(client);
    final startedAt = DateTime.now();

    try {
      await _step('meta', () async {
        final meta = await api.meta();
        _expect(meta.apiVersion.isNotEmpty, 'apiVersion 为空');
        _expect(meta.timeZone.isNotEmpty, 'timeZone 为空');
        return {'version': meta.version, 'apiVersion': meta.apiVersion, 'timeZone': meta.timeZone};
      });

      await _step('setup', () async {
        final s = await api.setupState();
        return {'needsSetup': s.needsSetup, 'defaultUsername': s.defaultUsername};
      });

      await _step('login', () async {
        final account = await api.login(username, password);
        _expect(api.client.csrfToken?.isNotEmpty == true, '登录后没有拿到 CSRF 令牌');
        _expect(api.client.hasSession, '登录后没有会话 Cookie');
        return {
          'username': account.username,
          'timeZone': account.preferences.timeZone,
          'theme': account.preferences.theme,
        };
      });

      await _step('projects', () async {
        final list = await api.projects();
        final flat = _flatten(list);
        _expect(flat.any((p) => p.isInbox), '项目树里没有收件箱');
        return {'roots': list.length, 'total': flat.length};
      });

      await _step('my-day', () async {
        final day = await api.myDay();
        _expect(day.date.isNotEmpty, 'my-day 没返回日期');
        return {
          'date': day.date,
          'items': day.items.length,
          'overdue': day.overdueCount,
          'overdueTotal': day.overdueTotal,
          'carriedOver': day.carriedOver.length,
        };
      });

      await _step('tasks', () async {
        final page = await api.tasks(limit: 20);
        return {'total': page.total, 'returned': page.items.length};
      });

      await _step('calendar', () async {
        final today = _todayIso();
        final w = await api.calendar(
          from: today,
          to: _addDays(today, 7),
          timeZone: 'Asia/Shanghai',
        );
        _expect(w.today.isNotEmpty, 'calendar 没返回 today');
        // 落格依赖 startDateLocal，为空会让条目在界面上消失。
        final missing = w.items.where((e) => e.startDateLocal.isEmpty).length;
        _expect(missing == 0, '$missing 条日历条目缺少 startDateLocal');
        return {'items': w.items.length, 'truncated': w.truncated};
      });

      await _step('stats', () async {
        final to = _addDays(_todayIso(), 1);
        final from = _addDays(_todayIso(), -29);
        final s = await api.statsSummary(from: from, to: to);
        final t = await api.statsTrend(from: from, to: to, unit: 'week');
        _expect(t.buckets.isNotEmpty, '趋势桶为空（空桶应补 0 而不是整段缺失）');
        return {
          'total': s.total,
          'completed': s.completed,
          'overdue': s.overdue,
          'buckets': t.buckets.length,
        };
      });

      await _step('write-roundtrip', () async {
        // 写操作是 CSRF 链路最容易断的地方，单独验一次完整闭环。
        final created = await api.createTask(title: '自检临时任务，可忽略');
        _expect(created.id.isNotEmpty, '创建任务没返回 id');
        final done = await api.complete(created.id);
        _expect(done.status == TaskStatus.completed, '完成后状态不对');
        final reopened = await api.reopen(created.id);
        await api.deleteTask(created.id, version: reopened.version);
        return {'created': created.id, 'deleted': true};
      });

      await _step('logout', () async {
        await api.logout();
        return {'ok': true};
      });
    } finally {
      client.close();
    }

    final passed = _steps.where((s) => s['ok'] == true).length;
    return {
      'ok': _failures.isEmpty,
      'baseUrl': baseUrl,
      'username': username,
      'durationMs': DateTime.now().difference(startedAt).inMilliseconds,
      'passed': passed,
      'total': _steps.length,
      'failures': _failures,
      'steps': _steps,
      'platform': Platform.operatingSystem,
      'dart': Platform.version,
    };
  }

  Future<void> _step(String name, Future<Map<String, Object?>> Function() body) async {
    final sw = Stopwatch()..start();
    try {
      final detail = await body();
      _steps.add({
        'step': name,
        'ok': true,
        'ms': sw.elapsedMilliseconds,
        ...detail,
      });
    } on ApiException catch (e) {
      _failures.add('$name: HTTP ${e.status} ${e.code} ${e.message}');
      _steps.add({
        'step': name,
        'ok': false,
        'ms': sw.elapsedMilliseconds,
        'status': e.status,
        'code': e.code,
        'message': e.message,
      });
    } catch (e) {
      _failures.add('$name: $e');
      _steps.add({
        'step': name,
        'ok': false,
        'ms': sw.elapsedMilliseconds,
        'message': '$e',
      });
    }
  }

  void _expect(bool cond, String message) {
    if (!cond) throw StateError(message);
  }

  static List<Project> _flatten(List<Project> nodes) {
    final out = <Project>[];
    void walk(List<Project> list) {
      for (final p in list) {
        out.add(p);
        walk(p.children);
      }
    }

    walk(nodes);
    return out;
  }

  static String _todayIso() => _iso(DateTime.now());

  static String _addDays(String iso, int days) {
    final parts = iso.split('-');
    final d = DateTime(int.parse(parts[0]), int.parse(parts[1]), int.parse(parts[2]));
    return _iso(d.add(Duration(days: days)));
  }

  static String _iso(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
}

/// 从命令行参数里取出自检配置。没有 `--selftest` 时返回 null。
///
/// 参数写成 `--key=value` 而不是用 args 包：这里只有四个参数，
/// 引入一个依赖来解析它们不划算。
SelfTest? parseSelfTestArgs(List<String> args) {
  if (!args.contains('--selftest')) return null;

  String? get(String key) {
    for (final a in args) {
      if (a.startsWith('--$key=')) return a.substring(key.length + 3);
    }
    return null;
  }

  final base = get('base');
  final user = get('user');
  final pass = get('pass');
  if (base == null || user == null || pass == null) {
    stderr.writeln('自检需要 --base= --user= --pass= 三个参数');
    return null;
  }
  return SelfTest(baseUrl: base, username: user, password: pass);
}

/// 读 `--report=` 的路径。
String? reportPathFromArgs(List<String> args) {
  for (final a in args) {
    if (a.startsWith('--report=')) return a.substring('--report='.length);
  }
  return null;
}

/// 跑自检并把结果写到报告文件。
Future<void> runSelfTest(SelfTest test, {String? reportPath}) async {
  final result = await test.run();
  final text = const JsonEncoder.withIndent('  ').convert(result);

  // 输出到 stdout：从 cmd 直接运行时能看见。
  stdout.writeln(text);
  if (reportPath != null && reportPath.isNotEmpty) {
    await File(reportPath).writeAsString(text);
  }
}
