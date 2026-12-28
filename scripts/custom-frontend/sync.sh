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
FAILURE_MARKER="$STATE_DIR/last-alerted-failure"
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

# 更新完成或失败时弹出必须点击确认的模态框，避免错过系统通知（不加声音）。
alert() {
  /usr/bin/osascript -e "display alert \"T3 Custom Frontend\" message \"$1\" as informational" >/dev/null 2>&1 || true
}

# 同一版本的失败只弹一次模态框，后续重试退回普通通知，避免每 5 分钟反复打断。
fail() {
  if [ "$(cat "$FAILURE_MARKER" 2>/dev/null || true)" = "$TAG" ]; then
    notify "$1"
  else
    printf '%s\n' "$TAG" >"$FAILURE_MARKER"
    alert "$1"
  fi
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
  fail "仓库不存在"
  exit 1
}

if [ -f "$MARKER" ] && [ "$(cat "$MARKER" 2>/dev/null)" = "$TAG" ]; then
  exit 0
fi
log "installed app version $VERSION, syncing to $TAG"
notify "检测到新版本 ${VERSION}，开始同步"

CURRENT_BRANCH=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || true)
if [ "$CURRENT_BRANCH" != "$BRANCH" ]; then
  log "aborting: expected branch $BRANCH, found $CURRENT_BRANCH"
  fail "同步中止：当前分支不是 $BRANCH"
  exit 1
fi

if [ -n "$(git status --porcelain=v1 --untracked-files=no)" ]; then
  log "aborting: working tree has uncommitted changes"
  fail "同步中止：工作区有未提交改动"
  exit 1
fi

if ! git rev-parse -q --verify "refs/tags/$TAG" >/dev/null 2>&1; then
  if ! git fetch origin "refs/tags/$TAG:refs/tags/$TAG" >/dev/null 2>&1 \
    && ! (git remote get-url upstream >/dev/null 2>&1 && git fetch upstream "refs/tags/$TAG:refs/tags/$TAG" >/dev/null 2>&1); then
    log "tag $TAG not available yet"
    notify "未找到标签 ${TAG}，稍后重试"
    exit 0
  fi
fi

# 源分支基底严格早于目标分支基底，且源分支相对自身基底的所有提交标题都已在目标分支出现时，视为旧基底重复提交。
commits_covered_by() {
  local src_sha="$1"
  local dst_sha="$2"
  local src_base dst_base missing
  src_base=$(git describe --tags --match 'v*' --abbrev=0 "$src_sha" 2>/dev/null || true)
  dst_base=$(git describe --tags --match 'v*' --abbrev=0 "$dst_sha" 2>/dev/null || true)
  [ -n "$src_base" ] && [ -n "$dst_base" ] || return 1
  [ "$src_base" != "$dst_base" ] || return 1
  git merge-base --is-ancestor "$src_base" "$dst_base" || return 1
  missing=$(LC_ALL=C comm -23 \
    <(git log --format=%s "${src_base}..${src_sha}" | LC_ALL=C sort -u) \
    <(git log --format=%s "${dst_base}..${dst_sha}" | LC_ALL=C sort -u))
  [ -z "$missing" ]
}

# 先拉取其他电脑推到远端的自定义提交，复用它们已经解决过的冲突。
sync_remote_branch() {
  local remotes=()
  local configured remote sha local_base remote_base
  configured=$(git config "branch.$BRANCH.remote" 2>/dev/null || true)
  if [ -n "$configured" ] && [ "$configured" != "." ]; then
    remotes+=("$configured")
  fi
  for remote in fork origin; do
    if [ "$remote" != "$configured" ]; then
      remotes+=("$remote")
    fi
  done
  for remote in "${remotes[@]}"; do
    git remote get-url "$remote" >/dev/null 2>&1 || continue
    if ! git fetch -q "$remote" "$BRANCH" >/dev/null 2>&1; then
      continue
    fi
    sha=$(git rev-parse -q --verify FETCH_HEAD 2>/dev/null || true)
    [ -n "$sha" ] || continue
    if git merge-base --is-ancestor "$sha" HEAD; then
      log "custom branch already includes $remote/$BRANCH ($(git rev-parse --short "$sha"))"
      return 0
    fi
    if git merge-base --is-ancestor HEAD "$sha"; then
      log "fast-forwarding custom branch to $remote/$BRANCH ($(git rev-parse --short "$sha"))"
      git reset --hard -q "$sha"
      return 0
    fi
    if commits_covered_by "$sha" HEAD; then
      log "local branch has newer base and already covers $remote/$BRANCH ($(git rev-parse --short "$sha")); keeping local commits"
      return 0
    fi
    if commits_covered_by HEAD "$sha"; then
      log "remote $remote/$BRANCH has newer base and covers local commit subjects; resetting from $(git rev-parse --short HEAD) to $(git rev-parse --short "$sha")"
      git reset --hard -q "$sha"
      return 0
    fi
    local_base=$(git describe --tags --match 'v*' --abbrev=0 HEAD 2>/dev/null || true)
    remote_base=$(git describe --tags --match 'v*' --abbrev=0 "$sha" 2>/dev/null || true)
    if [ -z "$local_base" ] || [ -z "$remote_base" ]; then
      log "could not determine base tags for local/remote $remote/$BRANCH; aborting remote sync"
      return 1
    fi
    log "syncing custom branch from $remote/$BRANCH ($(git rev-parse --short "$sha")) using --onto from $local_base"
    if ! git rebase --empty=drop -q --onto "$sha" "$local_base"; then
      git rebase --abort >/dev/null 2>&1 || true
      log "rebase onto $remote/$BRANCH failed"
      return 1
    fi
    return 0
  done
  log "no fetchable $BRANCH remote; continuing with local branch"
  return 0
}

OLD_HEAD=$(git rev-parse HEAD)
if ! sync_remote_branch; then
  log "syncing remote custom branch failed; restoring $OLD_HEAD"
  git rebase --abort >/dev/null 2>&1 || git reset --hard -q "$OLD_HEAD"
  fail "同步中止：本地提交与远端 $BRANCH 冲突，已回滚"
  exit 1
fi
if ! git merge-base --is-ancestor "$TAG" HEAD; then
  if ! git rebase -q "$TAG"; then
    log "rebase onto $TAG failed; aborting"
    git rebase --abort >/dev/null 2>&1 || git reset --hard -q "$OLD_HEAD"
    fail "同步中止：自定义改动与 $TAG 冲突，已回滚"
    exit 1
  fi
fi
NEW_HEAD=$(git rev-parse HEAD)

if [ ! -d "$REPO/node_modules" ] || ! git diff --quiet "$OLD_HEAD" "$NEW_HEAD" -- "${DEP_FILES[@]}"; then
  log "dependencies changed; running vp i --frozen-lockfile"
  if ! vp i --frozen-lockfile >"$STATE_DIR/install.log" 2>&1; then
    log "vp i failed"
    git reset --hard -q "$OLD_HEAD"
    fail "同步失败：依赖安装失败"
    exit 1
  fi
fi

log "building apps/web"
if ! (cd "$REPO/apps/web" && vp build >"$STATE_DIR/build.log" 2>&1); then
  log "vp build failed; restoring $OLD_HEAD"
  git reset --hard -q "$OLD_HEAD"
  fail "同步失败：前端构建失败，已恢复原版本"
  exit 1
fi

printf '%s\n' "$TAG" >"$MARKER"
rm -f "$FAILURE_MARKER"
log "synced and built $TAG"
notify "已同步到 $VERSION"
