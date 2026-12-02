import 'dart:async';

import 'package:flutter/material.dart';

import 'app/app_root.dart';

void main() {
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
