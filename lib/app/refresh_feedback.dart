import 'app_state.dart';
import 'toast.dart';

/// 手动刷新完成后的统一反馈。
///
/// 成功弹「已刷新」；离线落到缓存时说明看到的是缓存；失败给出原因。
/// 反馈文案只在这里维护，避免几个页面各写各的。
void showRefreshResult(AppState state, ToastCenter toast, String? error) {
  if (error != null) {
    toast.error(error);
    return;
  }
  if (state.showingCache) {
    toast.show('当前离线，显示的是缓存');
    return;
  }
  toast.success('已刷新');
}
