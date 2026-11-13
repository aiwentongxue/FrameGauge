#!/bin/zsh
set -euo pipefail

project_root="${0:A:h:h}"
output_dir="${1:-${project_root}/build/Dist}"
signing_identity="${FRAMEGAUGE_SIGNING_IDENTITY:-Apple Development: 3044465914@qq.com (8LS94292BG)}"
build_root="$(mktemp -d "${TMPDIR:-/tmp}/framegauge-package.XXXXXX")"
trap 'rm -rf "$build_root"' EXIT
mkdir -p "$output_dir" "$project_root/build"
output_dir="$(cd "$output_dir" && pwd)"
cd "$project_root"
xcodegen generate
xcodebuild -project FrameGauge.xcodeproj -scheme FrameGauge -configuration Release \
  -derivedDataPath "$build_root/DerivedData" CODE_SIGNING_ALLOWED=NO build \
  > "$project_root/build/package-build.log" 2>&1

products="$build_root/DerivedData/Build/Products/Release"
app="$products/FrameGauge.app"
daemon="$products/FrameGaugeDaemon"
test -x "$app/Contents/MacOS/FrameGauge"
test -x "$daemon"
mkdir -p "$app/Contents/Library/LaunchDaemons"
cp "$daemon" "$app/Contents/MacOS/FrameGaugeDaemon"
cp "$project_root/FrameGaugeDaemon/com.iven.framegauge.powermetrics.plist" \
  "$app/Contents/Library/LaunchDaemons/"
xattr -cr "$app"

codesign --force --options runtime --timestamp=none --sign "$signing_identity" \
  --identifier com.iven.framegauge.powermetrics "$app/Contents/MacOS/FrameGaugeDaemon"
codesign --force --options runtime --timestamp=none --sign "$signing_identity" \
  --identifier com.iven.framegauge "$app"
codesign --verify --strict --deep --verbose=2 "$app"

stage="$build_root/DMG-Staging"
mkdir -p "$stage"
ditto "$app" "$stage/FrameGauge.app"
ln -s /Applications "$stage/Applications"
cp "$project_root/README.md" "$stage/README.md"
hdiutil create -quiet -volname FrameGauge -srcfolder "$stage" -format UDZO -ov \
  "$output_dir/FrameGauge-Dev-arm64.dmg"
(cd "$output_dir" && shasum -a 256 FrameGauge-Dev-arm64.dmg \
  > FrameGauge-Dev-arm64.dmg.sha256)
echo "Packaged $output_dir/FrameGauge-Dev-arm64.dmg"
