import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 本机持久化。
///
/// 两类数据分开存，因为它们的敏感程度不同：
///   - **会话**（Cookie、CSRF）进系统安全存储。Android 走 Keystore，
///     Windows 走 DPAPI。绝不写 SharedPreferences。
///   - **界面偏好与非敏感缓存**（主题、上次的实例地址、列表快照）
///     留在 SharedPreferences，出问题可以直接清掉而不必重新登录。
///
/// 实例地址按文档第 4 节要求做单实例隔离：同一台设备一次只用一个
/// 活动实例，切换后原实例的数据立即不再显示。所以会话按
/// 「归一化地址 + 账号」为键，不是全局一份。
class LocalStore {
  LocalStore({FlutterSecureStorage? secure, SharedPreferences? prefs})
      : _secure = secure ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(encryptedSharedPreferences: true),
            ),
        _prefs = prefs;

  final FlutterSecureStorage _secure;
  SharedPreferences? _prefs;

  Future<SharedPreferences> get prefs async => _prefs ??= await SharedPreferences.getInstance();

  static const _kLastBaseUrl = 'client.lastBaseUrl';
  static const _kTheme = 'client.theme';
  static const _kCalendarSync = 'client.calendarSync';

  /* --- 实例地址 ------------------------------------------------------- */

  Future<String?> readLastBaseUrl() async => (await prefs).getString(_kLastBaseUrl);

  Future<void> saveLastBaseUrl(String url) async {
    await (await prefs).setString(_kLastBaseUrl, url);
  }

  /* --- 系统日历同步开关 ------------------------------------------------ */

  /// 默认关闭。写用户日历是需要明确同意的动作，不能因为「有权限就同步」。
  Future<bool> readCalendarSync() async =>
      (await prefs).getBool(_kCalendarSync) ?? false;

  Future<void> saveCalendarSync(bool enabled) async {
    await (await prefs).setBool(_kCalendarSync, enabled);
  }

  /* --- 主题 ----------------------------------------------------------- */

  /// light / dark / system。
  Future<String> readThemeMode() async => (await prefs).getString(_kTheme) ?? 'system';

  Future<void> saveThemeMode(String mode) async {
    await (await prefs).setString(_kTheme, mode);
  }

  /* --- 会话 ----------------------------------------------------------- */

  /// 安全存储的键。地址里可能有 `/`、`:` 这类字符，做一次编码，
  /// 否则会被实现当成嵌套路径处理。
  String _sessionKey(String baseUrl, String username) =>
      'session:${Uri.encodeComponent(baseUrl)}:${Uri.encodeComponent(username)}';

  Future<Map<String, String>?> readSession(String baseUrl, String username) async {
    final raw = await _secure.read(key: _sessionKey(baseUrl, username));
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return decoded.map((k, v) => MapEntry('$k', '$v'));
    } on FormatException {
      // 存储内容损坏时当作没有会话，走重新登录。比抛异常打断启动好。
      return null;
    }
  }

  Future<void> saveSession(String baseUrl, String username, Map<String, String> data) async {
    await _secure.write(key: _sessionKey(baseUrl, username), value: jsonEncode(data));
  }

  Future<void> clearSession(String baseUrl, String username) async {
    await _secure.delete(key: _sessionKey(baseUrl, username));
  }

  /// 当前实例下记住的用户名，用于登录页预填。
  String _userKey(String baseUrl) => 'user:${Uri.encodeComponent(baseUrl)}';

  Future<String?> readLastUser(String baseUrl) async =>
      (await prefs).getString(_userKey(baseUrl));

  Future<void> saveLastUser(String baseUrl, String username) async {
    await (await prefs).setString(_userKey(baseUrl), username);
  }
}

/// 地址归一化。
///
/// 设备上同一个实例可能被输入成 `http://192.168.1.5:8081`、
/// `http://192.168.1.5:8081/`、`HTTP://192.168.1.5:8081` 三种写法。
/// 不归一化会导致「同一实例存了三份会话、切换时互相看不见」。
class BaseUrl {
  const BaseUrl._(this.value, this.origin);

  /// 完整前缀，不含尾斜杠。路径都拼在它后面。
  final String value;

  /// 协议 + 主机 + 端口，用于判断「是不是同一个实例」。
  final String origin;

  bool get isHttps => value.startsWith('https://');

  /// 解析用户输入。返回 null 表示无法识别为可用地址。
  static BaseUrl? tryParse(String input) {
    var s = input.trim();
    if (s.isEmpty) return null;

    // 允许只输 `192.168.1.5:8081`，按最常见的情况补 http。
    // 不默认 https：自建实例大多没有证书，猜 https 会连不上。
    if (!s.contains('://')) s = 'http://$s';

    final uri = Uri.tryParse(s);
    if (uri == null || uri.host.isEmpty) return null;
    if (uri.scheme != 'http' && uri.scheme != 'https') return null;

    // 去掉尾斜杠，但保留反代子路径（`https://host/todo` 是有意义的）。
    var path = uri.path;
    while (path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    final origin = '${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}';
    final value = '$origin$path';
    return BaseUrl._(value, origin);
  }

  @override
  String toString() => value;
}

/// 读取平台名，用于设置页显示与日志。
String get platformName {
  if (Platform.isAndroid) return 'Android';
  if (Platform.isWindows) return 'Windows';
  if (Platform.isIOS) return 'iOS';
  return Platform.operatingSystem;
}
