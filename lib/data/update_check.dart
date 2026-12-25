import 'dart:convert';

import 'package:http/http.dart' as http;

/// 检查客户端自身是否有新版本。
///
/// 数据来源是发布仓库的 GitHub Releases API（公开仓库，匿名可读）。
/// 与 ToDoListCloud 的 `internal/update` 同一套判断口径：
///
///   - **四态而不是一个布尔位**：「已是最新」「查不到」「有新版本」
///     「无从比对（预发布/dev 构建）」性质完全不同，混用会让界面说假话
///     （把「连不上」说成「已是最新」）。见 [UpdateStatus]。
///   - **版本比较按数字段**，不能字符串比较：`0.10.0` 比 `0.9.0` 新。
///   - **失败安静**：检查是附带动作，失败不弹错误，只在面板里如实说
///     「查不到」。
///   - **结果缓存**：成功缓存 1 小时、失败缓存 5 分钟（`UpdateChecker`
///     内部），避免每次打开设置页都去打 GitHub。
class UpdateInfo {
  const UpdateInfo({
    required this.status,
    required this.current,
    this.latest,
    this.releaseUrl,
    this.releasesUrl,
    this.publishedAt,
    this.notes,
    this.checkedAt,
  });

  final UpdateStatus status;

  /// 当前运行的版本号，原样回显（如 `v0.0.2-pre.8`）。
  final String current;

  /// 上游最新的**正式版** tag（如 `v0.0.3`）。查不到时为 null。
  final String? latest;

  /// 有新版本时的 Release 页面地址。
  final String? releaseUrl;

  /// 发行历史页地址（恒有值，查不到时给用户一个出口）。
  final String? releasesUrl;

  final DateTime? publishedAt;

  /// 新版本的发布说明（已裁剪为简短摘要）。
  final String? notes;

  /// 这份数据是什么时候取到的（命中缓存时是上次抓取时刻）。
  final DateTime? checkedAt;

  bool get available => status == UpdateStatus.update;

  /// 界面上的一句话结论。四种状态互不冒充。
  String get headline => switch (status) {
        UpdateStatus.update => '有新版本',
        UpdateStatus.latest => '已是最新版本',
        UpdateStatus.unsupported => '当前是预发布构建',
        UpdateStatus.unavailable => '暂时查不到更新',
      };
}

enum UpdateStatus {
  /// 存在比当前更新的正式版；预发布构建遇到同基础版本或更高的正式版也算。
  update,

  /// 已是最新正式版。
  latest,

  /// 当前是预发布/dev 构建，且上游还没有不低于它的正式版——没有可比的基准。
  unsupported,

  /// 查不到：没连上 GitHub、被墙、仓库没有正式发布等。
  unavailable,
}

/// GitHub 加速源。
///
/// 国内直连 `api.github.com` 经常超时或被墙，用户可在设置页配置
/// 加速地址。加速源是「前缀 + 原始 GitHub URL」的形式：
///   - 镜像地址：`https://gh-proxy.com/`
///   - 配置后的请求地址：`https://gh-proxy.com/https://api.github.com/...`
///
/// 空字符串表示直连官方地址。
///
/// 输入会做归一化：补协议（缺协议默认 https）、去尾斜杠、必须带路径后的
/// 最后一个 `/`（存成 `https://host/` 形式，拼 URL 时不会再补）。不合法
/// （非 http/https、空主机）返回 null，设置页提示并拒绝保存。
String? normalizeMirror(String input) {
  var s = input.trim();
  if (s.isEmpty) return '';
  if (!s.contains('://')) s = 'https://$s';
  final uri = Uri.tryParse(s);
  if (uri == null || uri.host.isEmpty) return null;
  if (uri.scheme != 'http' && uri.scheme != 'https') return null;
  if (uri.hasQuery || uri.hasFragment) return null;
  // 去尾斜杠再统一补一个，保证拼 URL 时直接接原地址。
  var path = uri.path;
  while (path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  final origin = '${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}';
  return '$origin$path/';
}

/// 由加速源与原始地址拼出实际请求地址。mirror 为空表示直连。
String buildUpdateUrl(String baseUrl, {String? mirror}) {
  final m = mirror == null ? '' : mirror.trim();
  if (m.isEmpty) return baseUrl;
  return '$m$baseUrl';
}

/// 版本比较：取主版本三段（`0.0.2-pre.8` → `0.0.2`）。
///
/// 预发布后缀不参与比较——预发布与正式版不互为基准。
/// 认不出的版本（`dev` 等）返回 null。
List<int>? parseVersionParts(String? raw) {
  var v = (raw ?? '').trim();
  if (v.startsWith('v') || v.startsWith('V')) v = v.substring(1);
  if (v.isEmpty) return null;
  final i = v.indexOf(RegExp(r'[-+]'));
  if (i >= 0) v = v.substring(0, i);
  final parts = v.split('.');
  if (parts.length < 2) return null;
  final out = <int>[];
  for (final p in parts) {
    final n = int.tryParse(p);
    if (n == null) return null;
    out.add(n);
  }
  return out;
}

/// a 是否严格大于 b（都必须是 [parseVersionParts] 的结果）。
bool isNewerVersion(List<int> a, List<int> b) {
  final n = a.length > b.length ? a.length : b.length;
  for (var i = 0; i < n; i++) {
    final av = i < a.length ? a[i] : 0;
    final bv = i < b.length ? b[i] : 0;
    if (av != bv) return av > bv;
  }
  return false;
}

/// 判断当前版本是否预发布（带 `-pre` 或 `-rc` 等后缀）。
bool isPrereleaseVersion(String? raw) {
  final v = (raw ?? '').trim();
  return RegExp(r'-[0-9A-Za-z]').hasMatch(v);
}

/// GitHub Releases 响应里的一个条目（只读需要的字段）。
class GitHubRelease {
  const GitHubRelease({
    required this.tagName,
    required this.htmlUrl,
    required this.draft,
    required this.prerelease,
    this.body,
    this.publishedAt,
  });

  final String tagName;
  final String htmlUrl;
  final bool draft;
  final bool prerelease;
  final String? body;
  final DateTime? publishedAt;
}

const _ownerRepo = 'dreamstation625/ToDoListClient';

/// 官方 Releases API 顺序：先 `/releases/latest`，不返回再退到 `/releases`。
///
/// `/latest` 只给「最新正式版」，仓库里只有预发布时返回 404；
/// `/releases` 列表则可用于找「最新的非 draft 正式版」。两条路径都走
/// 同一个可配置的加速源前缀。
///
/// **再退一层 Atom**：`api.github.com` 匿名限流（60 次/小时/IP，共享出口
/// 很常见）会直接返回 403，这时两个 API 地址都拿不到数据，界面只剩
/// 「暂时查不到更新」——明明 `github.com` 本身是通的。`releases.atom`
/// 是 GitHub Releases 的公开 Atom 源（不占 API 配额、直连与镜像都能访问），
/// 只当 API 全部失败时才用，作为最后兜底。
class UpdateChecker {
  UpdateChecker({
    http.Client? client,
    this.mirror = '',
    DateTime Function()? now,
  })  : _http = client ?? http.Client(),
        _now = now ?? DateTime.now;

  /// 测试里可替换成 MockClient。
  http.Client _http;

  set client(http.Client c) => _http = c;

  final DateTime Function() _now;

  /// 当前生效的加速源（空表示直连官方）。
  String mirror;

  UpdateInfo? _cached;
  DateTime? _cachedAt;

  static const _ttl = Duration(hours: 1);
  static const _failBackoff = Duration(minutes: 5);
  static const _timeout = Duration(seconds: 10);
  static const _releasesUrl =
      'https://github.com/$_ownerRepo/releases';

  /// 检查更新。current 是应用内显示的版本号（如 `v0.0.2-pre.8`）。
  ///
  /// 永远返回一个 [UpdateInfo]，不抛异常——失败折叠成
  /// [UpdateStatus.unavailable]。
  Future<UpdateInfo> check(String? current, {bool force = false}) async {
    final cur = current?.trim() ?? '';
    final curParts = parseVersionParts(cur);
    if (curParts == null) {
      return _cached = UpdateInfo(
        status: UpdateStatus.unsupported,
        current: cur,
        releasesUrl: _releasesUrl,
        checkedAt: _now(),
      );
    }

    final now = _now();
    if (!force && _cached != null && _cachedAt != null) {
      final age = now.difference(_cachedAt!);
      final life = _cached!.status == UpdateStatus.unavailable ? _failBackoff : _ttl;
      if (age < life) return _cached!;
    }
    _cachedAt = now;

    final release = await _fetchLatestStable();
    if (release == null) {
      return _cached = UpdateInfo(
        status: UpdateStatus.unavailable,
        current: cur,
        releasesUrl: _releasesUrl,
        checkedAt: now,
      );
    }
    final latestParts = parseVersionParts(release.tagName);
    if (latestParts == null) {
      return _cached = UpdateInfo(
        status: UpdateStatus.unavailable,
        current: cur,
        releasesUrl: _releasesUrl,
        checkedAt: now,
      );
    }

    // 预发布构建（带 -pre/-rc 的当前版本）：
    //   - 上游正式版的基础版本 ≥ 当前基础版本（如 0.0.3-pre.12 → v0.0.3）：
    //     正式版就是可升级的目标，报「有新版本」——预发布不等于正式版；
    //   - 当前预发布领先于所有正式版（如 0.0.3-pre.12 时上游最新正式版
    //     还是 0.0.2）：没有可比的基准，不能断言「已是最新」，报 unsupported。
    final pre = isPrereleaseVersion(cur);
    if (pre && isNewerVersion(curParts, latestParts)) {
      return _cached = UpdateInfo(
        status: UpdateStatus.unsupported,
        current: cur,
        latest: release.tagName,
        releasesUrl: _releasesUrl,
        checkedAt: now,
      );
    }

    if (!pre && !isNewerVersion(latestParts, curParts)) {
      return _cached = UpdateInfo(
        status: UpdateStatus.latest,
        current: cur,
        latest: release.tagName,
        releasesUrl: _releasesUrl,
        checkedAt: now,
      );
    }

    return _cached = UpdateInfo(
      status: UpdateStatus.update,
      current: cur,
      latest: release.tagName,
      releaseUrl: release.htmlUrl,
      releasesUrl: _releasesUrl,
      publishedAt: release.publishedAt,
      notes: summarizeNotes(release.body),
      checkedAt: now,
    );
  }

  /// 取最新正式版。`/releases/latest` 优先，404/失败时退到列表里找。
  Future<GitHubRelease?> _fetchLatestStable() async {
    final headers = {
      'Accept': 'application/vnd.github+json',
      'User-Agent': 'todolistclient-update-check',
      'X-GitHub-Api-Version': '2022-11-28',
    };
    final latestUrl = buildUpdateUrl(
      'https://api.github.com/repos/$_ownerRepo/releases/latest',
      mirror: mirror,
    );
    final fromLatest = await _getJson(latestUrl, headers);
    final direct = _parseRelease(fromLatest, onlyStable: true);
    if (direct != null) return direct;

    final listUrl = buildUpdateUrl(
      'https://api.github.com/repos/$_ownerRepo/releases?per_page=20',
      mirror: mirror,
    );
    final list = await _getJson(listUrl, headers);
    if (list is List) {
      for (final e in list) {
        if (e is! Map) continue;
        final r = _parseRelease(e.map((k, v) => MapEntry('$k', v)), onlyStable: true);
        if (r != null) return r;
      }
    }
    // API 全部失败（典型是匿名限流 403）时退到 Atom 源。
    return _fetchLatestFromAtom();
  }

  Future<Object?> _getJson(String url, Map<String, String> headers) async {
    try {
      final resp = await _http.get(Uri.parse(url), headers: headers).timeout(_timeout);
      if (resp.statusCode != 200) return null;
      return jsonDecode(utf8.decode(resp.bodyBytes));
    } catch (_) {
      return null;
    }
  }

  /// 兜底：从 GitHub Releases 的 Atom 源找最新正式版。
  ///
  /// Atom 的 `<entry>` 每项有 `<title>`（tag）与 `<link href=.../tag/...>`；
  /// 预发布条目没有单独标记，只能按 tag 是否带 `-pre`/`-rc` 这类后缀排除，
  /// 因此和 API 路径共用 [isPrereleaseVersion] 同一个判据。
  Future<GitHubRelease?> _fetchLatestFromAtom() async {
    final url = buildUpdateUrl(
      'https://github.com/$_ownerRepo/releases.atom',
      mirror: mirror,
    );
    try {
      final resp = await _http.get(
        Uri.parse(url),
        headers: {'User-Agent': 'todolistclient-update-check', 'Accept': 'application/atom+xml'},
      ).timeout(_timeout);
      if (resp.statusCode != 200) return null;
      return parseLatestStableFromAtom(utf8.decode(resp.bodyBytes));
    } catch (_) {
      return null;
    }
  }

  GitHubRelease? _parseRelease(Object? raw, {required bool onlyStable}) {
    if (raw is! Map) return null;
    final m = raw.map((k, v) => MapEntry('$k', v));
    final tag = (m['tag_name'] as String?)?.trim() ?? '';
    if (tag.isEmpty) return null;
    final draft = m['draft'] == true;
    final pre = m['prerelease'] == true || isPrereleaseVersion(tag);
    if (draft) return null;
    if (onlyStable && pre) return null;
    final html = (m['html_url'] as String?)?.trim();
    return GitHubRelease(
      tagName: tag,
      htmlUrl: html ?? '$_releasesUrl/tag/${Uri.encodeComponent(tag)}',
      draft: draft,
      prerelease: pre,
      body: m['body'] as String?,
      publishedAt: DateTime.tryParse((m['published_at'] as String?) ?? ''),
    );
  }
}

/// 从 GitHub Releases 的 Atom XML 里找最新正式版。
///
/// 不用 XML 解析库：结构固定（`<entry>` 列表，每项有指向 `.../releases/tag/...`
/// 的 `<link>` 与 `<content type="html">`），手写提取足够，也避免为这个
/// 兜底路径引入依赖。预发布条目按 tag 后缀排除（与 API 路径同一个
/// [isPrereleaseVersion] 判据）。
GitHubRelease? parseLatestStableFromAtom(String xml) {
  final entries = RegExp(r'<entry>([\s\S]*?)</entry>').allMatches(xml);
  for (final m in entries) {
    final block = m.group(1) ?? '';
    final link = RegExp(r'<link[^>]*href="([^"]+)"').firstMatch(block)?.group(1);
    final id = RegExp(r'<id>([^<]+)</id>').firstMatch(block)?.group(1);
    var tag = '';
    if (link != null) {
      final i = link.indexOf('/releases/tag/');
      if (i >= 0) {
        tag = Uri.decodeComponent(link.substring(i + '/releases/tag/'.length));
      }
    }
    if (tag.isEmpty && id != null) {
      final slash = id.lastIndexOf('/');
      if (slash >= 0) tag = id.substring(slash + 1);
    }
    tag = tag.trim();
    if (tag.isEmpty) continue;
    if (isPrereleaseVersion(tag)) continue;

    final content = RegExp(r'<content[^>]*>([\s\S]*?)</content>')
            .firstMatch(block)
            ?.group(1) ??
        '';
    final text = content
        .replaceAll(RegExp(r'<[^>]+>'), ' ')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&amp;', '&');
    final updated = RegExp(r'<updated>([^<]+)</updated>').firstMatch(block)?.group(1);

    return GitHubRelease(
      tagName: tag,
      htmlUrl: link ??
          'https://github.com/$_ownerRepo/releases/tag/${Uri.encodeComponent(tag)}',
      draft: false,
      prerelease: false,
      body: text,
      publishedAt: DateTime.tryParse(updated ?? ''),
    );
  }
  return null;
}

/// 把 Release 说明裁剪成面板里显示的一小段：最多 4 行、每行 120 字。
String? summarizeNotes(String? body) {
  final lines = (body ?? '')
      .split(RegExp(r'\r?\n'))
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty && !l.startsWith('#'))
      .take(4)
      .map((l) => l.length > 120 ? '${l.substring(0, 120)}…' : l)
      .toList();
  if (lines.isEmpty) return null;
  return lines.join('\n');
}
