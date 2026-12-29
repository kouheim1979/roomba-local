#!/bin/bash
# 試験用の疑似ルンバを、条件を変えて8台起動する（macOS / Linux）。
# 使い方: Tools/start_fake_robots.sh [基準ポート] [ログの置き場所]
set -eu

base="${1:-18883}"
logs="${2:-$(mktemp -d)}"
here="$(cd "$(dirname "$0")" && pwd)"
python="${PYTHON:-python3}"
mkdir -p "$logs"

launch() { # 区別名 ポート 追加の引数…
  local label="$1" port="$2"
  shift 2
  nohup "$python" "$here/fake_roomba.py" --label "$label" --port "$port" "$@" \
    >"$logs/$label.log" 2>&1 &
  echo $! >>"$logs/pids"
}

launch main "$base" --home-pressed --split-password-reply --speed 8
launch expired "$((base + 1))" --cert expired --no-discovery --home-pressed --speed 8
launch not-pairing "$((base + 2))" --no-discovery
launch dropping "$((base + 3))" --no-discovery --drop-after 3 --speed 8
launch unresponsive "$((base + 4))" --no-discovery --ignore-commands --no-suback --speed 8
launch only-sha256 "$((base + 5))" --no-discovery --ciphers AES128-SHA256 --speed 8
launch slow-release "$((base + 6))" --no-discovery --refuse-after-close 3 --speed 8
launch silent-mismatch "$((base + 7))" --no-discovery --ciphers AES128-SHA256 --silent-on-mismatch

for _ in $(seq 1 60); do
  ready="$(grep -l '待受開始' "$logs"/*.log 2>/dev/null | wc -l | tr -d ' ')"
  [ "$ready" -ge 8 ] && echo "疑似ルンバを8台起動しました" && exit 0
  sleep 0.5
done
echo "疑似ルンバの起動に失敗しました" >&2
tail -n 5 "$logs"/*.log >&2
exit 1
