#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd -P)"
bundle_name='WeiSearch.app'
legacy_bundle_name='飞书搜索挂件.app'
bundle_id='cn.waneyzai.LingSearchDesk'

fail() {
  printf '\n%s\n' "$1" >&2
  exit 1
}

bundle_identifier() {
  /usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null
}

is_weisearch_app() {
  [[ -d "$1" && ! -L "$1" && "$(bundle_identifier "$1" || true)" == "$bundle_id" ]]
}

if [[ "$(/usr/bin/uname -s)" != Darwin ]]; then
  fail 'WeiSearch 需要在 macOS 上安装。'
fi
macos_version="$(/usr/bin/sw_vers -productVersion)"
if (( ${macos_version%%.*} < 14 )); then
  fail 'WeiSearch 需要 macOS 14 或更新版本。'
fi
case "$(/usr/bin/uname -m)" in
  arm64)
    node_arch=arm64
    node_checksum=d0c68c321161bb2c6483efea9a343010dea8e5e7f60d73c6a7eba140016d662f
    ;;
  x86_64)
    node_arch=x64
    node_checksum=d68bf234a07781141dfca61ae4461c24560f70bd53223d76a41529eb02e8554e
    ;;
  *) fail '当前 Mac 架构没有受支持的 Node.js 发行包。' ;;
esac

existing_installation() {
  local name directory candidate
  for name in "$bundle_name" "$legacy_bundle_name"; do
    for directory in /Applications "$HOME/Applications"; do
      candidate="$directory/$name"
      if is_weisearch_app "$candidate"; then
        printf '%s\n' "$candidate"
        return
      fi
    done
  done
  return 0
}

previous_app="$(existing_installation)"
if [[ -n "$previous_app" ]]; then
  directory="$(dirname "$previous_app")"
elif [[ -w /Applications ]]; then
  directory=/Applications
else
  directory="$HOME/Applications"
fi
installed_app="$directory/$bundle_name"
/bin/mkdir -p "$directory"
if [[ -e "$installed_app" || -L "$installed_app" ]]; then
  [[ "$previous_app" == "$installed_app" ]] ||
    fail "安装位置已有同名项目。请处理该项目后重试：$installed_app"
fi

stage="$directory/.weisearch-install"
(umask 077; /bin/mkdir "$stage") || fail "安装目录正在使用，或上次安装尚未完成。请检查：$stage"
installed=false
cleanup() {
  if [[ -d "$stage/previous.app" && "$installed" == false ]]; then
    if [[ -e "$previous_app" || -L "$previous_app" ]] ||
      ! /bin/mv "$stage/previous.app" "$previous_app"; then
      printf '请从这里恢复上一个版本：%s\n' "$stage/previous.app" >&2
      return
    fi
  fi
  /bin/rm -rf -- "$stage"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

tools_ready() {
  /usr/bin/xcode-select --print-path >/dev/null 2>&1 &&
    /usr/bin/xcrun --find swiftc >/dev/null 2>&1 &&
    /usr/bin/xcrun --sdk macosx --show-sdk-path >/dev/null 2>&1
}

if ! tools_ready; then
  printf '请在 Apple 的窗口确认安装命令行工具。安装完成后，本窗口会自动继续。\n'
  /usr/bin/xcode-select --install || fail '无法启动命令行工具安装。请检查系统的软件更新或当前选中的 Xcode。'
  deadline=$((SECONDS + 2700))
  until tools_ready; do
    if (( SECONDS >= deadline )); then
      fail '命令行工具尚未就绪。安装完成后请重新打开安装脚本。'
    fi
    /bin/sleep 5
  done
fi

export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"
if ! command -v npm >/dev/null || [[ "$(node --use-env-proxy -p 'process.arch' 2>/dev/null || true)" != "$node_arch" ]]; then
  node_version=v22.23.5
  node_release="node-$node_version-darwin-$node_arch"
  archive="$stage/$node_release.tar.xz"
  printf '正在获取 WeiSearch 所需的 Node.js 运行环境…\n'
  /usr/bin/curl --fail --progress-bar --show-error --location --proto '=https' --proto-redir '=https' \
    --connect-timeout 15 --max-time 600 --retry 2 \
    --output "$archive" "https://nodejs.org/dist/$node_version/$node_release.tar.xz"
  actual_checksum="$(/usr/bin/shasum -a 256 "$archive" | /usr/bin/awk '{print $1}')"
  [[ "$actual_checksum" == "$node_checksum" ]] || fail 'Node.js 下载文件校验失败，请重新运行安装脚本。'
  /usr/bin/tar -xf "$archive" -C "$stage"
  export PATH="$stage/$node_release/bin:$PATH"
fi

printf '正在本机编译 WeiSearch…\n'
unset WEISEARCH_DEVELOPER_ID WEISEARCH_NOTARY_PROFILE
export npm_config_cache="$stage/npm-cache"
WEISEARCH_BUILD_DIRECTORY="$stage/build" /bin/bash "$root/scripts/build.sh"
staged_app="$stage/build/$bundle_name"
[[ "$(bundle_identifier "$staged_app" || true)" == "$bundle_id" ]] || fail '构建结果的应用标识不正确。'
/usr/bin/codesign --verify --deep --strict "$staged_app"

app_is_running() {
  /bin/ps -axo comm= | /usr/bin/grep -Fx "$previous_app/Contents/MacOS/$previous_executable" >/dev/null
}
if [[ -n "$previous_app" ]]; then
  is_weisearch_app "$previous_app" || fail "原应用位置已改变：$previous_app"
  previous_executable="$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$previous_app/Contents/Info.plist")"
  if app_is_running; then
    printf '请先退出正在运行的 WeiSearch。退出后，安装会自动继续。\n'
    deadline=$((SECONDS + 300))
    while app_is_running; do
      if (( SECONDS >= deadline )); then
        fail 'WeiSearch 仍在运行。请退出应用后重新安装。'
      fi
      /bin/sleep 2
    done
  fi
  /bin/mv "$previous_app" "$stage/previous.app"
fi
[[ ! -e "$installed_app" && ! -L "$installed_app" ]] || fail "安装位置已有同名项目：$installed_app"
/bin/mv "$staged_app" "$installed_app"
installed=true
register='/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister'
if [[ -x "$register" ]]; then "$register" -f "$installed_app" || true; fi
/usr/bin/mdimport -i "$installed_app" || true
printf '\nWeiSearch 已安装到 %s\n以后可在访达中打开此应用。\n' "$installed_app"
if ! /usr/bin/open "$installed_app"; then
  printf '应用已安装。请在访达中前往上述位置并双击打开。\n' >&2
fi
