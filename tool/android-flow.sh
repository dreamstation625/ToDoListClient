#!/usr/bin/env bash
# Android 端交互验证。
#
# 用 adb 的坐标点击 + 文本输入把真实流程走一遍并截屏。
# 不用 integration_test 是因为它要重新编译一遍包，而这里要验证的
# 恰恰是**已安装的这个 release 包**的行为。
#
# 前置：模拟器已连接、应用已安装、实例可达。
set -u

ADB="${ADB:-/c/Users/dream/AppData/Local/Android/Sdk/platform-tools/adb.exe}"
PKG=com.dreamstation625.todolistclient
OUT="${OUT:-shots}"
mkdir -p "$OUT"

tap() { "$ADB" shell input tap "$1" "$2"; sleep "${3:-1}"; }
txt() { "$ADB" shell input text "$1"; sleep 1; }
key() { "$ADB" shell input keyevent "$1"; sleep 1; }
shot() { "$ADB" exec-out screencap -p > "$OUT/$1.png"; echo "截图 $OUT/$1.png"; }

# 清空应用数据，从首启状态开始，保证每次跑的路径一致。
"$ADB" shell pm clear "$PKG" >/dev/null
"$ADB" shell am start -n "$PKG/.MainActivity" >/dev/null
sleep 6

shot a10-fresh

# 连接页：输入实例地址。先点输入框拿焦点。
tap 240 590 1
"$ADB" shell input text "http://10.0.2.2:8787"
sleep 1
shot a11-typed
