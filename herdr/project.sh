#!/usr/bin/env bash
# Create a project workspace in the running herdr server.
# Usage: project.sh [root] [name]     (defaults: ~/Work/Gitprojects/keycloak, keycloak)
# Set HERDR_LAYOUT_SESSION=<name> to target a named session instead of the default.
#
# Tabs:
#   agents    pi (left, large) | shell (top right) / spare shell (bottom right)
#   bob       IBM Bob
#   review    live git status + diff stat
#   schedule  Automations board (pi jobs) | Bob timers
set -euo pipefail

root=${1:-$HOME/Work/Gitprojects/keycloak}
name=${2:-$(basename "$root")}
[[ -d $root ]] || { echo "No such directory: $root" >&2; exit 1; }

h=(herdr)
[[ -z ${HERDR_LAYOUT_SESSION:-} ]] || h+=(--session "$HERDR_LAYOUT_SESSION")

plugin_root=$(herdr plugin list --plugin dnzzl.automations --json | jq -r '.. | objects | select(has("plugin_root")) | .plugin_root' | head -n1)
auto_bin=$plugin_root/bin/herdr-automations
[[ -n $plugin_root && -x $auto_bin ]] || { echo "Automations plugin binary not found: $auto_bin" >&2; exit 1; }

split() { # <pane> <right|down> <ratio> -> new pane id
    "${h[@]}" pane split "$1" --direction "$2" --ratio "$3" --cwd "$root" --no-focus | jq -r '.result.pane.pane_id'
}

# agents tab: the workspace's first tab
ws=$("${h[@]}" workspace create --cwd "$root" --label "$name" --focus)
ws_id=$(jq -r '.result.workspace.workspace_id' <<<"$ws")
agents_pane=$(jq -r '.result.root_pane.pane_id' <<<"$ws")
"${h[@]}" tab rename "$(jq -r '.result.tab.tab_id' <<<"$ws")" agents >/dev/null
shell_pane=$(split "$agents_pane" right 0.6)
split "$shell_pane" down 0.5 >/dev/null
"${h[@]}" pane run "$agents_pane" pi >/dev/null

new_tab() { # <label> -> root pane id
    "${h[@]}" tab create --workspace "$ws_id" --cwd "$root" --label "$1" --no-focus | jq -r '.result.root_pane.pane_id'
}

bob_pane=$(new_tab bob)
"${h[@]}" pane run "$bob_pane" bob >/dev/null

review_pane=$(new_tab review)
if command -v watch >/dev/null 2>&1; then
    "${h[@]}" pane run "$review_pane" "watch -n 5 -t 'git status -sb; echo; git diff --stat'" >/dev/null
else
    "${h[@]}" pane run "$review_pane" "git status -sb; git diff --stat" >/dev/null
fi

board_pane=$(new_tab schedule)
timers_pane=$(split "$board_pane" right 0.6)
"${h[@]}" pane run "$board_pane" "$auto_bin pane" >/dev/null
if command -v watch >/dev/null 2>&1 && command -v systemctl >/dev/null 2>&1; then
    "${h[@]}" pane run "$timers_pane" "watch -n 30 -t \"systemctl --user list-timers 'bob-*' --all\"" >/dev/null
fi

echo "Created workspace '$name' ($ws_id) at $root"
