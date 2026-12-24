import 'package:package_info_plus/package_info_plus.dart';

/// 把原始版本号格式化成界面展示用的字符串。
///
/// 发布 tag 形如 `v0.0.1`，CI 传给 Flutter 的 `--build-name` 是去掉 `v`
/// 的 `0.0.1`，所以这里补回 `v` 前缀，让应用里看到的版本与 tag 完全一致。
/// dev 构建的版本是 `0.0.1-dev.<run_number>`，同样带前缀显示为
/// `v0.0.1-dev.<run_number>`，一眼能看出是开发版而不是正式版。
///
/// 空字符串或只有空白时返回 null——取不到版本号时界面整块隐藏，
/// 比留一行「版本 --」更诚实。
String? formatClientVersion(String? raw) {
  final version = raw?.trim() ?? '';
  if (version.isEmpty) return null;
  return version.startsWith('v') ? version : 'v$version';
}

/// 读取当前安装包的版本号。
///
/// 来源随平台不同：Android 是 `versionName`，Windows 是 exe 资源里的
/// `ProductVersion`。两者都由 `flutter build --build-name`（本地构建是
/// `pubspec.yaml` 的 `version:`）写入，因此正式版显示的就是 tag 本身。
///
/// 读取失败（平台通道不可用、测试环境未 mock）返回 null，不向上抛：
/// 版本号是设置页/页脚里的一行信息，取不到不该影响应用启动。
Future<String?> loadClientVersion() async {
  try {
    final info = await PackageInfo.fromPlatform();
    return formatClientVersion(info.version);
  } catch (_) {
    return null;
  }
}
