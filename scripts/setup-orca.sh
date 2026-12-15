#!/usr/bin/env bash
# Run by setup.sh after installing the local projects.
set -euo pipefail
jobs=${1:?Expected the prepared scenarios}
state_dir=${2:?Expected the installer state directory}
project=${3:?Expected the coordinator project}
shift 2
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
for path in "$@"; do
    if ! jq -e --arg path "$path" 'any(.result.repos[]; .path == $path)' <<< "$repos" >/dev/null; then
        "$orca" repo add --path "$path" --json >/dev/null
    fi
done
echo 'In Orca, create a worktree. Under Run on, choose an ISX sandbox. Under Agent, choose OpenCode.'
echo 'If OpenCode is missing, select Blank Terminal and run opencode inside the sandbox.'
for path in "$@"; do
    printf '  %s → %s\n' "${path##*/}" "$(yq -r '[.environmentRecipes[].name] | join(", ")' "$path/orca.yaml")"
done
if [[ ! -s $jobs && ! -d $state_dir/jobs ]]; then
    echo 'To add a separate GitHub account for private triage, rerun the installer with --configure.'
    exit
fi
"$orca" vm recipe doctor keycloak-isx --repo-path "$project" --json | jq -e '.ok' >/dev/null ||
    stop 'Check the Keycloak coordinator recipe in Orca.'

# The ISX recipe returns SSH. Orca keys its managed target by the full runtime ID.
find_coordinator() {
    local owner_id
    owner_id=$(isx list --status=running --format=json | jq -er --arg parent tpl-keycloak-orca '
        [.[] | select(.owner == "orca" and .parent == $parent and .mcp_client) | .owner_id | strings | select(length > 0)]
        | if length > 1 then error("Multiple Keycloak coordinators are running")
          else .[0] // "" end') || return 1
    [[ -n $owner_id ]] || return 0
    "$orca" environment list --json | jq -er --arg target "runtime-ssh-$owner_id" '
        [.result.environments[] | select(.orcadDeployment.sshTargetId == $target)]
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

# Registration is serialized. Orca owns schedules and enabled state after creation.
lock="$project/.git/keycloak-automation.lock"
mkdir "$lock" || stop "Check whether another setup is running ($lock)."
trap 'rmdir "$lock"' EXIT
mkdir -p "$state_dir/jobs"
zone=$(readlink /etc/localtime || true)
automations=$(on_coordinator automations list | jq -ce '.result.automations')
# A removed or renamed scenario must not keep publishing on its old schedule.
obsolete=$(jq -cr --slurpfile jobs "$jobs" --arg workspace "$workspace" '
    ($jobs | map(.name)) as $names |
    .[] | select(.enabled and .workspaceId == $workspace and .agentId == "opencode") |
    select(.name as $name | $names | index($name) == null) | .id' <<< "$automations")
while IFS= read -r id; do
    [[ $id =~ ^[A-Za-z0-9_-]+$ && -f $state_dir/jobs/$id ]] || continue
    installed=$(jq -er --arg id "$id" '.[] | select(.id == $id) | .prompt' <<< "$automations")
    [[ $installed == "$(< "$state_dir/jobs/$id")" ]] ||
        stop "Automation $id was edited in Orca and is still enabled. Review it before continuing."
    on_coordinator automations edit "$id" --disabled >/dev/null
    echo "Paused the previous automation $id. Its history is still available in Orca."
done <<< "$obsolete"

while IFS= read -r job <&3; do
    name=$(jq -er '.name' <<< "$job")
    prompt=$(jq -er '.prompt' <<< "$job")
    existing=$(jq -ce --arg name "$name" '[.[] | select(.name == $name)]' <<< "$automations")
    if [[ $existing == '[]' ]]; then
        schedule=(--trigger "$(jq -er '.schedule' <<< "$job")")
        if [[ $zone == */zoneinfo/* ]]; then schedule+=(--timezone "${zone#*/zoneinfo/}"); fi
        id=$(on_coordinator automations create --name "$name" --workspace "id:$workspace" \
            --provider opencode "${schedule[@]}" --prompt "$prompt" --disabled | jq -er '.result.automation.id')
        echo "Created a paused automation for $name."
    else
        id=$(jq -er --arg workspace "$workspace" '
            select(length == 1) | .[0] | select(.workspaceMode == "existing" and
                .workspaceId == $workspace and .agentId == "opencode") | .id
        ' <<< "$existing") || stop "Review '$name' in Orca. Its configuration differs."
    fi
    [[ $id =~ ^[A-Za-z0-9_-]+$ ]] || stop "Unexpected Orca automation ID."
    previous="$state_dir/jobs/$id"
    if [[ $existing != '[]' ]]; then
        installed=$(jq -er '.[0].prompt' <<< "$existing")
        if [[ $installed != "$prompt" ]]; then
            [[ -f $previous && $installed == "$(< "$previous")" ]] ||
                stop "Preserving '$name' in Orca. Its configuration differs."
            # A changed task or publication policy must be reviewed before scheduling.
            on_coordinator automations edit "$id" --prompt "$prompt" --disabled >/dev/null
            echo "Updated and paused $name. Review it before enabling the schedule."
        fi
    fi
    printf '%s\n' "$prompt" > "$previous"
    printf 'Open Automations → %s → Run now, or run:\n' "$name"
    printf '  %q automations run %q --environment %q\n' "$orca" "$id" "$environment"
done 3< "$jobs"
