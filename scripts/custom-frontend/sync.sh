#!/bin/bash
# 把 custom-frontend 分支 rebase 到已安装桌面 App 对应的 nightly tag，
# 然后重新构建 apps/web（桌面 App 会把它作为 Custom Frontend 加载）。
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${T3_CUSTOM_FRONTEND_REPO:-$(cd "$SCRIPT_DIR/../.." && pwd)}"
APP="${T3_CUSTOM_FRONTEND_APP:-/Applications/T3 Code (Nightly).app}"
BRANCH="${T3_CUSTOM_FRONTEND_BRANCH:-custom-frontend}"
STATE_DIR="${T3_CUSTOM_FRONTEND_STATE_DIR:-$HOME/.t3-custom-frontend}"
LOCK_DIR="$STATE_DIR/lock"
MARKER="$STATE_DIR/last-built-tag"
LOG="$STATE_DIR/sync.log"
DEP_FILES=(pnpm-lock.yaml package.json apps/web/package.json packages/shared/package.json)

export PATH="$HOME/.vite-plus/bin:$HOME/.local/share/vite-plus/bin:$HOME/.nvm/versions/node/v22.22.0/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

mkdir -p "$STATE_DIR"
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
  exit 0
fi
trap 'rmdir "$LOCK_DIR" 2>/dev/null || true' EXIT

exec >>"$LOG" 2>&1

log() {
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

notify() {
  /usr/bin/osascript -e "display notification \"$1\" with title \"T3 Custom Frontend\"" >/dev/null 2>&1 || true
}

INFO_PLIST="$APP/Contents/Info.plist"
if [ ! -f "$INFO_PLIST" ]; then
  log "app not found at $INFO_PLIST"
  exit 0
fi
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO_PLIST" 2>/dev/null || true)
if [ -z "$VERSION" ]; then
  log "could not read app version"
  exit 0
fi
TAG="v$VERSION"

cd "$REPO" || {
  log "repo missing: $REPO"
  notify "仓库不存在"
  exit 1
}

if [ -f "$MARKER" ] && [ "$(cat "$MARKER" 2>/dev/null)" = "$TAG" ]; then
  exit 0
fi
log "installed app version $VERSION, syncing to $TAG"
notify "检测到新版本 $VERSION，开始同步"

CURRENT_BRANCH=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || true)
if [ "$CURRENT_BRANCH" != "$BRANCH" ]; then
  log "aborting: expected branch $BRANCH, found $CURRENT_BRANCH"
  notify "同步中止：当前分支不是 $BRANCH"
  exit 1
fi

if [ -n "$(git status --porcelain=v1 --untracked-files=no)" ]; then
  log "aborting: working tree has uncommitted changes"
  notify "同步中止：工作区有未提交改动"
  exit 1
fi

if ! git rev-parse -q --verify "refs/tags/$TAG" >/dev/null 2>&1; then
  if ! git fetch origin "refs/tags/$TAG:refs/tags/$TAG" >/dev/null 2>&1 \
    && ! (git remote get-url upstream >/dev/null 2>&1 && git fetch upstream "refs/tags/$TAG:refs/tags/$TAG" >/dev/null 2>&1); then
    log "tag $TAG not available yet"
    notify "未找到标签 $TAG，稍后重试"
    exit 0
  fi
fi

OLD_HEAD=$(git rev-parse HEAD)
if ! git merge-base --is-ancestor "$TAG" HEAD; then
  if ! git rebase -q "$TAG"; then
    log "rebase onto $TAG failed; aborting"
    git rebase --abort >/dev/null 2>&1 || git reset --hard -q "$OLD_HEAD"
    notify "同步中止：自定义改动与 $TAG 冲突，已回滚"
    exit 1
  fi
fi
NEW_HEAD=$(git rev-parse HEAD)

if [ ! -d "$REPO/node_modules" ] || ! git diff --quiet "$OLD_HEAD" "$NEW_HEAD" -- "${DEP_FILES[@]}"; then
  log "dependencies changed; running vp i --frozen-lockfile"
  if ! vp i --frozen-lockfile >"$STATE_DIR/install.log" 2>&1; then
    log "vp i failed"
    git reset --hard -q "$OLD_HEAD"
    notify "同步失败：依赖安装失败"
    exit 1
  fi
fi

log "building apps/web"
if ! (cd "$REPO/apps/web" && vp build >"$STATE_DIR/build.log" 2>&1); then
  log "vp build failed; restoring $OLD_HEAD"
  git reset --hard -q "$OLD_HEAD"
  notify "同步失败：前端构建失败，已恢复原版本"
  exit 1
fi

printf '%s\n' "$TAG" >"$MARKER"
log "synced and built $TAG"
notify "已同步到 $VERSION"
