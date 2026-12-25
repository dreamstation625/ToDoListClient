#include "startup_channel.h"

#include <windows.h>
#include <appmodel.h>

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <winrt/Windows.ApplicationModel.h>
#include <winrt/Windows.Foundation.h>

#include <memory>
#include <string>
#include <thread>

namespace {

// WinRT 方法需要在当前线程有 COM 公寓。Flutter 的主线程是消息泵线程，
// 进程里可能没人初始化过 COM。init_apartment 在已初始化（RPC_E_CHANGED_MODE）
// 时抛 hresult_error，这种情况直接忽略——线程本来就有公寓，WinRT 照样可用。
void EnsureComApartment() {
  try {
    winrt::init_apartment(winrt::apartment_type::multi_threaded);
  } catch (const winrt::hresult_error&) {
    // 已经初始化过（可能是单线程公寓），继续。
  } catch (...) {
  }
}

// MSIX 清单里 desktop:StartupTask 的 TaskId，必须与 pubspec.yaml 的
// msix_config.startup_task.task_id 一致。
constexpr wchar_t kStartupTaskId[] = L"todolistclient";

// 免安装版（zip）用的注册表位置。只写当前用户，不碰 HKLM。
constexpr wchar_t kRunKey[] = L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";

// Run 值的名字。用可执行文件名而不是包名：任务管理器里看到的也是它。
constexpr wchar_t kRunValueName[] = L"toDoListClient";

// StartupTaskState 的数值（与 ABI 枚举一致，不把 WinRT 枚举类型带进 Dart 契约）。
//   0 禁用（可编程开启） 1 用户禁用（需用户去系统设置手工开）
//   2 已启用             3 策略禁用             4 策略启用
constexpr int kStateDisabled = 0;
constexpr int kStateDisabledByUser = 1;
constexpr int kStateEnabled = 2;
constexpr int kStateDisabledByPolicy = 3;
constexpr int kStateEnabledByPolicy = 4;

// 返回值里 status 字段的取值：
//   enabled        当前已启用
//   disabled       未启用（可以由客户端开启）
//   disabledByUser 用户关过（系统禁止应用绕过，必须用户手工开）
//   disabledByPolicy 组策略禁用
//   unsupported    当前宿主不能用 API（未打包且写注册表失败等）
//   unavailable    没有找到启动任务（清单里没有声明 / 系统版本不够）

// 当前进程是否运行在 MSIX 包内。是则返回 true，并给出包全名。
bool IsPackagedApp() {
  UINT32 length = 0;
  LONG result = GetCurrentPackageFullName(&length, nullptr);
  return result == ERROR_INSUFFICIENT_BUFFER;
}

int MapState(winrt::Windows::ApplicationModel::StartupTaskState state) {
  switch (static_cast<int>(state)) {
    case kStateEnabled:
      return kStateEnabled;
    case kStateDisabledByUser:
      return kStateDisabledByUser;
    case kStateDisabledByPolicy:
      return kStateDisabledByPolicy;
    case kStateEnabledByPolicy:
      return kStateEnabledByPolicy;
    default:
      return kStateDisabled;
  }
}

std::string StateStatus(int state) {
  switch (state) {
    case kStateEnabled:
      return "enabled";
    case kStateDisabledByUser:
      return "disabledByUser";
    case kStateDisabledByPolicy:
      return "disabledByPolicy";
    default:
      return "disabled";
  }
}

// --- 打包（MSIX）走 StartupTask --------------------------------------

bool GetStartupTask(winrt::Windows::ApplicationModel::StartupTask* out,
                    HRESULT* error) {
  try {
    auto task =
        winrt::Windows::ApplicationModel::StartupTask::GetAsync(kStartupTaskId)
            .get();
    if (!task) return false;
    *out = task;
    return true;
  } catch (const winrt::hresult_error& e) {
    *error = e.code().value;
    return false;
  } catch (...) {
    *error = E_FAIL;
    return false;
  }
}

flutter::EncodableValue PackagedState() {
  winrt::Windows::ApplicationModel::StartupTask task{nullptr};
  HRESULT error = S_OK;
  if (!GetStartupTask(&task, &error)) {
    flutter::EncodableMap result;
    result[flutter::EncodableValue("status")] =
        flutter::EncodableValue("unavailable");
    result[flutter::EncodableValue("error")] =
        flutter::EncodableValue(static_cast<int32_t>(error));
    return flutter::EncodableValue(result);
  }
  const int state = MapState(task.State());
  flutter::EncodableMap result;
  result[flutter::EncodableValue("status")] =
      flutter::EncodableValue(StateStatus(state));
  result[flutter::EncodableValue("state")] =
      flutter::EncodableValue(static_cast<int32_t>(state));
  return flutter::EncodableValue(result);
}

flutter::EncodableValue PackagedSet(bool enabled) {
  winrt::Windows::ApplicationModel::StartupTask task{nullptr};
  HRESULT error = S_OK;
  if (!GetStartupTask(&task, &error)) {
    flutter::EncodableMap result;
    result[flutter::EncodableValue("status")] =
        flutter::EncodableValue("unavailable");
    result[flutter::EncodableValue("error")] =
        flutter::EncodableValue(static_cast<int32_t>(error));
    return flutter::EncodableValue(result);
  }

  try {
    int state = MapState(task.State());
    if (enabled) {
      // 只有处于「应用可开启」的 Disabled 才请求开启：
      // DisabledByUser 是用户在任务管理器/设置里关掉的，系统不允许绕过，
      // RequestEnableAsync 只会原样返回；策略禁用同理。
      if (state == kStateDisabled) {
        state = MapState(task.RequestEnableAsync().get());
      }
    } else {
      if (state == kStateEnabled || state == kStateEnabledByPolicy) {
        task.Disable();
        state = MapState(task.State());
      }
    }
    flutter::EncodableMap result;
    result[flutter::EncodableValue("status")] =
        flutter::EncodableValue(StateStatus(state));
    result[flutter::EncodableValue("state")] =
        flutter::EncodableValue(static_cast<int32_t>(state));
    return flutter::EncodableValue(result);
  } catch (const winrt::hresult_error& e) {
    flutter::EncodableMap result;
    result[flutter::EncodableValue("status")] =
        flutter::EncodableValue("unavailable");
    result[flutter::EncodableValue("error")] =
        flutter::EncodableValue(static_cast<int32_t>(e.code().value));
    return flutter::EncodableValue(result);
  } catch (...) {
    flutter::EncodableMap result;
    result[flutter::EncodableValue("status")] =
        flutter::EncodableValue("unavailable");
    result[flutter::EncodableValue("error")] =
        flutter::EncodableValue(static_cast<int32_t>(E_FAIL));
    return flutter::EncodableValue(result);
  }
}

// --- 免安装（zip）走 HKCU Run 注册表 ----------------------------------

std::wstring Widen(const std::string& utf8) {
  if (utf8.empty()) return std::wstring();
  int size = MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                                 static_cast<int>(utf8.size()), nullptr, 0);
  if (size <= 0) return std::wstring();
  std::wstring out(static_cast<size_t>(size), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                      out.data(), size);
  return out;
}

std::wstring CurrentExecutablePath() {
  std::wstring buffer;
  for (DWORD size = MAX_PATH; size < 32768; size *= 2) {
    buffer.resize(size);
    DWORD len = GetModuleFileNameW(nullptr, buffer.data(), size);
    if (len == 0) return std::wstring();
    if (len < size - 1) {
      buffer.resize(len);
      return buffer;
    }
  }
  return std::wstring();
}

std::wstring Quote(const std::wstring& path) {
  return L"\"" + path + L"\"";
}

bool RunValueMatchesCurrentExe() {
  HKEY key = nullptr;
  if (RegOpenKeyExW(HKEY_CURRENT_USER, kRunKey, 0, KEY_READ, &key) !=
      ERROR_SUCCESS) {
    return false;
  }
  DWORD type = 0;
  DWORD bytes = 0;
  LSTATUS status = RegQueryValueExW(key, kRunValueName, nullptr, &type, nullptr,
                                    &bytes);
  if (status != ERROR_SUCCESS || type != REG_SZ || bytes == 0) {
    RegCloseKey(key);
    return false;
  }
  std::wstring value(bytes / sizeof(wchar_t), L'\0');
  status = RegQueryValueExW(key, kRunValueName, nullptr, &type,
                            reinterpret_cast<BYTE*>(value.data()), &bytes);
  RegCloseKey(key);
  if (status != ERROR_SUCCESS) return false;
  while (!value.empty() && value.back() == L'\0') value.pop_back();
  return value == Quote(CurrentExecutablePath());
}

bool SetRunValue() {
  const std::wstring command = Quote(CurrentExecutablePath());
  HKEY key = nullptr;
  if (RegCreateKeyExW(HKEY_CURRENT_USER, kRunKey, 0, nullptr,
                      REG_OPTION_NON_VOLATILE, KEY_SET_VALUE, nullptr, &key,
                      nullptr) != ERROR_SUCCESS) {
    return false;
  }
  const DWORD bytes =
      static_cast<DWORD>((command.size() + 1) * sizeof(wchar_t));
  LSTATUS status = RegSetValueExW(key, kRunValueName, 0, REG_SZ,
                                  reinterpret_cast<const BYTE*>(command.data()),
                                  bytes);
  RegCloseKey(key);
  return status == ERROR_SUCCESS;
}

bool DeleteRunValue() {
  HKEY key = nullptr;
  if (RegOpenKeyExW(HKEY_CURRENT_USER, kRunKey, 0, KEY_SET_VALUE, &key) !=
      ERROR_SUCCESS) {
    // 键不存在时没有值可删，视为已经是关闭状态。
    return true;
  }
  LSTATUS status = RegDeleteValueW(key, kRunValueName);
  RegCloseKey(key);
  return status == ERROR_SUCCESS || status == ERROR_FILE_NOT_FOUND;
}

flutter::EncodableValue UnpackagedState() {
  flutter::EncodableMap result;
  const bool enabled = RunValueMatchesCurrentExe();
  result[flutter::EncodableValue("status")] =
      flutter::EncodableValue(enabled ? "enabled" : "disabled");
  return flutter::EncodableValue(result);
}

flutter::EncodableValue UnpackagedSet(bool enabled) {
  const bool ok = enabled ? SetRunValue() : DeleteRunValue();
  flutter::EncodableMap result;
  if (!ok) {
    result[flutter::EncodableValue("status")] =
        flutter::EncodableValue("unsupported");
    return flutter::EncodableValue(result);
  }
  result[flutter::EncodableValue("status")] =
      flutter::EncodableValue(enabled && RunValueMatchesCurrentExe()
                                  ? "enabled"
                                  : "disabled");
  return flutter::EncodableValue(result);
}

}  // namespace

void RegisterStartupChannel(
    flutter::BinaryMessenger* messenger,
    std::function<void(std::function<void()>)> post_to_platform_thread) {
  auto channel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "todolistclient/startup",
      &flutter::StandardMethodCodec::GetInstance());

  channel->SetMethodCallHandler(
      [post = std::move(post_to_platform_thread)](
          const flutter::MethodCall<flutter::EncodableValue>& call,
          std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        auto reply = std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>>(
            std::move(result));
        const std::string method = call.method_name();
        if (method != "get" && method != "set") {
          reply->NotImplemented();
          return;
        }
        bool enabled = false;
        if (method == "set" && call.arguments() != nullptr) {
          const auto* map = std::get_if<flutter::EncodableMap>(call.arguments());
          if (map != nullptr) {
            auto it = map->find(flutter::EncodableValue("enabled"));
            if (it != map->end()) {
              const bool* flag = std::get_if<bool>(&it->second);
              if (flag != nullptr) enabled = *flag;
            }
          }
        }

        // WinRT 的阻塞等待不能在 Flutter 的 STA 主线程上做（调试构建里
        // C++/WinRT 会断言，且阻塞会卡住消息泵），丢到一个临时 MTA 线程；
        // 结果再回主线程回复。
        std::thread([post, reply, method, enabled]() {
          EnsureComApartment();
          const bool packaged = IsPackagedApp();
          flutter::EncodableValue value;
          if (method == "get") {
            value = packaged ? PackagedState() : UnpackagedState();
          } else {
            value = packaged ? PackagedSet(enabled) : UnpackagedSet(enabled);
          }
          post([reply, value]() { reply->Success(value); });
        }).detach();
      });
}
