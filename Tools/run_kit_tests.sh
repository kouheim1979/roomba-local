#!/bin/bash
# 通信部分（RoombaKit）を、疑似ルンバを相手に試験する（macOSとXcodeが必要）。
# 使い方: Tools/run_kit_tests.sh mac|simulator [出力先のフォルダー]
#   mac        Macの上で試験する
#   simulator  iPhoneシミュレーターの上で試験する（iOSの通信機能を使う）
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
target="${1:-mac}"
output="${2:-$root/output}"
port=18883
fakes="$output/logs/fake-kit-$target"
mkdir -p "$output/logs"

rm -rf "$fakes"
finish() {
  local status=$?
  xargs kill <"$fakes/pids" 2>/dev/null || true
  if [ "$status" -ne 0 ]; then
    echo "--- 疑似ルンバの記録 ---"
    tail -n 60 "$fakes"/*.log
  fi
}
trap finish EXIT
"$root/Tools/start_fake_robots.sh" "$port" "$fakes"

case "$target" in
  mac)
    FAKE_ROOMBA_PORT="$port" swift test --package-path "$root/Packages/RoombaKit" 2>&1 \
      | tee "$output/logs/kit-tests-mac.log"
    ;;
  simulator)
    device="$("$root/Tools/pick_simulator.sh")"
    cd "$root/Packages/RoombaKit"
    TEST_RUNNER_FAKE_ROOMBA_PORT="$port" xcodebuild test \
      -scheme RoombaKit \
      -destination "id=$device" \
      -derivedDataPath "$output/derived-kit" \
      2>&1 | tee "$output/logs/kit-tests-simulator.log" \
      | grep -E "error:|✘|(Suite|Test run) .*(passed|failed)|暗号方式|つながった|\*\* TEST"
    # 相手がいないと試験が飛ばされるため、実際に通信したことも確かめる。
    grep -q "暗号方式（互換方式）" "$output/logs/kit-tests-simulator.log"
    ;;
  *)
    echo "mac か simulator を指定してください" >&2
    exit 2
    ;;
esac
