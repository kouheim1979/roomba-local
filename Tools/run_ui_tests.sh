#!/bin/bash
# シミュレーターで画面の試験をする（macOSとXcodeが必要）。
# 次の3台の疑似ルンバを相手にする。
#   127.0.0.1 通常の本体
#   127.0.0.2 証明書が期限切れの本体
#   127.0.0.3 AES128-SHA256（dorita980が960に使う既定の方式）だけを受け付ける本体
# 使い方: Tools/run_ui_tests.sh [出力先のフォルダー]
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
output="${1:-$root/output}"
logs="$output/logs"
fakes="$logs/fake-ui"
mkdir -p "$logs" "$output/screenshots"
rm -rf "$fakes"
mkdir -p "$fakes"

# 127.0.0.2 と 127.0.0.3 は、Macでは追加しないと使えない。
sudo ifconfig lo0 alias 127.0.0.2 up
sudo ifconfig lo0 alias 127.0.0.3 up

trap 'xargs kill <"$fakes/pids" 2>/dev/null || true' EXIT
launch() { # 区別名 追加の引数…
  local label="$1"
  shift
  nohup "${PYTHON:-python3}" "$root/Tools/fake_roomba.py" --label "$label" --home-pressed --speed 3 "$@" \
    >"$fakes/$label.log" 2>&1 &
  echo $! >>"$fakes/pids"
}
launch main
launch expired --bind 127.0.0.2 --cert expired
launch only-sha256 --bind 127.0.0.3 --ciphers AES128-SHA256

ready=0
for _ in $(seq 1 60); do
  ready="$({ grep -l '待受開始' "$fakes"/*.log || true; } | wc -l | tr -d ' ')"
  [ "$ready" -ge 3 ] && break
  sleep 0.5
done
if [ "$ready" -lt 3 ]; then
  echo "疑似ルンバの起動に失敗しました" >&2
  tail -n 5 "$fakes"/*.log >&2
  exit 1
fi

device="$("$root/Tools/pick_simulator.sh")"
export TEST_RUNNER_SCREENSHOT_DIR="$output/screenshots"
export TEST_RUNNER_FAKE_ROOMBA_AVAILABLE=1
status=0
xcodebuild test \
  -project "$root/RoombaLocal.xcodeproj" \
  -scheme RoombaLocal \
  -destination "id=$device" \
  -derivedDataPath "$output/derived-ui" \
  -parallel-testing-enabled NO \
  >"$logs/ui-tests.log" 2>&1 || status=$?

grep -E "Test Case .*(passed|failed)|error:|画面の文字|\*\* TEST" "$logs/ui-tests.log" | sort -u | head -n 80 || true
if [ "$status" -ne 0 ]; then
  echo "--- 疑似ルンバの記録 ---"
  tail -n 40 "$fakes"/*.log
fi
exit "$status"
