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
      runApp(const AppRoot());
    },
    (error, stack) {
      debugPrint('UNCAUGHT: $error\n$stack');
    },
  );
}
