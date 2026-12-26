#include "flutter_window.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "startup_channel.h"
#include "tray_channel.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  // 自启动通道的 WinRT 调用要离开主线程（STA）执行再回主线程回复。
  flutter::FlutterEngine* engine = flutter_controller_->engine();
  RegisterStartupChannel(engine->messenger(),
                         [engine](std::function<void()> task) {
                           engine->PostPlatformThreadTask(std::move(task));
                         });
  // 托盘图标：用应用自己的图标。是否「关闭到托盘」由 Dart 通过通道
  // 设置（默认 false，等 Dart 读完本机偏好后再设置）。
  tray_.Initialize(GetHandle());
  RegisterTrayChannel(engine->messenger(), &tray_);
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  tray_.Dispose();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // 托盘消息与「关闭到托盘」先处理：它们不属于 Flutter 的窗口过程。
  if (tray_.HandleMessage(hwnd, message, wparam, lparam)) {
    return 0;
  }
  if (message == WM_CLOSE && tray_.close_to_tray() && tray_.icon_added()) {
    // 用户开了「关闭窗口时隐藏到托盘」且托盘图标真的加上了：
    // 只隐藏窗口，不销毁。图标没加上时照常退出，否则窗口会藏到
    // 一个没有图标的地方，用户找不回来。
    ShowWindow(hwnd, SW_HIDE);
    return 0;
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
