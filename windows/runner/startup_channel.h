#ifndef RUNNER_STARTUP_CHANNEL_H_
#define RUNNER_STARTUP_CHANNEL_H_

#include <flutter/binary_messenger.h>

#include <functional>

// 开机自启动的 MethodChannel（todolistclient/startup）。
//
// 通道只服务 Windows 客户端：打包（MSIX）走 Windows.ApplicationModel.StartupTask，
// 免安装（zip）走 HKCU 的 Run 注册表项。Dart 侧在 lib/platform/startup_manager.dart。
//
// post_to_platform_thread：WinRT 调用放到工作线程执行（主线程是 STA，阻塞
// 等待异步操作在调试构建里会触发 C++/WinRT 断言），结果再回主线程回复。
void RegisterStartupChannel(
    flutter::BinaryMessenger* messenger,
    std::function<void(std::function<void()>)> post_to_platform_thread);

#endif  // RUNNER_STARTUP_CHANNEL_H_
