import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 开机自启动的当前状态。
///
/// 对应 Windows 的三种真实情况，外加两个失败态——都如实报出来，
/// 不把「没查到」伪装成「未开启」：
///   - [enabled]           已启用
///   - [disabled]          未启用，应用内开关可以直接开启
///   - [disabledByUser]    用户曾在任务管理器 / 系统设置里关掉，
///                         Windows 不允许应用绕过，只能提示去系统设置手工开
///   - [disabledByPolicy]  组策略禁用，改不了
///   - [unsupported]       当前宿主写不了启动项（免安装版注册表写入失败等）
///   - [unavailable]       找不到启动任务（清单未声明，或系统版本不够）
enum StartupStatus {
  enabled,
  disabled,
  disabledByUser,
  disabledByPolicy,
  unsupported,
  unavailable,
}

/// 开机自启动能力。
///
/// 做成接口而不是直接调通道：界面只关心「能不能开、现在开没开」，
/// 测试可以塞一个假的实现，不用真的去改 Windows 注册表。
abstract class StartupManager {
  /// 当前平台是否具备该能力（仅 Windows 桌面版）。
  bool get supported;

  Future<StartupStatus> getStatus();

  /// 请求开启或关闭。返回操作后的真实状态，不保证等于请求值——
  /// 比如被组策略禁用时请求开启仍返回 [StartupStatus.disabledByPolicy]。
  Future<StartupStatus> setEnabled(bool enabled);
}

/// Windows 实现：走 `todolistclient/startup` 通道。
///
/// 打包（MSIX）走 Windows.ApplicationModel.StartupTask；
/// 免安装（zip）走 HKCU\...\Run 注册表项。两条路径的判断都在原生侧，
/// Dart 侧只认 `status` 字符串。
class PlatformStartup implements StartupManager {
  PlatformStartup({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('todolistclient/startup');

  final MethodChannel _channel;

  @override
  bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  @override
  Future<StartupStatus> getStatus() async {
    if (!supported) return StartupStatus.unsupported;
    try {
      final res = await _channel.invokeMethod<Map<Object?, Object?>>('get');
      return _parse(res?['status']?.toString());
    } on PlatformException catch (e) {
      debugPrint('读取开机自启动状态失败: $e');
      return StartupStatus.unavailable;
    } on MissingPluginException {
      return StartupStatus.unavailable;
    }
  }

  @override
  Future<StartupStatus> setEnabled(bool enabled) async {
    if (!supported) return StartupStatus.unsupported;
    try {
      final res = await _channel.invokeMethod<Map<Object?, Object?>>(
        'set',
        {'enabled': enabled},
      );
      return _parse(res?['status']?.toString());
    } on PlatformException catch (e) {
      debugPrint('设置开机自启动失败: $e');
      return StartupStatus.unavailable;
    } on MissingPluginException {
      return StartupStatus.unavailable;
    }
  }

  static StartupStatus _parse(String? raw) => switch (raw) {
        'enabled' => StartupStatus.enabled,
        'disabled' => StartupStatus.disabled,
        'disabledByUser' => StartupStatus.disabledByUser,
        'disabledByPolicy' => StartupStatus.disabledByPolicy,
        'unsupported' => StartupStatus.unsupported,
        _ => StartupStatus.unavailable,
      };
}
