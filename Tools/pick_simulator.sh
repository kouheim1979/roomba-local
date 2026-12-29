#!/bin/bash
# 試験に使うiPhoneシミュレーターを1台選び、起動して、その識別子を出力する（macOSとXcodeが必要）。
# いま選ばれているXcodeで使えるもののうち、いちばん新しいiOSのものを選ぶ。
set -euo pipefail

limit="$(xcrun --sdk iphonesimulator --show-sdk-version)"
device="$(xcrun simctl list devices available --json | "${PYTHON:-python3}" -c '
import json, re, sys
limit = tuple(map(int, sys.argv[1].split(".")[:2]))
best = None
for runtime, devices in json.load(sys.stdin)["devices"].items():
    match = re.search(r"iOS-(\d+)-(\d+)", runtime)
    if not match:
        continue
    version = tuple(map(int, match.groups()))
    if version > limit:
        continue
    for device in devices:
        name = device["name"]
        if not name.startswith("iPhone"):
            continue
        rank = (version, "Pro Max" in name, name)
        if best is None or rank > best[0]:
            best = (rank, device["udid"], name)
if best is None:
    sys.exit("使えるiPhoneシミュレーターがありません")
print("シミュレーター:", best[2], "iOS", ".".join(map(str, best[0][0])), file=sys.stderr)
print(best[1])
' "$limit")"

xcrun simctl boot "$device" 2>/dev/null || true
xcrun simctl bootstatus "$device" -b >/dev/null
echo "$device"
