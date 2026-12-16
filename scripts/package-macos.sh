#!/bin/bash
# Build local-signature macOS downloads. Notarized builds use build.sh --release.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$root"

if [[ -n "${WEISEARCH_DEVELOPER_ID:-}" || -n "${WEISEARCH_NOTARY_PROFILE:-}" ]]; then
  echo '已配置签名或公证。请使用 ./scripts/build.sh --release 构建公证版本。' >&2
  exit 1
fi
version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 1
arch="$(uname -m)"
base="WeiSearch-$version-macos-$arch"
out="$root/dist/$version-macos-$arch"
mkdir -p "$out"
stage="$(mktemp -d "$root/dist/.package-XXXXXXXX")"
mount="$stage/mount"
cleanup() {
  if mount | grep -Fq " on $mount ("; then
    hdiutil detach -quiet "$mount" || return
  fi
  rm -rf "$stage"
}
trap cleanup EXIT

mkdir "$stage/volume" "$stage/output" "$mount"
WEISEARCH_BUILD_DIRECTORY="$stage/volume" ./scripts/build.sh
cp LICENSE "$stage/volume/LICENSE.txt"
cd "$stage"
ditto -c -k --sequesterRsrc volume "output/$base.zip"
ln -s /Applications volume/Applications
hdiutil create -quiet -volname "WeiSearch $version" -fs HFS+ -format UDZO \
  -srcfolder volume "output/$base.dmg"
hdiutil verify -quiet "output/$base.dmg"
hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$mount" "output/$base.dmg"
[[ "$(readlink "$mount/Applications")" == /Applications ]]
ditto -x -k "output/$base.zip" extracted
for directory in "$mount" extracted; do
  cmp "$directory/LICENSE.txt" "$root/LICENSE"
  app="$directory/WeiSearch.app"
  codesign --verify --deep --strict "$app"
  cmp "$app/Contents/MacOS/WeiSearch" volume/WeiSearch.app/Contents/MacOS/WeiSearch
  [[ "$(lipo -archs "$app/Contents/MacOS/WeiSearch")" == "$arch" ]]
  [[ "$(readlink "$app/Contents/MacOS/node")" == web-search-node ]]
done
hdiutil detach -quiet "$mount"
# Load the actual packaged web adapter without sending a search or using a key.
result="$(printf '{}' | extracted/WeiSearch.app/Contents/MacOS/node --use-env-proxy \
  extracted/WeiSearch.app/Contents/Resources/WebSearchMCP/search.mjs)"
[[ "$result" == '{"error":"input"}' ]]
cd output
shasum -a 256 "$base.dmg" "$base.zip" > SHA256SUMS.txt
shasum -a 256 -c SHA256SUMS.txt
mv "$base.dmg" "$base.zip" SHA256SUMS.txt "$out/"
echo "$out"
