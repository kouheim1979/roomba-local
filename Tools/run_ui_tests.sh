#!/bin/bash
# シミュレーターで画面の試験をする（macOSとXcodeが必要）。
# 疑似ルンバを 127.0.0.1（正常）と 127.0.0.2（証明書の期限切れ）で起動して使う。
# 使い方: Tools/run_ui_tests.sh [出力先のフォルダー]
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
output="${1:-$root/output}"
logs="$output/logs"
shots="$output/screenshots"
python="${PYTHON:-python3}"
mkdir -p "$logs" "$shots"

# 127.0.0.2 は、Macでは追加しないと使えない。
sudo ifconfig lo0 alias 127.0.0.2 up
nohup "$python" "$root/Tools/fake_roomba.py" --label ui-main --home-pressed --speed 3 \
  >"$logs/fake-ui-main.log" 2>&1 &
main=$!
nohup "$python" "$root/Tools/fake_roomba.py" --label ui-expired --bind 127.0.0.2 \
  --cert expired --home-pressed --speed 3 >"$logs/fake-ui-expired.log" 2>&1 &
expired=$!
trap 'kill $main $expired 2>/dev/null || true' EXIT

# 使えるiPhoneのうち、いちばん新しいiOSのものを選ぶ。
device="$(xcrun simctl list devices available --json | "$python" -c '
import json, re, sys
best = None
for runtime, devices in json.load(sys.stdin)["devices"].items():
    match = re.search(r"iOS-(\d+)-(\d+)", runtime)
    if not match:
        continue
    version = tuple(map(int, match.groups()))
    for device in devices:
        name = device["name"]
        if not name.startswith("iPhone"):
            continue
        rank = (version, "Pro Max" in name, name)
        if best is None or rank > best[0]:
            best = (rank, device["udid"], name)
print(best[1])
print(best[2], ".".join(map(str, best[0][0])), file=sys.stderr)
')"

xcrun simctl boot "$device" 2>/dev/null || true
xcrun simctl bootstatus "$device" -b >/dev/null

export TEST_RUNNER_SCREENSHOT_DIR="$shots"
export TEST_RUNNER_FAKE_ROOMBA_AVAILABLE=1
status=0
xcodebuild test \
  -project "$root/RoombaLocal.xcodeproj" \
  -scheme RoombaLocal \
  -destination "id=$device" \
  -derivedDataPath "$output/derived-ui" \
  -resultBundlePath "$output/ui.xcresult" \
  -parallel-testing-enabled NO \
  >"$logs/ui-tests.log" 2>&1 || status=$?

grep -E "Test Case .*(passed|failed)|error:|\*\* TEST|Executed [0-9]+ test" "$logs/ui-tests.log" | sort -u | head -n 80 || true
exit "$status"
