import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 托盘与「关闭窗口时的行为」。
///
/// 目前只有 Windows 桌面版有系统托盘：任务栏通知区域常驻应用图标，
/// 左键单击恢复窗口，右键菜单「显示主窗口 / 退出」。关闭按钮是否把
/// 窗口隐藏到托盘由用户在本机偏好里设置（默认隐藏），通过
/// `todolistclient/tray` 通道通知原生侧。
abstract class TrayManager {
  /// 当前平台是否支持托盘（仅 Windows 桌面版）。
  bool get supported;

  /// 设置「关闭窗口时隐藏到托盘」。
  ///
  /// 原生侧在托盘图标没能加上的情况下会忽略这个开关（照常退出），
  /// 避免窗口藏到一个没有图标的地方；这里不感知那种兜底。
  Future<void> setCloseToTray(bool enabled);
}

/// Windows 实现：走 `todolistclient/tray` 通道。
class PlatformTray implements TrayManager {
  PlatformTray({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('todolistclient/tray');

  final MethodChannel _channel;

  @override
  bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  @override
  Future<void> setCloseToTray(bool enabled) async {
    if (!supported) return;
    try {
      await _channel.invokeMethod<Object?>(
        'setCloseToTray',
        {'enabled': enabled},
      );
    } on PlatformException catch (e) {
      debugPrint('设置关闭到托盘失败: $e');
    } on MissingPluginException {
      // 旧版本原生代码没有这个通道：保持系统默认行为，不打断启动。
    }
  }
}
