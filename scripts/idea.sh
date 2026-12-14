#!/usr/bin/env bash
# Open the remote project with ISX's managed SSH alias and idea-backend.
set -euo pipefail
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
if [[ $# -lt 1 || $# -gt 2 || ! $1 =~ ^[a-zA-Z][a-zA-Z0-9-]*$ ]]; then
    echo "Usage: ${0##*/} <sandbox> [remote-directory]" >&2
    exit 2
fi

isx start "$1"
if [[ $# == 2 ]]; then
    project=$(isx exec "$1" --cwd="$2" -- pwd -P)
else
    # Orca edits a linked worktree. Git lists the main checkout first.
    project=$(isx exec "$1" -- bash -ec '
        if [[ -e .git ]]; then git worktree list --porcelain -z
        else printf "worktree %s\0" "$PWD"; fi
    ' | jq -eRrs '
        split("\u0000") | map(select(startswith("worktree ")) | ltrimstr("worktree ")) |
        if length > 2 then error("Multiple worktrees. Pass the remote directory explicitly.")
        else last end')
fi

# Same URL as the idea-backend tool's Gateway action, including on macOS.
path=$(jq -nr --arg path "$project" '$path | @uri')
url="jetbrains-gateway://connect#idePath=%2Fopt%2Fidea&host=$1&port=22&user=agentuser&type=ssh&deploy=false&projectPath=$path"
if [[ $(uname -s) == Darwin ]]; then opener=open; else opener=xdg-open; fi
"$opener" "$url" || { echo "Install JetBrains Gateway on this laptop and retry." >&2; exit 1; }
