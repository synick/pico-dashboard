#!/usr/bin/env bash
# Update pico-dash from its git remote and restart it if anything changed.
#
#   bash deploy/update.sh            # update if origin has new commits
#   bash deploy/update.sh --force    # rebuild and restart even if up to date
#
# Run on the machine that runs the dashboard, in a git clone of the repo
# (not an unpacked tarball). Your .env and the history volume are kept.
# The auto-update timer (deploy/install-auto-update.sh) runs this daily.
set -euo pipefail

cd "$(dirname "$0")/.."
FORCE=0
[ "${1:-}" = "--force" ] && FORCE=1

log() { echo "$(date '+%F %T')  $*"; }

# One update at a time (the timer and a manual run could overlap).
exec 9>"${TMPDIR:-/tmp}/pico-dash-update.lock"
if ! flock -n 9; then
    log "Another update is already running."
    exit 0
fi

if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    log "Not a git clone: clone the repo instead of copying it, then run this again."
    exit 1
fi
if ! git remote get-url origin >/dev/null 2>&1; then
    log "No 'origin' remote. Add one:  git remote add origin <GitHub repo URL>"
    exit 1
fi
if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
    log "Local changes to tracked files; not updating over them:"
    git status --short --untracked-files=no
    exit 1
fi

BRANCH=$(git rev-parse --abbrev-ref HEAD)
git fetch --quiet origin "$BRANCH"
LOCAL=$(git rev-parse HEAD)
REMOTE=$(git rev-parse "origin/$BRANCH")

if [ "$LOCAL" = "$REMOTE" ] && [ "$FORCE" = 0 ]; then
    log "Up to date at $(git rev-parse --short HEAD)."
    exit 0
fi

if [ "$LOCAL" != "$REMOTE" ]; then
    log "Updating $(git rev-parse --short "$LOCAL") → $(git rev-parse --short "$REMOTE"):"
    git log --oneline "$LOCAL..$REMOTE" | sed 's/^/    /'
    git merge --ff-only --quiet "origin/$BRANCH"
fi

DOCKER="docker"
docker info >/dev/null 2>&1 || DOCKER="sudo docker"

# Stamp the image with the commit so the System screen shows what's running.
export APP_VERSION
APP_VERSION="$(git rev-parse --short HEAD) $(git log -1 --format=%cs)"

log "Building and restarting..."
$DOCKER compose up -d --build
$DOCKER image prune -f >/dev/null

# Wait for the new container to answer before calling it done.
PORT=$(grep -E '^PORT=' .env 2>/dev/null | cut -d= -f2- || true)
for _ in $(seq 1 30); do
    if curl -fsS "http://127.0.0.1:${PORT:-8080}/api/health" >/dev/null 2>&1; then
        log "pico-dash is running $APP_VERSION."
        exit 0
    fi
    sleep 2
done
log "The dashboard didn't answer within 60 s after the update. Check: docker compose logs"
exit 1
