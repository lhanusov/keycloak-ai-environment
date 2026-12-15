#!/usr/bin/env bash
set -euo pipefail
fail() { printf 'triage setup: %s\n' "$*" >&2; exit 1; }
[[ $# == 2 ]] || fail 'Give the running coordinator machine and an existing Herdr workspace ID.'
machine=$1 workspace=$2
[[ $machine =~ ^[A-Za-z0-9_-]+$ && $workspace =~ ^[A-Za-z0-9._:-]+$ ]] ||
    fail 'Invalid machine or workspace ID.'
repo=$(cd "$(dirname "$0")/.." && pwd -P)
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
isx list --format=json | jq -e --arg machine "$machine" '
    any(.[]; .name == $machine and .parent == "tpl-coordinator" and
        .status == "running" and .mcp_client == true)' >/dev/null ||
    fail 'Select a running, MCP-enabled tpl-coordinator instance.'
herdr --machine "$machine" workspace list | jq -e --arg workspace "$workspace" '
    .result.workspaces // .workspaces // [] | any(.[]; .workspace_id == $workspace)' >/dev/null ||
    fail 'Workspace does not exist on that Herdr machine.'
isx exec "$machine" -- /usr/local/bin/opencode --version |
    grep -Eq '^opencode v2\.' || fail 'Coordinator needs OpenCode 2.'

umask 077
stage=$(mktemp -d "${TMPDIR:-/tmp}/keycloak-triage.XXXXXXXX")
trap 'find "$stage" -depth -delete' EXIT
provider=$(yq -er '.provider' "$settings")
worker_suffix=$(yq -r '.keycloak_suffix // ""' "$settings")
if ! python3 - "tpl-worker-keycloak-private$worker_suffix" <<'PYTHON'
import json
import subprocess
import sys
import threading

with subprocess.Popen(["isx", "mcp"], stdin=subprocess.PIPE,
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
        available = result.get("structuredContent")
        if not available and result.get("content") and not result.get("isError"):
            available = json.loads(result["content"][0]["text"])
        ready = any(
            template.get("template") == sys.argv[1]
            and template.get("built")
            and not template.get("stale")
            and "opencode2" in template.get("tools", [])
            and any(a.get("agent") == "opencode" for a in template.get("delegate_agents", []))
            for template in (available or {}).get("templates", [])
        )
        sys.exit(0 if ready else 1)
    except (BrokenPipeError, ValueError, KeyError):
        sys.exit(1)
    finally:
        client.stdin.close()
        if client.poll() is None:
            client.terminate()
        timeout.cancel()
PYTHON
then
    fail 'ISX MCP does not advertise a ready OpenCode 2 private worker. Approve the worker and use an ISX build with OpenCode 2 delegation support.'
fi
job_dir="$config/automations"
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
expected="$job_dir/automations.yaml"
KEYCLOAK_WORKER_SUFFIX="$worker_suffix" bash "$repo/scripts/render-herdr-automation.sh" "$config/scenarios/keycloak-private-triage.yaml" \
    "$workspace" /home/agentuser/sandbox "$provider" "$config/models.yaml" >"$stage/rendered.yaml"
# The add-on can modify pause and schedule settings after setup.
if [[ -e $expected ]]; then
    job=$(yq -er '.automations[0].name' "$stage/rendered.yaml")
    old_machine=$(cat "$job_dir/machine" 2>/dev/null || true)
    old_workspace=$(job="$job" yq -r '.automations[] | select(.name == strenv(job)) | .workspace_id' "$expected")
    [[ $old_machine == "$machine" && $old_workspace == "$workspace" ]] ||
        fail 'A different coordinator already owns this automation configuration.'
    job="$job" rendered="$stage/rendered.yaml" yq '
        load(strenv(rendered)).automations[0] as $fresh |
        (.automations[] | select(.name == strenv(job))) |=
            (.model = $fresh.model | .prompt = $fresh.prompt)
    ' "$expected" >"$stage/automations.yaml"
else
    mv "$stage/rendered.yaml" "$stage/automations.yaml"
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
echo 'Private triage is available through keycloak-herdr-automations run keycloak-private-triage.'
