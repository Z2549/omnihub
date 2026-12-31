#!/bin/bash
# 安装 OmniHub：宿主 -> /Applications/OmniHub.app，模块 -> ~/Library/Application Support/OmniHub/Modules。
# 会退出旧版 OmniFive / 五个独立应用、移除其登录项，并清理旧 .app 与旧支持目录。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC_APP="${1:-$ROOT/build/OmniHub.app}"
SRC_MODULES="${2:-$ROOT/build/Modules}"
DEST_APP="/Applications/OmniHub.app"
SUPPORT_DIR="$HOME/Library/Application Support/OmniHub"
DEST_MODULES="$SUPPORT_DIR/Modules"

if [[ ! -d "$SRC_APP" || ! -d "$SRC_MODULES" ]]; then
  echo "找不到 $SRC_APP 或 $SRC_MODULES，请先运行 ./scripts/assemble.sh" >&2
  exit 1
fi

echo "==> 退出正在运行的 OmniHub、旧版 OmniFive 与旧版独立应用"
osascript -e 'tell application "OmniFive" to quit' >/dev/null 2>&1 || true
osascript -e 'tell application "OmniHub" to quit' >/dev/null 2>&1 || true
pkill -x OmniFive 2>/dev/null || true
pkill -x OmniHub 2>/dev/null || true
for name in Atoll AltSwitch Ocomenu TerminalHotKey MuKong; do
  killall -TERM "$name" 2>/dev/null || true
done
sleep 1
for name in Atoll AltSwitch Ocomenu TerminalHotKey MuKong; do
  killall -KILL "$name" 2>/dev/null || true
done

echo "==> 移除旧版应用的登录项并删除旧 .app 本体"
osascript -e 'tell application "System Events" to delete (every login item whose name is "OmniFive")' >/dev/null 2>&1 || true
for dir in "/Applications" "$HOME/Applications"; do
  if [[ -d "$dir/OmniFive.app" && "$dir/OmniFive.app" != "$DEST_APP" ]]; then
    rm -rf "$dir/OmniFive.app"
  fi
done
rm -rf "$HOME/Library/Application Support/OmniFive"
for name in Atoll AltSwitch Ocomenu TerminalHotKey MuKong; do
  osascript -e "tell application \"System Events\" to delete (every login item whose name is \"$name\")" >/dev/null 2>&1 || true
  for dir in "/Applications" "$HOME/Applications"; do
    if [[ -d "$dir/$name.app" && "$dir/$name.app" != "$DEST_APP" ]]; then
      rm -rf "$dir/$name.app"
    fi
  done
done

echo "==> 安装宿主到 $DEST_APP"
rm -rf "$DEST_APP"
ditto "$SRC_APP" "$DEST_APP"
xattr -dr com.apple.quarantine "$DEST_APP" 2>/dev/null || true
codesign --verify --strict "$DEST_APP"

echo "==> 安装模块到 $DEST_MODULES"
mkdir -p "$SUPPORT_DIR"
rm -rf "$DEST_MODULES"
ditto "$SRC_MODULES" "$DEST_MODULES"
xattr -dr com.apple.quarantine "$DEST_MODULES" 2>/dev/null || true

echo "==> 启动 OmniHub（首次启动会自动注册登录项）"
open "$DEST_APP"
echo "完成。"