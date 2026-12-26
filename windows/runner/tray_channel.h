#ifndef RUNNER_TRAY_CHANNEL_H_
#define RUNNER_TRAY_CHANNEL_H_

#include <windows.h>

#include <flutter/binary_messenger.h>

// Windows 系统托盘图标（任务栏通知区域）与「关闭窗口隐藏到托盘」。
//
// 图标用应用自己的图标（IDI_APP_ICON），左键单击/双击恢复主窗口，
// 右键菜单给「显示主窗口」「退出」。关闭按钮是否隐藏到托盘由 Dart
// 通过 todolistclient/tray 通道设置（默认 false，等 Dart 读完本机
// 偏好再设置），所以原生侧不自己存偏好。
//
// 安全兜底：托盘图标添加失败时（icon_added_ 为 false）忽略「隐藏到托盘」，
// 关闭按钮照常退出——否则窗口会藏到一个没有图标的地方，用户找不回来。
class TrayManager {
 public:
  TrayManager() = default;
  ~TrayManager();

  // 绑定主窗口并添加托盘图标。返回是否添加成功。
  bool Initialize(HWND window);

  // 移除托盘图标。窗口销毁前调用。
  void Dispose();

  void set_close_to_tray(bool value) { close_to_tray_ = value; }
  bool close_to_tray() const { return close_to_tray_; }
  bool icon_added() const { return icon_added_; }

  // 处理窗口消息；返回 true 表示消息已被托盘消费。
  bool HandleMessage(HWND window, UINT message, WPARAM wparam, LPARAM lparam);

 private:
  bool AddIcon();
  void RemoveIcon();
  void ShowMainWindow();
  void ShowContextMenu();
  void Quit();

  HWND window_ = nullptr;
  HICON icon_ = nullptr;
  bool icon_added_ = false;
  bool close_to_tray_ = false;
  UINT taskbar_created_message_ = 0;
};

// 托盘相关的 MethodChannel（todolistclient/tray）。
// 目前只有一个方法 setCloseToTray：{enabled: bool}，回复里带
// {closeToTray: bool, tray: bool} 供调试确认图标是否真的加上了。
void RegisterTrayChannel(flutter::BinaryMessenger* messenger,
                         TrayManager* tray);

#endif  // RUNNER_TRAY_CHANNEL_H_
