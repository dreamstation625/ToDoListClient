import 'dart:async';

import 'package:flutter/material.dart';

import '../data/api.dart';
import '../data/api_client.dart';
import '../data/local_store.dart';
import '../data/models.dart';

/// 会话状态机。
///
/// 状态不是「登录 / 未登录」两态，因为客户端还有一步「先填服务地址」。
/// 三态各有独立的界面：
///   - [SessionStage.connecting] 还没有可用实例，走连接页
///   - [SessionStage.signedOut]  实例已知但没登录，走登录页
///   - [SessionStage.ready]      有会话，走主界面
enum SessionStage { connecting, signedOut, ready }

/// 应用级状态。
///
/// 用 [ChangeNotifier] 而不是引状态管理框架：这里的状态边界很清楚
/// （一个实例、一个账号、一批缓存），框架带来的抽象在这个规模上
/// 只会让人多翻一层文件才能回答「这个值是谁改的」。
class AppState extends ChangeNotifier {
  AppState({LocalStore? store}) : _store = store ?? LocalStore();

  final LocalStore _store;

  SessionStage _stage = SessionStage.connecting;
  SessionStage get stage => _stage;

  BaseUrl? _baseUrl;
  BaseUrl? get baseUrl => _baseUrl;

  ApiClient? _apiClient;
  Api? _api;
  Api get api {
    final a = _api;
    if (a == null) {
      throw StateError('尚未连接实例，不能调用接口');
    }
    return a;
  }

  bool get hasApi => _api != null;

  InstanceMeta? _meta;
  InstanceMeta? get meta => _meta;

  SetupState? _setup;
  SetupState? get setup => _setup;

  Account? _account;
  Account? get account => _account;
  String? get username => _account?.username;

  /// 时区。所有日期展示与构造都读它，避免各处自己取系统时区。
  String get timeZone => _account?.preferences.timeZone ?? _meta?.timeZone ?? 'Asia/Shanghai';

  ThemeMode _themeMode = ThemeMode.system;
  ThemeMode get themeMode => _themeMode;

  /// 实例是否可用（能连上且 API 版本认得）。
  bool _reachable = false;
  bool get reachable => _reachable;

  String? _lastError;
  String? get lastError => _lastError;

  bool _busy = false;
  bool get busy => _busy;

  /// 数据版本号。任何写操作后自增，各页面据此决定要不要重取。
  ///
  /// 不用细粒度缓存失效：一次完成操作会同时影响项目计数、我的一天、
  /// 统计三处，逐个维护依赖关系只会变成「某个角落显示旧数据」。
  int _revision = 0;
  int get revision => _revision;

  void bumpRevision() {
    _revision++;
    notifyListeners();
  }

  /* --- 启动 ----------------------------------------------------------- */

  /// 冷启动：读上次的实例地址与会话，能恢复就直接进主界面。
  Future<void> boot() async {
    _themeMode = _parseTheme(await _store.readThemeMode());

    final saved = await _store.readLastBaseUrl();
    if (saved != null) {
      final base = BaseUrl.tryParse(saved);
      if (base != null) {
        // _attach 内部已经按「有没有恢复出会话」设过 _stage。
        // 这里**不能**再无条件覆盖：那样每次冷启动都会被按回登录页，
        // 而会话其实已经恢复成功——用户看到的是「总是要重新登录」。
        await _attach(base, restore: true);
        notifyListeners();
        return;
      }
    }

    // 没有保存过地址，或者地址已经不可解析：走连接页。
    _stage = SessionStage.connecting;
    notifyListeners();
  }

  /* --- 连接实例 ------------------------------------------------------- */

  /// 校验地址并读取实例信息。不登录，只确认「这里是不是一个可用的实例」。
  Future<bool> connect(String rawUrl) async {
    final base = BaseUrl.tryParse(rawUrl);
    if (base == null) {
      _lastError = '地址格式不对。需要形如 http://主机:端口 或 https://域名';
      notifyListeners();
      return false;
    }
    return _attach(base, restore: true);
  }

  Future<bool> _attach(BaseUrl base, {required bool restore}) async {
    _busy = true;
    _lastError = null;
    notifyListeners();

    try {
      final client = ApiClient(baseUrl: base.value);
      final api = Api(client);

      // 先读 meta 与 setup：两个都免鉴权，用来确认「这是个 ToDoListCloud
      // 实例」以及「要不要建号」。换了地址就重建 client，不复用旧的
      // Cookie——那会把上一个实例的会话发给新实例。
      final meta = await api.meta();
      final setup = await api.setupState();

      _apiClient = client;
      _api = api;
      _baseUrl = base;
      _meta = meta;
      _setup = setup;
      _reachable = true;

      if (restore) {
        await _tryRestoreSession(base);
      }

      await _store.saveLastBaseUrl(base.value);
      _stage = _account != null ? SessionStage.ready : SessionStage.signedOut;
      return true;
    } on ApiException catch (e) {
      _reachable = false;
      _lastError = _describeConnectError(e, base);
      _apiClient = null;
      _api = null;
      _baseUrl = null;
      _meta = null;
      _setup = null;
      _stage = SessionStage.connecting;
      return false;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// 连不上时给一句能指导下一步的话，而不是抛原始异常文本。
  String _describeConnectError(ApiException e, BaseUrl base) {
    if (e.isNetwork) {
      final hint = base.isHttps ? '' : '。局域网内请确认手机与实例在同一网络';
      return '连不上 ${base.origin}$hint';
    }
    if (e.code == 'client.tls') return e.message;
    if (e.code == 'client.bad_response') return e.message;
    return '这个地址返回的不是 ToDoListCloud 实例（HTTP ${e.status}）';
  }

  Future<void> _tryRestoreSession(BaseUrl base) async {
    final lastUser = await _store.readLastUser(base.value);
    if (lastUser == null) return;

    final saved = await _store.readSession(base.value, lastUser);
    if (saved == null || saved.isEmpty) return;

    final api = _api;
    if (api == null) return;
    api.client.restoreSession(saved);
    try {
      // 用 /me 验证会话是否还有效。失效时服务端返回 401，
      // 此时不要报错——静默回到登录页，这是最常见的正常路径。
      final account = await api.me();
      _account = account;
    } on ApiException catch (e) {
      api.client.clearSession();
      await _store.clearSession(base.value, lastUser);
      if (!e.isUnauthorized) {
        _lastError = e.message;
      }
    }
  }

  /* --- 登录与退出 ----------------------------------------------------- */

  Future<bool> login(String username, String password) async {
    final api = _api;
    final base = _baseUrl;
    if (api == null || base == null) return false;

    _busy = true;
    _lastError = null;
    notifyListeners();
    try {
      final account = await api.login(username, password);
      _account = account;
      _stage = SessionStage.ready;
      await _store.saveSession(base.value, account.username, api.client.exportSession());
      await _store.saveLastUser(base.value, account.username);
      _themeMode = _parseTheme(account.preferences.theme);
      return true;
    } on ApiException catch (e) {
      _lastError = switch (e.status) {
        401 => '用户名或密码不对',
        429 => '尝试次数过多，请稍后再试',
        _ => e.message,
      };
      return false;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<bool> createFirstAccount({
    required String username,
    required String password,
    required String timeZone,
  }) async {
    final api = _api;
    final base = _baseUrl;
    if (api == null || base == null) return false;

    _busy = true;
    _lastError = null;
    notifyListeners();
    try {
      final account = await api.createAccount(
        username: username,
        password: password,
        timeZone: timeZone,
      );
      _account = account;
      _stage = SessionStage.ready;
      await _store.saveSession(base.value, account.username, api.client.exportSession());
      await _store.saveLastUser(base.value, account.username);
      if (_setup != null) {
        _setup = SetupState(
          needsSetup: false,
          defaultUsername: _setup!.defaultUsername,
          defaultTimeZone: _setup!.defaultTimeZone,
          bootstrapConfigured: _setup!.bootstrapConfigured,
        );
      }
      return true;
    } on ApiException catch (e) {
      _lastError = e.status == 409 ? '实例已完成初始化，请直接登录' : e.message;
      return false;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// 退出。清理本机会话与缓存，但保留地址——下次打开直接是登录页。
  Future<void> logout() async {
    final api = _api;
    final base = _baseUrl;
    final user = _account?.username;

    if (api != null) {
      try {
        await api.logout();
      } on ApiException {
        // 会话已失效时后端也返回 204；真失败也照样清本地。
      }
    }
    if (base != null && user != null) {
      await _store.clearSession(base.value, user);
    }
    _account = null;
    _stage = SessionStage.signedOut;
    bumpRevision();
  }

  /// 切换实例：断开当前实例，回到连接页。原实例数据不再显示。
  Future<void> forgetInstance() async {
    final api = _api;
    if (api != null) {
      try {
        await api.logout();
      } on ApiException {
        /* 忽略 */
      }
    }
    _apiClient?.close();
    _apiClient = null;
    _api = null;
    _baseUrl = null;
    _meta = null;
    _setup = null;
    _account = null;
    _reachable = false;
    _stage = SessionStage.connecting;
    await _store.saveLastBaseUrl('');
    bumpRevision();
  }

  /* --- 偏好 ----------------------------------------------------------- */

  Future<void> setThemeMode(ThemeMode mode) async {
    _themeMode = mode;
    notifyListeners();
    await _store.saveThemeMode(_themeName(mode));
    final api = _api;
    if (api == null || _account == null) return;
    try {
      final prefs = await api.patchPreferences(theme: _themeName(mode));
      _account = Account(username: _account!.username, preferences: prefs);
      notifyListeners();
    } on ApiException {
      // 主题是视觉偏好，同步失败不回滚——界面在用户眼前闪一下更糟。
    }
  }

  Future<void> setTimeZone(String tz) async {
    final api = _api;
    if (api == null || _account == null) return;
    final prefs = await api.patchPreferences(timeZone: tz);
    _account = Account(username: _account!.username, preferences: prefs);
    bumpRevision();
  }

  Future<void> setOverdueLimit(int limit) async {
    final api = _api;
    if (api == null || _account == null) return;
    final prefs = await api.patchPreferences(overdueLimit: limit);
    _account = Account(username: _account!.username, preferences: prefs);
    bumpRevision();
  }

  /// 会话失效的兜底处理：任何页面遇到 401 都调它。
  Future<void> handleUnauthorized() async {
    final base = _baseUrl;
    final user = _account?.username;
    _apiClient?.clearSession();
    if (base != null && user != null) {
      await _store.clearSession(base.value, user);
    }
    _account = null;
    _stage = SessionStage.signedOut;
    _lastError = '会话已失效，请重新登录';
    notifyListeners();
  }

  static ThemeMode _parseTheme(String v) => switch (v) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      };

  static String _themeName(ThemeMode m) => switch (m) {
        ThemeMode.light => 'light',
        ThemeMode.dark => 'dark',
        ThemeMode.system => 'system',
      };

  @override
  void dispose() {
    _apiClient?.close();
    super.dispose();
  }
}
