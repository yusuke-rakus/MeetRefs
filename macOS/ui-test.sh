#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

bash macOS/bundle.sh build
mkdir -p .build/ui-tests
run=$(mktemp -d "$PWD/.build/ui-tests/run.XXXXXXXX")
app="$run/Meet Docs UI Test.app"
identifier="com.yusukematsumoto.meetdocs.uitestapp.${run##*/}"
cleanup() {
  # XCTest may leave the app running after an automation failure.
  while read -r pid executable; do
    if [[ "$executable" == "$app/Contents/MacOS/MeetDocs" ]]; then
      kill -TERM "$pid" 2>/dev/null || true
    fi
  done < <(ps -axo pid=,comm=)
  defaults delete "$identifier" 2>/dev/null || true
}
trap cleanup EXIT
ditto ".build/Meet Docs.app" "$app"
plutil -replace CFBundleIdentifier -string "$identifier" "$app/Contents/Info.plist"
codesign --force --sign - --timestamp=none "$app"

echo "UI test results: $run"
status=0
TEST_RUNNER_MEET_DOCS_APP="$app" xcodebuild test \
  -project macOS/UITests.xcodeproj -scheme MeetDocsUITests \
  -destination 'platform=macOS,arch=arm64' -parallel-testing-enabled NO \
  -derivedDataPath "$PWD/.build/ui-tests/DerivedData" \
  -resultBundlePath "$run/Tests.xcresult" -quiet || status=$?

if [[ -d "$run/Tests.xcresult" ]]; then
  xcrun xcresulttool export attachments --path "$run/Tests.xcresult" \
    --output-path "$run/video" --filter '*.mp4' || echo "録画の書き出しに失敗しました。" >&2
  xcrun xcresulttool get test-results summary --path "$run/Tests.xcresult" \
    | grep -E '"(passedTests|failedTests|skippedTests|failureText)"' || true
fi
exit "$status"
