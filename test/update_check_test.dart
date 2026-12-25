import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:todolistclient/app/app_state.dart';
import 'package:todolistclient/app/toast.dart';
import 'package:todolistclient/data/update_check.dart';
import 'package:todolistclient/features/connect/connect_page.dart';
import 'package:todolistclient/features/settings/settings_view.dart';

/// 客户端检查更新。
///
/// 锁住四件事：
///   1. 版本比较按数字段（0.10.0 > 0.9.0，不能字符串比）；
///   2. 四态互不冒充（有新版本 / 已是最新 / 预发布无从比对 / 查不到）；
///      预发布遇到同基础版本或更新的正式版报「有新版本」，只有领先于
///      所有正式版时才报 unsupported；
///   3. GitHub 加速源：归一化与拼 URL，请求确实走镜像前缀；
///   4. 设置页真实渲染并随状态显示结论。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Map<String, dynamic> releaseJson({
    String tag = 'v0.0.3',
    String? html,
    bool prerelease = false,
    bool draft = false,
    String body = '',
  }) =>
      {
        'tag_name': tag,
        'html_url': html ??
            'https://github.com/dreamstation625/ToDoListClient/releases/tag/$tag',
        'draft': draft,
        'prerelease': prerelease,
        'published_at': '2026-12-24T10:00:00Z',
        'body': body,
      };

  String atomXml(List<(String, String)> entries) {
    final buf = StringBuffer(
      '<?xml version="1.0" encoding="UTF-8"?>\n'
      '<feed xmlns="http://www.w3.org/2005/Atom">\n',
    );
    for (final (tag, updated) in entries) {
      buf.write('<entry>\n'
          '  <id>tag:github.com,2008:Repository/1480278462/$tag</id>\n'
          '  <updated>$updated</updated>\n'
          '  <link rel="alternate" type="text/html" '
          'href="https://github.com/dreamstation625/ToDoListClient/releases/tag/$tag"/>\n'
          '  <title>$tag</title>\n'
          '  <content type="html">&lt;h2&gt;$tag&lt;/h2&gt;</content>\n'
          '</entry>\n');
    }
    buf.write('</feed>');
    return buf.toString();
  }

  group('版本比较与归一化', () {
    test('按数字段比较：0.10.0 > 0.9.0，不是字符串比较', () {
      expect(
        isNewerVersion(parseVersionParts('0.10.0')!, parseVersionParts('0.9.0')!),
        isTrue,
      );
      expect(
        isNewerVersion(parseVersionParts('v0.0.2')!, parseVersionParts('v0.0.2')!),
        isFalse,
      );
      expect(
        isNewerVersion(parseVersionParts('0.0.2')!, parseVersionParts('0.0.10')!),
        isFalse,
      );
    });

    test('parseVersionParts 丢掉 v 前缀与 -pre 后缀', () {
      expect(parseVersionParts('v0.0.2-pre.8'), [0, 0, 2]);
      expect(parseVersionParts('0.0.2'), [0, 0, 2]);
      expect(parseVersionParts('dev-build'), isNull);
      expect(parseVersionParts(''), isNull);
    });

    test('预发布版本识别', () {
      expect(isPrereleaseVersion('v0.0.2-pre.8'), isTrue);
      expect(isPrereleaseVersion('v0.0.2-pre'), isTrue);
      expect(isPrereleaseVersion('v0.0.2-rc.1'), isTrue);
      expect(isPrereleaseVersion('v0.0.2'), isFalse);
    });

    test('加速源归一化：补协议、去尾斜杠、统一补一个 /', () {
      expect(normalizeMirror(''), '');
      expect(normalizeMirror('   '), '');
      expect(normalizeMirror('gh-proxy.com'), 'https://gh-proxy.com/');
      expect(normalizeMirror('https://gh-proxy.com'), 'https://gh-proxy.com/');
      expect(normalizeMirror('https://gh-proxy.com///'), 'https://gh-proxy.com/');
      expect(normalizeMirror('http://127.0.0.1:8080/mirror'), 'http://127.0.0.1:8080/mirror/');
    });

    test('加速源非法输入返回 null', () {
      expect(normalizeMirror('ftp://example.com'), isNull);
      expect(normalizeMirror('https://example.com/m?x=1'), isNull);
      expect(normalizeMirror('https://'), isNull);
      expect(normalizeMirror('https://example.com#frag'), isNull);
    });

    test('拼 URL：空加速源直连，否则前缀拼接', () {
      const raw = 'https://api.github.com/repos/a/b/releases/latest';
      expect(buildUpdateUrl(raw), raw);
      expect(buildUpdateUrl(raw, mirror: 'https://gh-proxy.com/'),
          'https://gh-proxy.com/https://api.github.com/repos/a/b/releases/latest');
    });
  });

  group('UpdateChecker', () {
    test('查到更新的正式版：status=update，带最新版与 Release 链接', () async {
      final requests = <Uri>[];
      final checker = UpdateChecker(
        client: MockClient((req) async {
          requests.add(req.url);
          return http.Response(
            jsonEncode(releaseJson(tag: 'v0.10.0', body: '# 标题\n- 新功能\n- 修问题')),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      final info = await checker.check('v0.9.0');
      expect(info.status, UpdateStatus.update);
      expect(info.available, isTrue);
      expect(info.latest, 'v0.10.0');
      expect(info.releaseUrl, contains('/releases/tag/v0.10.0'));
      expect(info.notes, '- 新功能\n- 修问题');
      expect(info.headline, '有新版本');
      expect(requests.single.host, 'api.github.com');
    });

    test('已是最新：status=latest', () async {
      final checker = UpdateChecker(
        client: MockClient((req) async => http.Response(
              jsonEncode(releaseJson(tag: 'v0.0.2')),
              200,
            )),
      );
      final info = await checker.check('v0.0.2');
      expect(info.status, UpdateStatus.latest);
      expect(info.available, isFalse);
      expect(info.latest, 'v0.0.2');
    });

    test('预发布遇到同基础版本的正式版：status=update（0.0.3-pre.12 → v0.0.3）', () async {
      final checker = UpdateChecker(
        client: MockClient((req) async => http.Response(
              jsonEncode(releaseJson(tag: 'v0.0.3')),
              200,
            )),
      );
      // 预发布不是正式版：上游正式版基础版本相同时，正式版就是可升级目标。
      final info = await checker.check('v0.0.3-pre.12');
      expect(info.status, UpdateStatus.update);
      expect(info.available, isTrue);
      expect(info.latest, 'v0.0.3');
      expect(info.releaseUrl, contains('/releases/tag/v0.0.3'));
    });

    test('预发布落后于更新的正式版：status=update（0.0.2-pre.8 → v0.0.3）', () async {
      final checker = UpdateChecker(
        client: MockClient((req) async => http.Response(
              jsonEncode(releaseJson(tag: 'v0.0.3')),
              200,
            )),
      );
      final info = await checker.check('v0.0.2-pre.8');
      expect(info.status, UpdateStatus.update);
      expect(info.available, isTrue);
      expect(info.latest, 'v0.0.3');
    });

    test('预发布领先于所有正式版：status=unsupported（0.0.3-pre.12 时上游最新正式版还是 v0.0.2）', () async {
      final checker = UpdateChecker(
        client: MockClient((req) async => http.Response(
              jsonEncode(releaseJson(tag: 'v0.0.2')),
              200,
            )),
      );
      final info = await checker.check('v0.0.3-pre.12');
      expect(info.status, UpdateStatus.unsupported);
      expect(info.available, isFalse);
      expect(info.latest, 'v0.0.2');
    });

    test('连不上：status=unavailable，不抛异常', () async {
      final checker = UpdateChecker(
        client: MockClient((req) async => http.Response('boom', 500)),
      );
      final info = await checker.check('v0.0.2');
      expect(info.status, UpdateStatus.unavailable);
      expect(info.headline, '暂时查不到更新');
    });

    test('/releases/latest 只有预发布时退回列表找最新正式版', () async {
      final checker = UpdateChecker(
        client: MockClient((req) async {
          if (req.url.path.endsWith('/releases/latest')) {
            return http.Response('{"message":"Not Found"}', 404);
          }
          return http.Response(
            jsonEncode([
              releaseJson(tag: 'v0.0.5-pre', prerelease: true),
              releaseJson(tag: 'v0.0.4'),
            ]),
            200,
          );
        }),
      );
      final info = await checker.check('v0.0.2');
      expect(info.status, UpdateStatus.update);
      expect(info.latest, 'v0.0.4');
    });

    test('走加速源：请求 URL 以镜像前缀开头', () async {
      final urls = <Uri>[];
      final checker = UpdateChecker(
        mirror: 'https://gh-proxy.com/',
        client: MockClient((req) async {
          urls.add(req.url);
          return http.Response(jsonEncode(releaseJson(tag: 'v0.0.1')), 200);
        }),
      );
      await checker.check('v0.0.2');
      expect(urls, isNotEmpty);
      expect(
        urls.first.toString(),
        startsWith('https://gh-proxy.com/https://api.github.com/'),
      );
    });

    test('API 全被限流（403）：退回 Atom 源仍能查到正式版', () async {
      final urls = <Uri>[];
      final checker = UpdateChecker(
        client: MockClient((req) async {
          urls.add(req.url);
          if (req.url.toString().contains('api.github.com')) {
            return http.Response(
              '{"message":"API rate limit exceeded"}',
              403,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response(atomXml([
            ('v0.0.4', '2026-12-25T05:36:17Z'),
            ('v0.0.4-pre', '2026-12-25T03:32:02Z'),
          ]), 200, headers: {'content-type': 'application/atom+xml'});
        }),
      );
      final info = await checker.check('v0.0.4-pre');
      expect(info.status, UpdateStatus.update);
      expect(info.latest, 'v0.0.4');
      expect(info.releaseUrl, contains('/releases/tag/v0.0.4'));
      expect(urls.any((u) => u.path.endsWith('/releases.atom')), isTrue);
    });

    test('Atom 源：跳过预发布条目找最新正式版', () async {
      final checker = UpdateChecker(
        client: MockClient((req) async {
          if (req.url.toString().contains('api.github.com')) {
            return http.Response('forbidden', 403);
          }
          return http.Response(atomXml([
            ('v0.0.5-pre', '2026-12-26T00:00:00Z'),
            ('v0.0.4', '2026-12-25T05:36:17Z'),
            ('v0.0.3', '2026-12-25T01:39:05Z'),
          ]), 200);
        }),
      );
      final info = await checker.check('v0.0.2');
      expect(info.status, UpdateStatus.update);
      expect(info.latest, 'v0.0.4');
    });

    test('API 与 Atom 都失败：status=unavailable', () async {
      final checker = UpdateChecker(
        client: MockClient((req) async => http.Response('err', 403)),
      );
      final info = await checker.check('v0.0.4-pre');
      expect(info.status, UpdateStatus.unavailable);
    });

    test('parseLatestStableFromAtom 无正式版条目返回 null', () {
      expect(parseLatestStableFromAtom(atomXml([('v0.0.4-pre', '')])), isNull);
    });

    test('加速源为空时直连官方地址', () async {
      final urls = <Uri>[];
      final checker = UpdateChecker(
        client: MockClient((req) async {
          urls.add(req.url);
          return http.Response(jsonEncode(releaseJson(tag: 'v0.0.1')), 200);
        }),
      );
      await checker.check('v0.0.2');
      expect(urls.first.host, 'api.github.com');
    });

    test('结果缓存：1 小时内不重复请求，force 才重查', () async {
      var hits = 0;
      final checker = UpdateChecker(
        client: MockClient((req) async {
          hits++;
          return http.Response(jsonEncode(releaseJson(tag: 'v0.0.2')), 200);
        }),
      );
      await checker.check('v0.0.2');
      await checker.check('v0.0.2');
      expect(hits, 1);
      await checker.check('v0.0.2', force: true);
      expect(hits, 2);
    });
  });

  group('AppState 与设置页', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('setUpdateMirror 归一化并落盘；非法值返回 false 且不改状态', () async {
      final state = AppState();
      addTearDown(state.dispose);

      expect(await state.setUpdateMirror('gh-proxy.com'), isTrue);
      expect(state.updateMirror, 'https://gh-proxy.com/');
      expect(state.updateChecker.mirror, 'https://gh-proxy.com/');
      expect((await SharedPreferences.getInstance()).getString('client.updateMirror'),
          'https://gh-proxy.com/');

      expect(await state.setUpdateMirror('ftp://bad'), isFalse);
      expect(state.updateMirror, 'https://gh-proxy.com/', reason: '非法值不该覆盖已有配置');
    });

    test('boot 读回加速源', () async {
      SharedPreferences.setMockInitialValues(
          {'client.updateMirror': 'https://mirror.example/'});
      final state = AppState();
      addTearDown(state.dispose);
      await state.loadUpdateMirror();
      expect(state.updateMirror, 'https://mirror.example/');
      expect(state.updateChecker.mirror, 'https://mirror.example/');
    });

    testWidgets('设置页：检查更新区显示当前版本与结果', (tester) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final state = AppState();
      addTearDown(state.dispose);
      state.debugSetClientVersion('v0.0.2');
      state.updateChecker.client = MockClient((req) async => http.Response(
            jsonEncode(releaseJson(tag: 'v0.0.3', body: '- 新版本带来 X')),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ));

      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: SettingsView(state: state, toast: ToastCenter()))),
      );
      await tester.pump();

      expect(find.text('检查更新'), findsWidgets);
      expect(find.text('当前 v0.0.2'), findsOneWidget);

      await tester.tap(find.widgetWithText(GhostButton, '检查更新'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('有新版本'), findsOneWidget);
      expect(find.textContaining('v0.0.3'), findsWidgets);
      expect(find.textContaining('新版本带来 X'), findsOneWidget);
    });
  });
}
