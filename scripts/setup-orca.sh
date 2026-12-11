#!/usr/bin/env bash
# Register the smoke test on the Orca server inside the coordinator sandbox.
set -euo pipefail

if [[ $# -lt 2 || $# -gt 3 ]]; then
    echo 'Usage: scripts/setup-orca.sh <coordinator-environment> <workspace-selector> [IANA-timezone]' >&2
    exit 2
fi
root=$(cd "$(dirname "$0")/.." && pwd -P)
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
case "$(uname -s)" in
    Linux) orca=orca-ide ;;
    Darwin)
        orca=orca
        if ! command -v "$orca" >/dev/null; then
            orca="$HOME/Applications/Orca.app/Contents/Resources/bin/orca"
            [[ -x $orca ]] || orca=/Applications/Orca.app/Contents/Resources/bin/orca
        fi ;;
    *) echo 'Use the Orca Desktop CLI on Linux or macOS.' >&2; exit 1 ;;
esac
if ! command -v "$orca" >/dev/null; then
    echo 'Register the Orca CLI in Settings → General → Orca CLI and rerun this command.' >&2
    exit 1
fi

# A recipe VM is a paired runtime. Address its server explicitly so the
# automation uses that sandbox's OpenCode, credentials and isx MCP tools.
environment=$("$orca" environment show --environment "$1" --json |
    jq -er '.result.environment | select(.source == "ephemeral-vm") | .id') || {
    echo 'Select the coordinator recipe environment from the Orca environment list.' >&2
    exit 1
}
on_coordinator() { "$orca" "$@" --environment "$environment" --json; }
workspace=$(on_coordinator worktree show --worktree "$2" | jq -er '.result.worktree.id')
name='Keycloak worker smoke test'
prompt=$(< "$root/prompts/coordinator.txt")
schedule=(--trigger weekdays --time 09:00)
if [[ $# == 3 ]]; then schedule+=(--timezone "$3"); fi

# Serialize the list/create pair across concurrent invocations on this laptop.
state="${XDG_STATE_HOME:-$HOME/.local/state}/keycloak-ai-environment"
mkdir -p "$state"
lock="$state/automation-registration.lock"
if ! mkdir "$lock"; then
    echo "Another registration may be running. If it has exited, remove the empty directory $lock and retry." >&2
    exit 1
fi
trap 'rmdir "$lock"' EXIT
existing=$(on_coordinator automations list | jq -ce --arg name "$name" '
    [.result.automations[] | select(.name == $name)]')
if [[ $existing == '[]' ]]; then
    id=$(on_coordinator automations create --name "$name" --workspace "id:$workspace" \
        --provider opencode "${schedule[@]}" \
        --prompt "$prompt" --disabled | jq -er '.result.automation.id')
    printf 'Created a paused weekday 09:00 automation.\n'
else
    id=$(jq -er --arg workspace "$workspace" --arg prompt "$prompt" '
        select(length == 1) | .[0] | select(.workspaceMode == "existing" and
            .workspaceId == $workspace and .agentId == "opencode" and .prompt == $prompt) | .id
    ' <<< "$existing") || {
        echo "An existing automation named '$name' has a different configuration. Review it in Orca." >&2
        exit 1
    }
    printf 'Found the existing automation. Its saved schedule and settings are preserved.\n'
fi
printf 'Open Automations → %s → Run now, or run:\n' "$name"
printf '  %q automations run %q --environment %q\n' "$orca" "$id" "$environment"
