#!/usr/bin/env bash
# ISX opens template repositories. Orca adds a linked worktree after startup.
set -euo pipefail
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
if [[ $# -lt 1 || $# -gt 2 || ! $1 =~ ^orca-[a-z0-9-]+$ ]]; then
    echo "Usage: ${0##*/} <orca-sandbox> [absolute-worktree-path]" >&2
    echo 'For template repositories, press F9 in ISX and choose Gateway.' >&2
    exit 2
fi

isx start "$1"
# Git always lists the main checkout first. Never open it by mistake.
path=$(isx exec "$1" -- git worktree list --porcelain -z | jq -eRrs --arg selected "${2:-}" '
    split("\u0000") | map(select(startswith("worktree ")) | ltrimstr("worktree ")) | .[1:] |
    if length == 0 then error("No linked Orca worktree. Check the workspace in Orca.")
    elif $selected == "" and length == 1 then .[0]
    elif index($selected) then $selected
    else error("Specify one linked worktree from " + tojson) end | @uri')

# Same URL as the idea-backend tool's Gateway action, including on macOS.
url="jetbrains-gateway://connect#idePath=%2Fopt%2Fidea&host=$1&port=22&user=agentuser&type=ssh&deploy=false&projectPath=$path"
if [[ $(uname -s) == Darwin ]]; then opener=open; else opener=xdg-open; fi
"$opener" "$url" || { echo "Install JetBrains Gateway on this laptop and retry." >&2; exit 1; }
