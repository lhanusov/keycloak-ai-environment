#!/usr/bin/env bash
# Run by setup.sh after the recipe has been installed in the main checkout.
set -euo pipefail
project=${1:?Expected the Keycloak checkout path}
root=$(cd "$(dirname "$0")/.." && pwd -P)
stop() { echo "$* Then rerun ./setup.sh." >&2; exit 1; }
pause() { read -r -p "$* Press Enter to continue. " || stop 'Complete the Desktop step.'; }

if [[ $(uname -s) == Linux ]]; then
    orca=orca-ide
else
    orca=orca
    if ! command -v orca >/dev/null; then
        orca="$HOME/Applications/Orca.app/Contents/Resources/bin/orca"
        [[ -x $orca ]] || orca=/Applications/Orca.app/Contents/Resources/bin/orca
    fi
fi
if ! command -v "$orca" >/dev/null || ! repos=$("$orca" repo list --json 2>/dev/null); then
    pause 'Open Orca Desktop. Enable General → Orca CLI and Experimental → Cloud VM in Settings.'
    repos=$("$orca" repo list --json) || stop 'Start Orca Desktop and enable the CLI.'
fi
if ! jq -e --arg path "$project" 'any(.result.repos[]; .path == $path)' <<< "$repos" >/dev/null; then
    "$orca" repo add --path "$project" --json >/dev/null
fi
"$orca" vm recipe doctor keycloak-isx --repo-path "$project" --json | jq -e '.ok' >/dev/null ||
    stop 'Check the Keycloak coordinator recipe in Orca.'

# Orca 1.4.305 names each recipe VM "<project> VM <last eight characters of owner_id>".
# Check the owner and parent in isx before contacting any paired runtime.
find_coordinator() {
    local suffix
    suffix=$(isx list --status=running --format=json | jq -er --arg parent tpl-keycloak-orca '
        [.[] | select(.owner == "orca" and .parent == $parent and .mcp_client and .owner_id) | .owner_id]
        | if length > 1 then error("Multiple Keycloak coordinators are running")
          elif length == 1 then .[0][-8:] else "" end') || return 1
    [[ -n $suffix ]] || return 0
    "$orca" environment list --json | jq -er --arg suffix " VM $suffix" '
        [.result.environments[] | select(.source == "ephemeral-vm" and (.name | endswith($suffix)))]
        | if length > 1 then error("Ambiguous coordinator pairing")
          elif length == 1 then .[0].id else "" end'
}

environment=$(find_coordinator)
if [[ -z $environment ]]; then
    echo "In Orca, enable Settings → Experimental → Cloud VM. Select $project."
    pause 'Resume the coordinator or create one worktree with Run on → Keycloak coordinator. Wait for it to connect.'
    environment=$(find_coordinator)
    [[ -n $environment ]] || stop 'Check that the coordinator is running and paired.'
fi
on_coordinator() { "$orca" "$@" --environment "$environment" --json; }
workspace=$(on_coordinator worktree list | jq -er '
    .result | select(.truncated == false) | [.worktrees[] | select(.isMainWorktree == false)]
    | select(length == 1) | .[0].id') || stop 'Use a dedicated coordinator with one linked worktree.'

name='Keycloak worker smoke test'
prompt=$(< "$root/prompts/coordinator.txt")
schedule=(--trigger '0 9 * * 1-5')
zone=$(readlink /etc/localtime || true)
if [[ $zone == */zoneinfo/* ]]; then schedule+=(--timezone "${zone#*/zoneinfo/}"); fi

# Only serialize registration. Orca owns the saved schedule after creation.
lock="$project/.git/keycloak-automation.lock"
mkdir "$lock" || stop "Check whether another setup is running ($lock)."
trap 'rmdir "$lock"' EXIT
existing=$(on_coordinator automations list | jq -ce --arg name "$name" '
    [.result.automations[] | select(.name == $name)]')
if [[ $existing == '[]' ]]; then
    id=$(on_coordinator automations create --name "$name" --workspace "id:$workspace" \
        --provider opencode "${schedule[@]}" --prompt "$prompt" --disabled | jq -er '.result.automation.id')
    echo 'Created a paused weekday 09:00 automation.'
else
    id=$(jq -er --arg workspace "$workspace" --arg prompt "$prompt" '
        select(length == 1) | .[0] | select(.workspaceMode == "existing" and
            .workspaceId == $workspace and .agentId == "opencode" and .prompt == $prompt) | .id
    ' <<< "$existing") || stop "Review the existing '$name' in Orca. Its configuration differs."
    echo 'Preserved the existing automation and schedule.'
fi
printf 'Open Automations → %s → Run now, or run:\n' "$name"
printf '  %q automations run %q --environment %q\n' "$(command -v "$orca")" "$id" "$environment"
