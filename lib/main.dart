import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import 'app/app_root.dart';
import 'app/selftest.dart';

void main(List<String> args) {
  // 自检模式不启动 GUI。
  //
  // 这两条路必须在最前面分开：自检要能在没有桌面会话的机器上跑
  // （CI、远程 shell、计划任务），而 runApp 会去建窗口，没有桌面就挂住。
  // 走纯 Dart 的 HTTP 路径，输出 JSON 后直接退出。
  final selftest = parseSelfTestArgs(args);
  if (selftest != null) {
    // 这里不调用 ensureInitialized：自检不碰任何平台通道。
    runSelfTest(selftest, reportPath: reportPathFromArgs(args)).then((_) {
      exit(0);
    }).catchError((Object e) {
      stderr.writeln('自检失败: $e');
      exit(1);
    });
    return;
  }

  // 未捕获的异常在 release 包里会被压成一行看不出根因的日志。
  // 这里至少把堆栈完整打出来，方便在真机 logcat / 桌面控制台定位。
  runZonedGuarded(
    () {
      WidgetsFlutterBinding.ensureInitialized();
      FlutterError.onError = (details) {
        FlutterError.presentError(details);
        debugPrint('FLUTTER_ERROR: ${details.exceptionAsString()}\n${details.stack}');
      };
      runApp(AppRoot(
        demoBase: argValue(args, '--base'),
        demoUser: argValue(args, '--user'),
        demoPass: argValue(args, '--pass'),
        demoReport: argValue(args, '--report'),
        autoLoginOnly: args.contains('--auto-login'),
        autoLoginTab: int.tryParse(argValue(args, '--tab') ?? '') ?? 0,
      ));
    },
    (error, stack) {
      debugPrint('UNCAUGHT: $error\n$stack');
    },
  );
}

/// 取 `--name value` 形式的参数值。
String? argValue(List<String> args, String name) {
  for (var i = 0; i < args.length - 1; i++) {
    if (args[i] == name) return args[i + 1];
  }
  return null;
}

// 预览演示模式（--preview-demo）说明：
//
// 附件预览的 Office 分支走 pdfx → pdfium，在 Windows 上是平台通道调用。
// `flutter analyze` 查不出 dll 缺失，编译期查不出架构不匹配；命令行自检
// 也验不了——那条路刻意不建 Flutter 引擎，openData 会抛
// 「Null check operator used on a null value」，但那是没引擎、不是 pdfium 坏了。
//
// 所以只能真窗口跑一次：--preview-demo --base http://127.0.0.1:8790
// --user admin --pass xxx --report <绝对路径>。它会自动取一条 Office 附件、
// 让 pdfium 打开、把页数写进报告、再弹窗。参数缺失就按正常模式启动。
//
// 截图调试模式（--auto-login）说明：
//
// 同上那套参数，但只做「连上 + 登录」，然后停在主界面，不再往下开附件。
// 用途是给截图验证准备一个已登录的界面：脚本点击登录框在这台测试机上
// 一直不稳（session 1 的计划任务里拿不到客户区尺寸，算不出坐标），
// 让应用自己登录比模拟人手可靠。
//
//   --auto-login --base http://127.0.0.1:8790 --user admin --pass xxx
//
// 与 --preview-demo 互斥，同时给时按 --auto-login 处理。
