#!/usr/bin/env bash
# Run IBM Bob headless in a fresh git worktree of a repo. Used by the bob-* systemd timers,
# because the Herdr Automations plugin cannot start Bob (it is not a `herdr agent start` kind).
# Usage: bob-scheduled.sh <name> <repo> <prompt>
# Result: <worktree-root>/<repo>/auto-bob-<name>-<timestamp>, log in ~/.local/state/bob-scheduled/.
set -euo pipefail

(( $# == 3 )) || { echo "Usage: ${0##*/} <name> <repo> <prompt>" >&2; exit 2; }
name=$1 repo=${2/#\~/$HOME} prompt=$3

state=$HOME/.local/state/bob-scheduled
stamp=$(date +%Y%m%d-%H%M%S)
branch=auto/bob-$name-$stamp
worktree=$HOME/.herdr/worktrees/$(basename "$repo")/auto-bob-$name-$stamp
log=$state/$name-$stamp.log
mkdir -p "$state"

# Serialize runs of the same job.
exec 9>"$state/$name.lock"
flock -n 9 || { echo "$name is still running; skipping" >>"$state/$name.skipped.log"; exit 0; }

git -C "$repo" worktree add -q -b "$branch" "$worktree" HEAD
cd "$worktree"
exec bob run --workspace "$worktree" --trust --max-turns "${BOB_MAX_TURNS:-60}" "$prompt" >"$log" 2>&1
