#!/bin/bash
# 署名なしのIPAを作る（macOSとXcodeが必要）。
# 使い方: Tools/build_ipa.sh [出力先のフォルダー]
#
# できたIPAは、そのままではiPhoneに入りません。
# Sideloadly などで、ご自身のApple IDを使って署名し直してください。
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
output="${1:-$root/output}"
derived="$output/derived"
mkdir -p "$output/logs"

xcodebuild build \
  -project "$root/RoombaLocal.xcodeproj" \
  -scheme RoombaLocal \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -derivedDataPath "$derived" \
  CODE_SIGNING_ALLOWED=NO \
  >"$output/logs/build-device.log" 2>&1 || {
    echo "ビルドに失敗しました。エラーの部分だけを表示します。" >&2
    grep -E "error:|BUILD FAILED" "$output/logs/build-device.log" | sort -u | head -n 60 >&2
    exit 1
  }

app="$derived/Build/Products/Release-iphoneos/RoombaLocal.app"
[ -d "$app/PlugIns/RoombaWidget.appex" ] || { echo "ウィジェットが含まれていません" >&2; exit 1; }

staging="$(mktemp -d)"
mkdir -p "$staging/Payload"
cp -R "$app" "$staging/Payload/"

# 署名し直す道具が「必要な権限」を読み取れるよう、仮の署名に権限の一覧を付けておく。
# 本物の署名ではないため、この状態でインストールすることはできない。
group="$(/usr/libexec/PlistBuddy -c 'Print :RLAppGroupIdentifier' "$app/Info.plist")"
entitlements="$staging/entitlements.plist"
/usr/libexec/PlistBuddy \
  -c "Add :com.apple.security.application-groups array" \
  -c "Add :com.apple.security.application-groups:0 string $group" \
  "$entitlements" >/dev/null
codesign --force --sign - --entitlements "$entitlements" --generate-entitlement-der \
  "$staging/Payload/RoombaLocal.app/PlugIns/RoombaWidget.appex"
codesign --force --sign - --entitlements "$entitlements" --generate-entitlement-der \
  "$staging/Payload/RoombaLocal.app"

ipa="$output/RoombaLocal-unsigned.ipa"
rm -f "$ipa"
(cd "$staging" && zip -qry "$ipa" Payload)
rm -rf "$staging"

warnings="$(grep -c "warning:" "$output/logs/build-device.log" || true)"
echo "IPAを作成しました: $(basename "$ipa")（$(du -h "$ipa" | cut -f1 | tr -d ' ')、警告 ${warnings}件）"
