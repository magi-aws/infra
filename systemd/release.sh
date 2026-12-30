#!/usr/bin/env bash
# Puts the newest released app and engine on this server. GitHub moves the `live` branch after the tests pass;
# this script follows it. The server asks GitHub, so GitHub holds no key to the server.
set -euo pipefail
live=${MAGI_LIVE:-/home/ubuntu/magi-dev/live}
work=${MAGI_RELEASE_DIR:-/home/ubuntu/magi-dev/release}
source=${MAGI_SOURCE:-https://github.com/magi-aws}
restart=${MAGI_RESTART:-sudo -n systemctl restart magi}
health=${MAGI_HEALTH:-http://127.0.0.1:8000/}
export PATH="$HOME/.local/node/bin:$PATH" GIT_TERMINAL_PROMPT=0
mkdir -p "$work"
exec 9> "$work/lock"
flock -n 9 || exit 0

declare -A now next
changed=
for repo in app multi-agent-system; do
  now[$repo]=$(git -C "$live/$repo" rev-parse HEAD)
  next[$repo]=$(git ls-remote "$source/$repo.git" refs/heads/live | cut -f1)
  # Nothing has been released from this repository yet.
  [[ ${next[$repo]} =~ ^[a-f0-9]{40}$ ]] || next[$repo]=${now[$repo]}
  [[ ${next[$repo]} == "${now[$repo]}" ]] || changed=1
done
[[ -n $changed ]] || exit 0
wanted="${next[app]} ${next[multi-agent-system]}"
# A release that failed stays off until a new one arrives.
[[ $(cat "$work/failed" 2>/dev/null) != "$wanted" ]] || exit 0
echo "Releasing app ${next[app]:0:7}, engine ${next[multi-agent-system]:0:7}"
echo "$wanted" > "$work/failed"

for repo in app multi-agent-system; do
  git -C "$live/$repo" diff --quiet HEAD || { echo "$live/$repo has local changes. Nothing was released." >&2; exit 1; }
  [[ ${next[$repo]} == "${now[$repo]}" ]] || git -C "$live/$repo" fetch -q --no-tags "$source/$repo.git" live
done

# Packages are installed by hand: they are shared with the running version.
same() { git -C "$live/$1" diff --quiet "${now[$1]}" "${next[$1]}" -- "${@:2}"; }
same app frontend/package-lock.json backend/pyproject.toml backend/requirements.txt && same multi-agent-system pyproject.toml ||
  { echo "This release changes packages. Install them on the server, then check it out by hand." >&2; exit 1; }

# Build beside the running version, so a broken build changes nothing.
build="$work/build"
rm -rf "$build"; mkdir "$build"
git -C "$live/app" archive "${next[app]}" frontend | tar -x -C "$build"
ln -s "$(readlink -f "$live/app/frontend/node_modules")" "$build/frontend/node_modules"
(cd "$build/frontend" && npm run build > "$work/build.log" 2>&1) || { tail -20 "$work/build.log" >&2; exit 1; }
[[ -f $build/frontend/dist/index.html && -f $build/frontend/dist-admin/index.html ]]

ready() {
  for _ in {1..45}; do
    curl -fsS -o /dev/null --max-time 3 "$health" 2>/dev/null && return 0 # a bare return inside a trap repeats the old failure
    sleep "${MAGI_POLL:-1}"
  done
  return 1
}
# nginx mounts these two folders, so their contents change and the folders themselves stay.
# New files come first and old ones leave last, so a page never asks for a file that is missing.
publish() {
  for folder in dist dist-admin; do
    mkdir -p "$live/app/frontend/$folder"
    rsync -rlc --exclude=/index.html "$1/$folder/" "$live/app/frontend/$folder/"
    rsync -rlc --delete-after "$1/$folder/" "$live/app/frontend/$folder/"
  done
}
old="$work/previous"
back() {
  trap - ERR
  echo "The new version did not start. Going back to the previous one." >&2
  for repo in app multi-agent-system; do git -C "$live/$repo" checkout -q --detach "${now[$repo]}"; done
  [[ ! -d $old/dist || ! -d $old/dist-admin ]] || publish "$old"
  $restart
  ready && echo "The previous version is running again." >&2
  exit 1
}
rm -rf "$old"; mkdir "$old"
for folder in dist dist-admin; do [[ ! -d $live/app/frontend/$folder ]] || cp -a "$live/app/frontend/$folder" "$old/"; done
trap back ERR
for repo in app multi-agent-system; do git -C "$live/$repo" checkout -q --detach "${next[$repo]}"; done
publish "$build/frontend"
$restart
ready
trap - ERR
rm -rf "$work/failed" "$build"
echo "Live: app ${next[app]:0:7}, engine ${next[multi-agent-system]:0:7}"
