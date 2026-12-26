#include "tray_channel.h"

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <memory>
#include <string>

#include "resource.h"

namespace {

// 托盘图标的回调消息。用 WM_APP 之后的区间，避开系统与 Flutter 用到的消息。
constexpr UINT kTrayCallbackMessage = WM_APP + 101;

// 托盘图标 id（Shell_NotifyIcon 的 uID）。
constexpr UINT kTrayIconId = 1;

// 菜单命令 id。
constexpr UINT kMenuShow = 1001;
constexpr UINT kMenuQuit = 1002;

constexpr wchar_t kTooltip[] = L"待办";

HICON LoadAppSmallIcon() {
  int cx = GetSystemMetrics(SM_CXSMICON);
  int cy = GetSystemMetrics(SM_CYSMICON);
  HICON icon = static_cast<HICON>(LoadImageW(
      GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON, cx,
      cy, LR_DEFAULTCOLOR));
  if (icon == nullptr) {
    // 退化到系统默认应用图标，至少让托盘项可见、可点击。
    icon = LoadIconW(nullptr, IDI_APPLICATION);
  }
  return icon;
}

}  // namespace

TrayManager::~TrayManager() {
  Dispose();
}

bool TrayManager::Initialize(HWND window) {
  window_ = window;
  taskbar_created_message_ = RegisterWindowMessageW(L"TaskbarCreated");
  icon_ = LoadAppSmallIcon();
  return AddIcon();
}

bool TrayManager::AddIcon() {
  if (window_ == nullptr || icon_ == nullptr) return false;
  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = window_;
  data.uID = kTrayIconId;
  data.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  data.uCallbackMessage = kTrayCallbackMessage;
  data.hIcon = icon_;
  wcsncpy_s(data.szTip, kTooltip, _TRUNCATE);
  icon_added_ = Shell_NotifyIconW(NIM_ADD, &data) != FALSE;
  return icon_added_;
}

void TrayManager::RemoveIcon() {
  if (!icon_added_ || window_ == nullptr) return;
  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = window_;
  data.uID = kTrayIconId;
  Shell_NotifyIconW(NIM_DELETE, &data);
  icon_added_ = false;
}

void TrayManager::Dispose() {
  RemoveIcon();
  if (icon_ != nullptr) {
    // LoadIcon 的共享图标不需要 DestroyIcon；LoadImage 拿到的需要释放。
    // 统一用 DestroyIcon：对共享图标调用也安全（返回 FALSE）。
    DestroyIcon(icon_);
    icon_ = nullptr;
  }
  window_ = nullptr;
}

void TrayManager::ShowMainWindow() {
  if (window_ == nullptr) return;
  if (IsIconic(window_)) {
    ShowWindow(window_, SW_RESTORE);
  } else {
    ShowWindow(window_, SW_SHOWNORMAL);
  }
  SetForegroundWindow(window_);
}

void TrayManager::ShowContextMenu() {
  if (window_ == nullptr) return;
  HMENU menu = CreatePopupMenu();
  if (menu == nullptr) return;
  AppendMenuW(menu, MF_STRING, kMenuShow, L"显示主窗口");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kMenuQuit, L"退出");
  POINT pt;
  GetCursorPos(&pt);
  // 必须先 SetForegroundWindow，否则点菜单外面菜单不会自动收起。
  SetForegroundWindow(window_);
  UINT command = TrackPopupMenu(
      menu, TPM_RETURNCMD | TPM_RIGHTBUTTON | TPM_NONOTIFY, pt.x, pt.y, 0,
      window_, nullptr);
  DestroyMenu(menu);
  PostMessageW(window_, WM_NULL, 0, 0);
  if (command == kMenuShow) {
    ShowMainWindow();
  } else if (command == kMenuQuit) {
    Quit();
  }
}

void TrayManager::Quit() {
  RemoveIcon();
  PostQuitMessage(0);
}

bool TrayManager::HandleMessage(HWND window, UINT message, WPARAM wparam,
                                LPARAM lparam) {

  // 资源管理器重启后会重建任务栏，图标要重新加一次。
  if (taskbar_created_message_ != 0 && message == taskbar_created_message_) {
    icon_added_ = false;
    AddIcon();
    return true;
  }
  if (message == kTrayCallbackMessage) {
    switch (LOWORD(lparam)) {
      case WM_LBUTTONUP:
      case WM_LBUTTONDBLCLK:
        ShowMainWindow();
        return true;
      case WM_RBUTTONUP:
      case WM_CONTEXTMENU:
        ShowContextMenu();
        return true;
      default:
        return true;
    }
  }
  return false;
}

void RegisterTrayChannel(flutter::BinaryMessenger* messenger,
                         TrayManager* tray) {
  auto channel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "todolistclient/tray",
      &flutter::StandardMethodCodec::GetInstance());

  channel->SetMethodCallHandler(
      [tray](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() != "setCloseToTray") {
          result->NotImplemented();
          return;
        }
        bool enabled = false;
        if (call.arguments() != nullptr) {
          const auto* map =
              std::get_if<flutter::EncodableMap>(call.arguments());
          if (map != nullptr) {
            auto it = map->find(flutter::EncodableValue("enabled"));
            if (it != map->end()) {
              const bool* flag = std::get_if<bool>(&it->second);
              if (flag != nullptr) enabled = *flag;
            }
          }
        }
        tray->set_close_to_tray(enabled);
        flutter::EncodableMap reply;
        reply[flutter::EncodableValue("closeToTray")] =
            flutter::EncodableValue(tray->close_to_tray());
        reply[flutter::EncodableValue("tray")] =
            flutter::EncodableValue(tray->icon_added());
        result->Success(flutter::EncodableValue(reply));
      });
}
