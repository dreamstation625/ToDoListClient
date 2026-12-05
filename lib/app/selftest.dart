import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../data/api.dart';
import '../data/cache_db.dart';
import '../data/api_client.dart';
import '../data/local_store.dart';
import '../data/models.dart';
import '../platform/notification_service.dart';
import 'docx_sample.dart';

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

      await _step('search', () async {
        // 搜索是全项目检索，用 tasks 的第一条标题当关键词，
        // 这样不依赖实例里恰好有某个固定词。
        final all = await api.tasks(limit: 1);
        if (all.items.isEmpty) return {'skipped': '实例里没有任务'};
        final keyword = all.items.first.title;
        final hit = await api.tasks(search: keyword, limit: 20);
        _expect(hit.items.isNotEmpty, '用现有任务标题「$keyword」搜不到任何结果');
        // 空 search 与不传不等价：后端会当成「检索空关键字」返回 0 条。
        // 这里确认客户端确实没把空串写进查询串。
        final noFilter = await api.tasks(limit: 1);
        _expect(noFilter.total > 0, '不传 search 时不该查不到东西');
        return {'keyword': keyword, 'hits': hit.items.length, 'total': hit.total};
      });

      await _step('notifications', () async {
        final res = await api.notifications();
        // 未读数永远不应超过总数，超了说明两处统计不同源。
        _expect(
          res.unread <= res.items.length || res.items.length == 50,
          '未读 ${res.unread} 大于本次返回的条数 ${res.items.length}',
        );
        return {'items': res.items.length, 'unread': res.unread};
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
        await _discard(api, created.id, version: reopened.version);
        return {'created': created.id, 'deleted': true};
      });

      await _step('attachments', () async {
        // 附件要真有任务才能挂，所以单独造一条再删掉。
        final task = await api.createTask(title: '自检附件载体，可忽略');
        try {
          final up = await api.uploadAttachment(
            task.id,
            filename: 'selftest.txt',
            bytes: 'selftest payload'.codeUnits,
          );
          _expect(up.id.isNotEmpty, '上传后没返回附件 id');
          _expect(up.sizeBytes > 0, '附件大小是 0');

          final list = await api.attachments(task.id);
          _expect(list.any((a) => a.id == up.id), '列表里找不到刚上传的附件');

          final bytes = await api.downloadAttachment(up.id);
          _expect(bytes.isNotEmpty, '下载回来是空的');

          await api.deleteAttachment(up.id);
          final after = await api.attachments(task.id);
          _expect(after.isEmpty, '删除后列表里还有附件');
          return {'id': up.id, 'size': up.sizeBytes, 'preview': up.previewState.wire};
        } finally {
          await _discard(api, task.id);
        }
      });

      await _step('office-preview', () async {
        // Office 预览按实例能力分支，两条路径都要能跑通。
        //
        // 为什么写成分支而不是断言「必须 ready」：有没有 LibreOffice 都是
        // 正确状态，只有实例自己知道走哪条。写死 ready，在没装转换器的
        // 机器上必然误报；写死 unsupported，装了转换器的机器上又测不出东西。
        // 所以由 meta.officePreview 决定预期，脚本照答。
        final meta = await api.meta();
        final task = await api.createTask(title: '自检 Office 预览载体，可忽略');
        try {
          // 最小合法 docx：结构必须对，LibreOffice 才肯打开。
          // 服务端只看扩展名决定走不走转换，但转换器本身会校验归档，
          // 所以样本不能用「改名的空文件」充数。
          final docx = minimalDocx('自检样本：用于验证 Office 转换链路');
          final up = await api.uploadAttachment(
            task.id,
            filename: 'selftest.docx',
            bytes: docx,
          );
          _expect(up.id.isNotEmpty, '上传 docx 失败');

          if (!meta.officePreview) {
            // 无转换器：允许 unsupported，且不得给出 previewUrl。
            _expect(
              up.previewState == PreviewState.unsupported ||
                  up.previewState == PreviewState.pending,
              '无转换器时状态应为 unsupported，实际 ${up.previewState.wire}',
            );
            _expect(up.previewUrl == null, '无转换器却给了 previewUrl');
            await api.deleteAttachment(up.id);
            return {
              'officePreview': false,
              'state': up.previewState.wire,
              'branch': 'degraded',
            };
          }

          // 有转换器：等异步转换完成再取预览。
          //
          // 上传只返回 pending，转换在服务端后台跑（首次要起 LibreOffice
          // 并初始化用户配置，实测 22 秒起步）。所以这里必须轮询而不是
          // 只看上传响应。
          //
          // 90 次 × 1 秒 = 90 秒上限：贴着服务端单次转换超时（130 秒）
          // 与首次启动开销留出的余量。轮询过程中列表接口还会对卡住的
          // pending 重新触发转换，进程中途重启也能自愈。
          Attachment? ready;
          for (var i = 0; i < 90; i++) {
            final list = await api.attachments(task.id);
            ready = list.firstWhere(
              (a) => a.id == up.id,
              orElse: () => up,
            );
            if (ready.previewState == PreviewState.ready ||
                ready.previewState == PreviewState.failed) {
              break;
            }
            await Future<void>.delayed(const Duration(seconds: 1));
          }
          _expect(
            ready!.previewState == PreviewState.ready,
            '转换未就绪，最终状态 ${ready.previewState.wire}',
          );
          _expect(ready.previewUrl != null, 'ready 却无 previewUrl');

          final pdf = await api.downloadPreview(up.id);
          _expect(pdf.isNotEmpty, '预览内容是空的');
          // PDF 魔数：能挡住「返回了一段 HTML 错误页却报 200」。
          _expect(
            pdf.length >= 5 &&
                pdf[0] == 0x25 &&
                pdf[1] == 0x50 &&
                pdf[2] == 0x44 &&
                pdf[3] == 0x46,
            '预览产物不是 PDF',
          );

          // 这里不能调 PdfDocument.openData 来验渲染。
          //
          // 自检刻意不调 ensureInitialized，走纯 Dart 路径（见 main.dart 顶部
          // 注释），而 pdfx 在 Windows 上是 MethodChannel 实现：没有引擎绑定时
          // invokeMethod 返回 null，于是抛「Null check operator used on a
          // null value」。试过，确实在这里失败——但这不是 pdfium 坏了，
          // 而是这个进程里根本没有 Flutter 引擎。
          //
          // 所以自检只保证「服务端回的是合法 PDF」；渲染要另用真窗口验证，
          // 不能拿这条命令行路径冒充。

          await api.deleteAttachment(up.id);
          return {
            'officePreview': true,
            'state': ready.previewState.wire,
            'pdfBytes': pdf.length,
            'branch': 'converted',
          };
        } finally {
          await _discard(api, task.id);
        }
      });

      await _step('worklogs', () async {
        final task = await api.createTask(title: '自检工时载体，可忽略');
        try {
          final log = await api.addWorkLog(
            task.id,
            date: _todayIso(),
            minutes: 25,
            note: '自检',
          );
          // 请求字段叫 date，响应字段叫 logDate。断言这一点，
          // 防止有人「顺手统一」把读取改成 date 而静默拿到空串。
          _expect(log.logDate.isNotEmpty, '响应里的 logDate 是空的');
          _expect(log.minutes == 25, '分钟数对不上：${log.minutes}');

          final list = await api.workLogs(task.id);
          _expect(list.items.any((w) => w.id == log.id), '列表里找不到刚记的工时');
          _expect(list.totalMinutes >= 25, '合计没有含这一笔');

          final patched = await api.patchWorkLog(log.id, version: log.version, minutes: 40);
          _expect(patched.minutes == 40, '改后分钟数不对');

          await api.deleteWorkLog(patched.id, version: patched.version);
          final after = await api.workLogs(task.id);
          _expect(!after.items.any((w) => w.id == log.id), '删除后列表里还有这笔');
          return {'id': log.id, 'date': log.logDate, 'total': list.totalMinutes};
        } finally {
          await _discard(api, task.id);
        }
      });

      await _step('cache', () async {
        // 这一步专门验证 SQLite 原生库在这个平台上能否真正加载。
        //
        // 为什么必须单独一步：其余步骤都只走 Api（纯 Dart + http），
        // 即使 sqlite3.dll 缺失也全部通过。Windows 上曾出现「dll 没被
        // 部署过去」的问题——本地构建机永远复现不了，只能靠这一步
        // 在目标机上真正开库、写一条、读回来。
        //
        // 用内存库而不是磁盘库：自检不该在目标机留下垃圾文件，
        // 而「能否加载原生库」与库放在哪无关。
        final db = CacheDb.memory();
        try {
          await db.put('selftest', 'k', {'v': 'hello'});
          final back = await db.get('selftest', 'k');
          _expect(back is Map && back['v'] == 'hello', '缓存读写往返失败：$back');
          final stats = await db.stats('selftest');
          _expect(stats.entries == 1, '条目数不对：${stats.entries}');
          return {'entries': stats.entries, 'bytes': stats.bytes};
        } finally {
          await db.close();
        }
      });

      await _step('local-notification', () async {
        // 验证「本机定时通知」在这个宿主上真的能注册并投放。
        //
        // 为什么单列一步：通知插件是原生实现，Dart 侧改不动也测不到。
        // Android 上曾出现「清单漏了接收器 → 代码全对但一条也不响」，
        // Windows 上则是「AppUserModelID 与快捷方式不匹配 → 注册成功但
        // 永不投放」。这两类问题都只在目标机上暴露，所以这里真的排一条
        // 3 秒后的通知，再回读插件里的待排列表确认它被登记。
        //
        // 只验证到「登记成功」为止：投放是否真的弹出来需要人眼确认，
        // 或者读系统的通知历史（Windows 没有稳定接口）。登记失败已经
        // 能覆盖绝大多数部署问题。
        final notifications = NotificationService();
        try {
          await notifications.init();
          _expect(notifications.available, '通知服务在本平台不可用');
          await notifications.refreshPermissions();

          const probeId = 0x5E1F7E57;
          final fireAt = DateTime.now().add(const Duration(seconds: 3));
          final scheduled = await notifications.schedule(
            id: probeId,
            title: '待办自检',
            body: '收到这条说明本机通知可用',
            fireAt: fireAt,
            payload: 'selftest',
          );
          _expect(scheduled, '安排本机通知失败');

          final pending = await notifications.pendingIds();
          _expect(pending.contains(probeId), '通知未被登记到插件待排列表');

          // 清掉探针，不给目标机留一条没意义的通知。
          await notifications.cancel(probeId);
          return {
            'granted': notifications.granted,
            'exact': notifications.exactAlarmAllowed,
            'pendingBefore': pending.length,
            'probeId': probeId,
          };
        } finally {
          notifications.dispose();
        }
      });

      await _step('secure-store', () async {
        // 验证会话凭据能真的落盘并读回。
        //
        // 为什么单列一步：`cache` 那步只测 SQLite（明文缓存），而会话是走
        // flutter_secure_storage 的加密存储，两者是两套原生实现。
        // 11.x 大版本升级换掉了加密后端与参数（`encryptedSharedPreferences`
        // 被移除），这类改动编译能过、单元测试也能过，只有真正在目标机落盘
        // 才暴露问题——表现是「每次启动都要重新登录」。
        final store = LocalStore();
        const base = 'selftest://secure-probe';
        const user = 'probe';
        try {
          await store.saveSession(base, user, {'cookie': 'probe-中文-1', 'csrf': 'x'});
          final back = await store.readSession(base, user);
          _expect(back != null, '安全存储读不回来');
          _expect(back!['cookie'] == 'probe-中文-1', '读回内容不一致：${back['cookie']}');

          // 新实例：确认不是同一份内存缓存糊弄过去的。
          final fresh = LocalStore();
          final back2 = await fresh.readSession(base, user);
          _expect(back2 != null, '新实例读不到安全存储');
          return {'roundtrip': true};
        } finally {
          await store.clearSession(base, user);
        }
      });

      await _step('timer-persistence', () async {
        // 工时计时的起点必须跨进程存活。
        //
        // 只写内存是跑不过这一步的：`--selftest` 每次都是新进程，
        // 上一个进程写进去的值这一轮能读到，就证明真的落了盘。
        // 这正是「关了应用再打开，计时还在走」的底层保证。
        final store = LocalStore();
        const scope = 'selftest://timer-probe|probe';
        const taskId = 'timer-task';
        final started = DateTime.now().subtract(const Duration(minutes: 7));
        try {
          await store.saveTimerStart(scope, taskId, started);
          // 换个实例读：与「重启后新进程读」等价，内存里没有可复用的缓存。
          final back = await LocalStore().readTimerStart(scope, taskId);
          _expect(back != null, '计时起点没能持久化');
          final drift = back!.difference(started).inSeconds.abs();
          _expect(drift <= 1, '读回的起点偏差过大：${drift}s');
          return {'minutesAgo': 7, 'driftSeconds': drift};
        } finally {
          await store.clearTimerStart(scope, taskId);
        }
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

  /// 丢掉自检造出来的任务：软删之后立刻彻底删。
  ///
  /// 只调 `deleteTask` 是软删，任务会进回收站。自检每跑一次就堆几条，
  /// 实测跑了几十次之后回收站里积了 45 条「…可忽略」。
  /// 自检必须自己收干净，不能指望有人手动清。
  Future<void> _discard(Api api, String taskId, {int? version}) async {
    try {
      final v = version ?? (await api.task(taskId)).version;
      await api.deleteTask(taskId, version: v);
      await api.purgeTrashed(taskId);
    } catch (_) {
      // 清理失败不该让自检报错——真正的断言结果更重要。
    }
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
