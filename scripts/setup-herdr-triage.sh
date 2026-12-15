#!/usr/bin/env bash
set -euo pipefail
fail() { printf 'triage setup: %s\n' "$*" >&2; exit 1; }
[[ $# == 2 ]] || fail 'Give the running coordinator machine and an existing Herdr workspace ID.'
machine=$1 workspace=$2
[[ $machine =~ ^[A-Za-z0-9_-]+$ && $workspace =~ ^[A-Za-z0-9._:-]+$ ]] ||
    fail 'Invalid machine or workspace ID.'
repo=$(cd "$(dirname "$0")/.." && pwd -P)
source "$repo/scripts/render-herdr-templates.sh"
config="$HOME/.config/keycloak-ai-environment/herdr"
app="$HOME/.local/share/keycloak-ai-environment/herdr"
state="$HOME/.local/state/keycloak-ai-environment/herdr"
bin="$HOME/.local/bin"
settings="$config/settings.yaml"
[[ -f $settings && -n $(yq -r '.private_github // ""' "$settings") ]] ||
    fail 'Configure the private ISX account first.'
for tool in isx herdr herdr-automations jq yq python3; do
    command -v "$tool" >/dev/null || fail "Install $tool with normal setup first."
done
workdir=/home/agentuser/sandbox
job_dir="$config/automations"
expected="$job_dir/automations.yaml"
isx list --format=json | jq -e --arg machine "$machine" '
    any(.[]; .name == $machine and .parent == "tpl-coordinator" and
        .status == "running" and .mcp_client == true)' >/dev/null ||
    fail 'Select a running, MCP-enabled tpl-coordinator instance.'
herdr --machine "$machine" pane list --workspace "$workspace" | jq -e --arg workdir "$workdir" '
    .result.panes // [] | any(.[]; .cwd == $workdir)' >/dev/null ||
    fail 'Open a Herdr workspace in /home/agentuser/sandbox on the coordinator.'
isx exec "$machine" -- bash -ec '
    command -v pi >/dev/null
    grep -qF "https://mcp.isx.internal/mcp" "$HOME/.pi/agent/mcp.json"
    test -r "$HOME/.pi/agent/extensions/keycloak-coordinator.js"
    test -r /mnt/keycloak-ai-policy/providers.json
    test -d "$1"
    ! git -C "$1" rev-parse --is-inside-work-tree >/dev/null 2>&1
' _ "$workdir" || fail 'Coordinator needs the Pi coordinator tool, native ISX MCP registration, the private policy, and a non-Git sandbox.'

umask 077
stage=$(mktemp -d "${TMPDIR:-/tmp}/keycloak-triage.XXXXXXXX")
trap 'find "$stage" -depth -delete' EXIT
provider=$(yq -er '.provider' "$settings")
worker_suffix=$(yq -r '.keycloak_suffix // ""' "$settings")
selected=$(selected_providers "$provider")
approved=$(private_providers "$config/private-policy/providers.json" "$selected")
workers=()
: >"$stage/jobs.jsonl"
for scenario in "$config"/scenarios/*.yaml; do
    [[ -f $scenario ]] || continue
    KEYCLOAK_WORKER_SUFFIX="$worker_suffix" bash "$repo/scripts/render-herdr-automation.sh" "$scenario" \
        "$workspace" "$workdir" "$provider" "$config/models.yaml" "$approved" >"$stage/job.yaml"
    workers+=("$(yq -er '.worker' "$scenario")$worker_suffix")
    yq -o=json -I=0 '.automations[0]' "$stage/job.yaml" >>"$stage/jobs.jsonl"
done
jq -se 'if length != (map(.name) | unique | length) then error("Scenario names must be unique")
    else {backend:"herdr", automations:.} end' "$stage/jobs.jsonl" >"$stage/jobs.json"
jq -r '.automations[].name' "$stage/jobs.json" >"$stage/managed-jobs"

if [[ -s $stage/managed-jobs ]]; then
    if ! python3 - "$machine" "${workers[@]}" <<'PYTHON'
import json
import subprocess
import sys
import threading

with subprocess.Popen(["isx", "mcp", "--caller-instance", sys.argv[1]], stdin=subprocess.PIPE,
                      stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True) as client:
    timeout = threading.Timer(12, client.kill)
    timeout.start()

    def request(method, params, request_id=None):
        message = {"jsonrpc": "2.0", "method": method, "params": params}
        if request_id is not None:
            message["id"] = request_id
        client.stdin.write(json.dumps(message) + "\n")
        client.stdin.flush()
        if request_id is None:
            return None
        for line in client.stdout:
            response = json.loads(line)
            if response.get("id") == request_id:
                return response.get("result", {})
        return {}

    try:
        server = request("initialize", {
            "protocolVersion": "2025-03-26", "capabilities": {},
            "clientInfo": {"name": "keycloak-herdr-setup", "version": "1"},
        }, 1)
        if not server:
            sys.exit(1)
        request("notifications/initialized", {})
        result = request("tools/call", {"name": "list_templates", "arguments": {}}, 2)
        if result.get("isError"):
            sys.exit(1)
        available = result.get("structuredContent")
        if not available and result.get("content"):
            available = json.loads(result["content"][0]["text"])
        ready = {
            template["template"]
            for template in (available or {}).get("templates", [])
            if template.get("built")
            and not template.get("stale")
            and {"pi", "pi-private"}.issubset(template.get("tools", []))
            and any(a.get("agent") == "pi" for a in template.get("delegate_agents", []))
        }
        sys.exit(0 if set(sys.argv[2:]).issubset(ready) else 1)
    except (BrokenPipeError, ValueError, KeyError):
        sys.exit(1)
    finally:
        client.stdin.close()
        if client.poll() is None:
            client.terminate()
        timeout.cancel()
PYTHON
    then
        fail 'The coordinator cannot delegate to every configured private Pi worker. Build the workers and approve them in ISX MCP.'
    fi

    catalog=$(isx exec "$machine" -- pi --list-models) || fail 'Cannot list the coordinator Pi models.'
    while IFS=$'\t' read -r model thinking; do
        awk -v provider="${model%%/*}" -v model="${model#*/}" -v thinking="$thinking" '
            $1 == provider && $2 == model && (thinking == "off" || $5 == "yes") { available = 1 }
            END { exit !available }
        ' <<< "$catalog" || fail "Coordinator Pi does not advertise $model with $thinking thinking."
    done < <(jq -r '.automations[].agent_args | [.[1], .[3]] | @tsv' "$stage/jobs.json")
elif [[ ! -f $expected ]]; then
    fail 'No scenario YAML files configured.'
fi
history_dir="$state/automations"
mkdir -p "$job_dir" "$history_dir" "$app" "$bin"
cat > "$stage/coordinator-herdr" <<RUNNER
#!/usr/bin/env bash
unset HERDR_SESSION HERDR_SOCKET_PATH
exec herdr --machine "$machine" "\$@"
RUNNER
cat > "$stage/keycloak-herdr-automations" <<'RUNNER'
#!/usr/bin/env bash
set -euo pipefail
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
export HERDR_PLUGIN_CONFIG_DIR="$HOME/.config/keycloak-ai-environment/herdr/automations"
export HERDR_PLUGIN_STATE_DIR="$HOME/.local/state/keycloak-ai-environment/herdr/automations"
export HERDR_BIN_PATH="$HOME/.local/share/keycloak-ai-environment/herdr/coordinator-herdr"
if [[ ! -x $HERDR_BIN_PATH ]]; then
    echo 'The remote coordinator launcher is missing.' >&2
    exit 1
fi
exec herdr-automations "$@"
RUNNER
owned="$job_dir/managed-jobs"
# The add-on can modify pause and schedule settings after setup.
if [[ -e $expected ]]; then
    old_machine=$(cat "$job_dir/machine" 2>/dev/null || true)
    [[ $old_machine == "$machine" ]] ||
        fail 'A different coordinator already owns this automation configuration.'
    if [[ -f $owned ]]; then
        cp "$owned" "$stage/previous-jobs"
    else
        printf '%s\n' keycloak-private-triage >"$stage/previous-jobs"
    fi
    cp "$expected" "$stage/automations.yaml"
    while IFS= read -r job; do
        if ! grep -Fxq "$job" "$stage/managed-jobs"; then
            job="$job" yq -i '(.automations[] | select(.name == strenv(job))).disabled = true' "$stage/automations.yaml"
        fi
    done <"$stage/previous-jobs"
    while IFS= read -r job; do
        existing=$(job="$job" yq -r '[.automations[] | select(.name == strenv(job))] | length' "$expected")
        [[ $existing -le 1 ]] || fail "Duplicate Herdr job $job."
        if [[ $existing == 1 ]]; then
            grep -Fxq "$job" "$stage/previous-jobs" || fail "An unmanaged Herdr job already uses $job."
            old_workspace=$(job="$job" yq -r '.automations[] | select(.name == strenv(job)) | .workspace_id' "$expected")
            [[ $old_workspace == "$workspace" ]] || fail "Herdr job $job belongs to a different workspace."
            job="$job" rendered="$stage/jobs.json" yq -i '
                (load(strenv(rendered)).automations[] | select(.name == strenv(job))) as $fresh |
                (.automations[] | select(.name == strenv(job))) |=
                    (del(.model) | .agent = $fresh.agent | .agent_args = $fresh.agent_args | .prompt = $fresh.prompt)
            ' "$stage/automations.yaml"
        else
            job="$job" rendered="$stage/jobs.json" yq -i '
                .automations += [load(strenv(rendered)).automations[] | select(.name == strenv(job))]
            ' "$stage/automations.yaml"
        fi
    done <"$stage/managed-jobs"
    # Keep ownership of retired entries so restoring their YAML can reactivate them.
    sort -u "$stage/previous-jobs" "$stage/managed-jobs" >"$stage/owned-jobs"
else
    yq -P -p=json -o=yaml "$stage/jobs.json" >"$stage/automations.yaml"
    cp "$stage/managed-jobs" "$stage/owned-jobs"
    printf '%s\n' "$machine" >"$stage/machine"
fi
for entry in coordinator-herdr keycloak-herdr-automations; do
    if [[ $entry == coordinator-herdr ]]; then target="$app/$entry"; else target="$bin/$entry"; fi
    if [[ -L $target ]] || { [[ -e $target ]] && ! cmp -s "$stage/$entry" "$target"; }; then
        fail "Existing file at $target."
    fi
done
install -m 0755 "$stage/coordinator-herdr" "$app/coordinator-herdr"
install -m 0755 "$stage/keycloak-herdr-automations" "$bin/keycloak-herdr-automations"
if [[ -e $stage/machine ]]; then
    install -m 0600 "$stage/machine" "$job_dir/machine"
fi
if ! cmp -s "$stage/automations.yaml" "$expected"; then
    install -m 0600 "$stage/automations.yaml" "$expected"
fi
if ! cmp -s "$stage/owned-jobs" "$owned"; then
    install -m 0600 "$stage/owned-jobs" "$owned"
fi
"$bin/keycloak-herdr-automations" list --json >/dev/null
if [[ $(uname -s) == Linux ]]; then
    units="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
    unit="$units/keycloak-ai-triage.service"
    mkdir -p "$units"
    cat >"$stage/triage.service" <<'UNIT'
[Unit]
Description=Keycloak private triage scheduler

[Service]
ExecStart=%h/.local/bin/keycloak-herdr-automations daemon
Restart=on-failure

[Install]
WantedBy=default.target
UNIT
    if [[ -L $unit ]] || { [[ -e $unit ]] && ! cmp -s "$unit" "$stage/triage.service"; }; then
        fail "Existing service definition at $unit."
    fi
    install -m 0644 "$stage/triage.service" "$unit"
    systemctl --user daemon-reload
    systemctl --user enable --now keycloak-ai-triage.service
else
    echo 'To run the scheduler in this login session, start keycloak-herdr-automations daemon.'
fi
if grep -Fxq keycloak-private-triage "$stage/managed-jobs"; then
    echo 'Run private triage with keycloak-herdr-automations run keycloak-private-triage.'
fi
