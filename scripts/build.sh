#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
developer_id="${WEISEARCH_DEVELOPER_ID:-}"
notary_profile="${WEISEARCH_NOTARY_PROFILE:-}"
if [[ "${1:-}" == "--release" || -n "$developer_id" || -n "$notary_profile" ]]; then
  if [[ "$developer_id" != 'Developer ID Application: '* || -z "$notary_profile" ]]; then
    echo '分发构建需要 Developer ID Application 证书名称及 notarytool 钥匙串配置名。' >&2
    exit 1
  fi
  if ! security find-identity -v -p codesigning | grep -F "\"$developer_id\"" >/dev/null; then
    echo '找不到可用的 Developer ID Application 签名证书和私钥。' >&2
    exit 1
  fi
fi

sign_code() {
  local entitlements="$1"
  shift
  if [[ -n "$developer_id" ]]; then
    codesign --force --sign "$developer_id" --options runtime --timestamp \
      --entitlements "$entitlements" "$@"
  else
    codesign --force --sign - "$@"
  fi
}

architecture="$(uname -m)"
node_architecture="$(node --use-env-proxy -p 'process.arch' 2>/dev/null)" || {
  echo "请安装支持 --use-env-proxy 的 Node.js（22.21.0 或更新版本）。" >&2
  exit 1
}
if [[ "$architecture:$node_architecture" != "arm64:arm64" && "$architecture:$node_architecture" != "x86_64:x64" ]]; then
  echo "Node.js 架构（$node_architecture）与当前构建目标（$architecture）不一致。" >&2
  exit 1
fi
build_directory="${WEISEARCH_BUILD_DIRECTORY:-$root/dist}"
out="$build_directory/WeiSearch.app"
mkdir -p "$build_directory"
stage="$(mktemp -d "$build_directory/.build-XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/WeiSearch.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$root/Resources/Info.plist" "$app/Contents/Info.plist"
cp "$root/Resources/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"

runtime="$(node -p 'process.execPath')"
node_root="$(cd "$(dirname "$runtime")/.." && pwd -P)"
npm_cli="$(node -p 'require("node:fs").realpathSync(process.argv[1])' "$(command -v npm)")"
npm_root="$(cd "$(dirname "$npm_cli")/.." && pwd -P)"
[[ -f "$npm_root/bin/npm-cli.js" && -f "$npm_root/LICENSE" ]] || { echo "请使用带 npm 的 Node.js 发行版。" >&2; exit 1; }
cp -R "$npm_root" "$app/Contents/Resources/npm"
if [[ -f "$node_root/LICENSE" ]]; then
  node_license="$node_root/LICENSE"
else
  node_license="$node_root/share/doc/node/LICENSE"
fi
web="$app/Contents/Resources/WebSearchMCP"
mkdir -p "$web"
cp "$root"/WebSearchMCP/{package.json,package-lock.json,search.mjs} "$web/"
cp "$node_license" "$web/Node-LICENSE"
npm ci --prefix "$web" --omit=dev --ignore-scripts --no-audit --no-fund
cp "$runtime" "$app/Contents/MacOS/web-search-node"
sign_code "$root/Resources/Node.entitlements" --identifier cn.waneyzai.LingSearchDesk.node "$app/Contents/MacOS/web-search-node"
ln -s web-search-node "$app/Contents/MacOS/node"

xcrun swiftc -parse-as-library -swift-version 5 -O -target "$architecture-apple-macos14.0" "$root"/Sources/*.swift -o "$app/Contents/MacOS/WeiSearch"
sign_code "$root/Resources/WeiSearch.entitlements" --identifier cn.waneyzai.LingSearchDesk "$app"
if [[ -n "$developer_id" ]]; then
  archive="$stage/WeiSearch-notary.zip"
  ditto -c -k --sequesterRsrc --keepParent "$app" "$archive"
  xcrun notarytool submit "$archive" --keychain-profile "$notary_profile" --wait
  xcrun stapler staple "$app"
  xcrun stapler validate "$app"
  spctl --assess --type execute --verbose=2 "$app"
  # The submission ZIP predates stapling. Ship only the validated application.
  version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")"
  download="WeiSearch-$version-$architecture.zip"
  ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/$download"
fi
codesign --verify --deep --strict "$app"
if [[ -e "$out" ]]; then
  id="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$out/Contents/Info.plist")"
  [[ "$id" == cn.waneyzai.LingSearchDesk ]] || { echo "目标目录属于其他应用：$out" >&2; exit 1; }
  mv "$out" "$stage/previous.app"
fi
if ! mv "$app" "$out"; then
  if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$out"; fi
  exit 1
fi
if [[ -n "$developer_id" ]]; then
  mv "$stage/$download" "$build_directory/$download"
  echo "$build_directory/$download"
fi
echo "$out"
