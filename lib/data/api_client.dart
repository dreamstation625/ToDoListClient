import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'dart:io';

import 'package:http/http.dart' as http;

/// 与 ToDoListCloud `/api/v1` 的唯一入口。
///
/// 三条约束决定了这一层的形状，任何一条漏掉都会在真机上变成怪问题：
///
/// 1. **Cookie 必须自己管。** 客户端不是浏览器，`Set-Cookie` 不会自动
///    保存与回发。会话 Cookie 是 HttpOnly 的，只能从响应头解析后存进
///    安全存储，再在每次请求的 `Cookie` 头里带上。
/// 2. **CSRF 走双提交。** 写请求要带 `X-CSRF-Token`，值取自 `tdc_csrf`
///    Cookie。它不能加密存——本来就要取出明文放进头里。
/// 3. **服务地址由用户输。** 所有路径都是相对路径拼在实例 baseUrl 之后，
///    这样反代挂在子路径（`https://host/todo/`）也能工作。
class ApiClient {
  ApiClient({required this.baseUrl, http.Client? client})
      : _http = client ?? http.Client();

  /// 归一化后的实例地址，不含尾斜杠。
  final String baseUrl;
  final http.Client _http;

  /// 会话 Cookie。key 是 Cookie 名，value 是原值。
  final Map<String, String> _cookies = {};

  String? _csrfToken;

  /// 当前实例的 CSRF 令牌。退出登录时清空。
  String? get csrfToken => _csrfToken;

  /// 把会话状态导出给安全存储。只导出这两个值，不导出账号密码。
  Map<String, String> exportSession() => {
        for (final e in _cookies.entries) 'cookie.${e.key}': e.value,
        if (_csrfToken != null) 'csrf': _csrfToken!,
      };

  /// 从安全存储恢复会话。
  void restoreSession(Map<String, String> saved) {
    for (final e in saved.entries) {
      if (e.key.startsWith('cookie.')) {
        _cookies[e.key.substring('cookie.'.length)] = e.value;
      } else if (e.key == 'csrf') {
        _csrfToken = e.value;
      }
    }
  }

  bool get hasSession => _cookies.isNotEmpty;

  void clearSession() {
    _cookies.clear();
    _csrfToken = null;
  }

  /// 发请求。
  ///
  /// [path] 是相对路径，例如 `/api/v1/tasks`。查询串由调用方拼好，
  /// 因为不同端点的参数差异太大，统一拼装反而容易漏。
  Future<ApiResponse> send(
    String method,
    String path, {
    Object? body,
    Duration timeout = const Duration(seconds: 20),
    bool raw = false,
  }) async {
    final uri = Uri.parse('$baseUrl$path');
    final request = http.Request(method, uri);

    if (body != null) {
      request.headers['Content-Type'] = 'application/json; charset=utf-8';
      request.bodyBytes = utf8.encode(jsonEncode(body));
    }
    _applySessionHeaders(request);

    http.StreamedResponse streamed;
    try {
      streamed = await _http.send(request).timeout(timeout);
    } on SocketException catch (e) {
      throw ApiException(
        status: 0,
        code: 'client.network',
        message: '无法连接服务：${e.message}',
      );
    } on HttpException catch (e) {
      throw ApiException(
        status: 0,
        code: 'client.network',
        message: '网络请求失败：${e.message}',
      );
    } on HandshakeException {
      throw const ApiException(
        status: 0,
        code: 'client.tls',
        message: '证书校验失败。若实例使用自签证书，请先在设置里确认地址。',
      );
    }

    _captureCookies(streamed.headers);

    if (raw) {
      return ApiResponse(
        status: streamed.statusCode,
        bytes: await streamed.stream.toBytes(),
        headers: streamed.headers,
      );
    }

    final text = await streamed.stream.bytesToString();
    return _decode(streamed.statusCode, text, streamed.headers);
  }

  /// 把响应体解成 [ApiResponse] 或抛出 [ApiException]。
  ///
  /// 抽出来给 [send] 与 [sendMultipart] 共用：上传失败时服务端同样
  /// 返回 `{code, message, fields}`，错误提示必须与普通请求一模一样，
  /// 否则用户会以为是两种不同的故障。
  ApiResponse _decode(int status, String text, Map<String, String> headers) {
    if (status == 204 || text.isEmpty) {
      if (status >= 400) {
        throw ApiException(
          status: status,
          code: 'internal.unexpected',
          message: '请求失败（HTTP $status）',
        );
      }
      return ApiResponse(status: status, data: null, headers: headers);
    }

    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      // 反代返回 HTML 错误页时走到这里。给一句能对上号的话，
      // 而不是把整页 HTML 塞进提示。
      throw ApiException(
        status: status,
        code: 'client.bad_response',
        message: '响应不是 JSON（HTTP $status），请检查服务地址与反向代理。',
      );
    }

    if (status >= 400) {
      final map = decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
      throw ApiException(
        status: status,
        code: (map['code'] as String?) ?? 'internal.unexpected',
        message: (map['message'] as String?) ?? '请求失败（HTTP $status）',
        fields: (map['fields'] as Map?)?.map((k, v) => MapEntry('$k', '$v')),
      );
    }

    return ApiResponse(status: status, data: decoded, headers: headers);
  }

  void _applySessionHeaders(http.Request request) {
    if (_cookies.isNotEmpty) {
      request.headers['Cookie'] =
          _cookies.entries.map((e) => '${e.key}=${e.value}').join('; ');
    }
    _requireCsrf(request);
  }

  /// 上传文件。
  ///
  /// 单独一个入口而不是让 [send] 兼容 multipart，原因有两个：
  ///
  /// 1. **不能设 `Content-Type`。** multipart 的 Content-Type 里带
  ///    `boundary`，必须由 `MultipartRequest` 自己生成。手写一个
  ///    `multipart/form-data` 会丢掉 boundary，服务端直接 400。
  /// 2. **上传可能要几十秒。** 默认 20 秒超时对一张照片勉强够，
  ///    对附件（上限由实例配置）不够，所以这里允许传更长的超时。
  ///
  /// 其余语义（Cookie、CSRF、错误解析）与 [send] 保持一致——共用
  /// 一套会话与错误处理，避免上传路径成为绕过 CSRF 的后门。
  Future<ApiResponse> sendMultipart(
    String method,
    String path, {
    required List<({String field, String filename, List<int> bytes})> files,
    Map<String, String> fields = const {},
    Duration timeout = const Duration(minutes: 2),
  }) async {
    final uri = Uri.parse('$baseUrl$path');
    final request = http.MultipartRequest(method, uri)
      ..fields.addAll(fields);
    for (final f in files) {
      request.files.add(http.MultipartFile.fromBytes(
        f.field,
        f.bytes,
        filename: f.filename,
      ));
    }

    // 只补 Cookie 与 CSRF，不碰 Content-Type：boundary 由 request 自己写。
    if (_cookies.isNotEmpty) {
      request.headers['Cookie'] =
          _cookies.entries.map((e) => '${e.key}=${e.value}').join('; ');
    }
    _requireCsrf(request);

    http.StreamedResponse streamed;
    try {
      streamed = await _http.send(request).timeout(timeout);
    } on SocketException catch (e) {
      throw ApiException(
        status: 0,
        code: 'client.network',
        message: '无法连接服务：${e.message}',
      );
    } on HttpException catch (e) {
      throw ApiException(
        status: 0,
        code: 'client.network',
        message: '上传失败：${e.message}',
      );
    } on TimeoutException {
      throw const ApiException(
        status: 0,
        code: 'client.timeout',
        message: '上传超时。文件可能较大，或网络较慢。',
      );
    }

    _captureCookies(streamed.headers);
    final text = await streamed.stream.bytesToString();
    return _decode(streamed.statusCode, text, streamed.headers);
  }

  /// 会下发令牌、因此自身不需要令牌的路径。用后缀匹配，
  /// 这样实例挂在反代子路径（`/todo/api/v1/sessions`）时也成立。
  static const _tokenIssuingPaths = ['/api/v1/sessions', '/api/v1/setup'];

  /// 解析 `Set-Cookie` 并并入会话。
  void _captureCookies(Map<String, String> headers) {
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() != 'set-cookie') continue;
      final parsed = parseSetCookie(entry.value);
      for (final c in parsed) {
        if (c.value.isEmpty) {
          _cookies.remove(c.name);
        } else {
          _cookies[c.name] = c.value;
        }
        if (c.name == 'tdc_csrf') _csrfToken = c.value.isEmpty ? null : c.value;
      }
    }
  }

  /// 写请求缺少 CSRF 令牌时直接拒绝，不发出去。
  ///
  /// 例外是登录与首启建号：这两个请求本身就是为了拿到令牌，
  /// 此前当然没有。它们的鉴权靠的是请求体里的密码。
  ///
  /// 之所以要在本地就拦下来：发出去会拿到 403「禁止访问」，
  /// 从这句话看不出是令牌没拿到，排查会绕很远。
  void _requireCsrf(http.BaseRequest request) {
    final method = request.method.toUpperCase();
    if (method == 'GET' || method == 'HEAD' || method == 'OPTIONS') return;
    if (_tokenIssuingPaths.any((p) => request.url.path.endsWith(p))) return;
    final token = _csrfToken;
    if (token == null || token.isEmpty) {
      throw const ApiException(
        status: 0,
        code: 'client.csrf_missing',
        message: '缺少 CSRF 令牌，请重新登录',
      );
    }
    request.headers['X-CSRF-Token'] = token;
  }

  void close() => _http.close();
}

class ApiResponse {
  const ApiResponse({required this.status, this.data, this.bytes, this.headers = const {}});

  final int status;
  final Object? data;
  final List<int>? bytes;
  final Map<String, String> headers;

  Map<String, dynamic> get asMap => (data as Map).cast<String, dynamic>();

  List<dynamic> get asList => data is List ? data as List : const [];
}

/// 带业务错误码的异常。
class ApiException implements Exception {
  const ApiException({
    required this.status,
    required this.code,
    required this.message,
    this.fields,
  });

  final int status;

  /// 形如 `领域.场景`，可用于分支处理，例如 `dependency.blocked`。
  final String code;
  final String message;

  /// 字段级错误，键是字段名。
  final Map<String, String>? fields;

  /// 会话失效。界面应回登录，而不是弹一个普通错误。
  bool get isUnauthorized => status == 401;

  /// 版本冲突。要保留用户输入并提示「已在别处修改」。
  bool get isConflict => status == 409;

  /// 连不上或证书问题。这类错误离线时很常见，不该当成异常上报。
  bool get isNetwork => status == 0;

  @override
  String toString() => message;
}

/// 一条 `Set-Cookie` 的 name/value。
@immutable
class SessionCookie {
  const SessionCookie(this.name, this.value);

  final String name;
  final String value;

  @override
  String toString() => '$name=$value';
}

/// 把一条 `Set-Cookie` 头拆成若干 Cookie。
///
/// 单独抽成顶层函数是为了能直接测——这个解析逻辑踩过真实的坑，
/// 而它错了的表现是「所有写操作都失败」，从界面完全看不出根因。
///
/// 实测中服务端返回的原文长这样：
///
///   tdc_session=...; Path=/; Expires=Fri, 01 Jan 2027 06:27:27 GMT;
///   HttpOnly; SameSite=Lax,tdc_csrf=...; Path=/; Expires=Fri, 01 Jan ...
///
/// 三个坑叠在一起：
///   1. 多条 Set-Cookie 被合并成一条，合并处的逗号**后面没有空格**；
///   2. `Expires` 的日期里本身含逗号（`Fri, 01 Jan`）；
///   3. 于是「按逗号切」和「按逗号加空格切」都会切错。
///
/// 解法：只认「逗号后紧跟 cookie 名=」的位置。日期里的逗号后面是
/// 空格加数字，不满足，因此不会被误切。
///
/// 只取 name=value：Path/Expires/HttpOnly/SameSite 对客户端没有意义——
/// 这里不是浏览器，没有 Cookie 域与过期策略要遵守，会话失效由 401 表达。
List<SessionCookie> parseSetCookie(String header) {
  // RFC 6265 的 token 字符集。这里不需要覆盖全部合法字符，
  // 取常用集合即可：cookie 名不会包含空格、分号或逗号。
  final boundary = RegExp(r",(?=[!#$%&'*+.^_0-9A-Za-z\-]+=)");
  final out = <SessionCookie>[];
  for (final part in header.split(boundary)) {
    final semi = part.indexOf(';');
    final pair = (semi >= 0 ? part.substring(0, semi) : part).trim();
    final eq = pair.indexOf('=');
    if (eq <= 0) continue;
    out.add(SessionCookie(pair.substring(0, eq).trim(), pair.substring(eq + 1).trim()));
  }
  return out;
}
