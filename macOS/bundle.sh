#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
action=${1:-build}
case "$action" in
  build)
    mkdir -p .build
    parent="$PWD/.build"
    ;;
  install)
    parent=$(bash macOS/applications-dir.sh)
    if [[ -z "${MEET_DOCS_APPLICATIONS_DIR:-}" && "$parent" == "$HOME/Applications" ]]; then
      mkdir -p "$parent"
    fi
    if [[ "$parent" != /* || ! -d "$parent" || ! -w "$parent" ]]; then
      echo "アプリの配置先に書き込めません。既存の書き込み可能なフォルダを指定してください。" >&2
      echo "$parent" >&2
      exit 1
    fi
    ;;
  *)
    echo "macOS/bundle.sh は build または install を受け取ります。" >&2
    exit 2
    ;;
esac

if [[ "$(uname -m)" != arm64 ]]; then
  echo "Apple Silicon のネイティブ環境から実行してください。" >&2
  exit 1
fi

stage=$(mktemp -d "$parent/.meet-docs.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
app="$stage/Meet Docs.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

swift build -c release --product MeetDocs
binary_dir=$(swift build -c release --show-bin-path)
cp "$binary_dir/MeetDocs" "$app/Contents/MacOS/MeetDocs"
cp macOS/App/Info.plist "$app/Contents/Info.plist"
cp macOS/Resources/answer-schema.json "$app/Contents/Resources/"
cp macOS/Resources/meeting-standby.png "$app/Contents/Resources/"

mkdir "$stage/MeetDocs.iconset"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" macOS/Resources/MeetRefIcon.png \
    --out "$stage/MeetDocs.iconset/icon_${size}x${size}.png" >/dev/null
  retina=$((size * 2))
  sips -z "$retina" "$retina" macOS/Resources/MeetRefIcon.png \
    --out "$stage/MeetDocs.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$stage/MeetDocs.iconset" -o "$app/Contents/Resources/MeetDocs.icns"

plutil -lint "$app/Contents/Info.plist" >/dev/null
target="$parent/Meet Docs.app"
if [[ "$action" == install ]]; then
  bash macOS/sign.sh "$app" "$target"
else
  codesign --force --sign - --timestamp=none "$app"
  codesign --verify --strict "$app"
fi
swift macOS/install.swift "$action" "$app" "$target"
printf '%s\n' "$target"
