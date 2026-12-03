#!/usr/bin/env bash
# 构建 Windows 版 → 推到 dreamwin10 → 启动 → 抓窗口图 → 取回。
#
# 远端固定目录：C:\Users\dream\tdc-test
#
# 之所以把整个流程固化下来，是因为中间有几个必须按顺序做的步骤，
# 顺序错了会得到假故障：
#   1. 必须先杀掉远端进程，否则 tar 解压时 app.so 被占用，解压失败；
#   2. 要传 data/ **和 exe 同级的 DLL**。Dart 代码在 data/app.so，
#      但原生插件（sqlite3.dll、flutter_secure_storage_windows_plugin.dll）
#      是 exe 旁边的独立 DLL，漏传的表现是启动即崩、无任何提示；
#   3. 启动与截图都通过计划任务（InteractiveToken）执行，
#      否则进程落在 services 会话，窗口不可见、截图全黑。
set -euo pipefail

SSH_KEY="${SSH_KEY:-/d/.agent/tmp/todoclient/k}"
SSH_HOST="${SSH_HOST:-dream@192.168.3.130}"
REMOTE_DIR='C:\Users\dream\tdc-test'
LOCAL_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SHOT_OUT="${1:-$LOCAL_ROOT/shots/win/latest.png}"

SSH_OPTS=(-i "$SSH_KEY" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null)
run_remote() { ssh "${SSH_OPTS[@]}" "$SSH_HOST" "$@"; }

echo "== 1/5 构建 =="
cd "$LOCAL_ROOT"
flutter build windows --release 2>&1 | tail -2

echo "== 2/5 停掉远端进程 =="
run_remote 'chcp 65001 >nul & taskkill /F /IM todolistclient.exe & schtasks /end /tn TdcTest & schtasks /end /tn TdcCap' 2>&1 |
  grep -aiE 'SUCCESS|ERROR' | head -3 || true
sleep 2

echo "== 3/5 推送 data/ 与原生 DLL =="
cd "$LOCAL_ROOT/build/windows/x64/runner/Release"
tar czf - data *.dll 2>/dev/null | run_remote 'tar xzf - -C "C:\Users\dream\tdc-test"' 2>&1 |
  grep -avE 'WARNING|vulnerable|upgraded|openssh|Permanently' | tail -2 || true

echo "== 4/5 启动 =="
run_remote 'chcp 65001 >nul & schtasks /run /tn TdcTest' 2>&1 | grep -a 'SUCCESS' | head -1
sleep 12

echo "== 5/5 抓窗口 =="
run_remote 'chcp 65001 >nul & schtasks /run /tn TdcCap' 2>&1 | grep -a 'SUCCESS' | head -1
sleep 9
mkdir -p "$(dirname "$SHOT_OUT")"
scp "${SSH_OPTS[@]}" "$SSH_HOST:$REMOTE_DIR\\app-window.png" "$SHOT_OUT" >/dev/null 2>&1
echo "截图: $SHOT_OUT"

# 顺带把窗口状态打印出来，确认程序真的画出了窗口而不是空跑。
scp "${SSH_OPTS[@]}" "$SSH_HOST:$REMOTE_DIR\\app-window.log" "${SHOT_OUT%.png}.log" >/dev/null 2>&1 || true
[ -f "${SHOT_OUT%.png}.log" ] && cat "${SHOT_OUT%.png}.log"
