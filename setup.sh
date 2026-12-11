#!/usr/bin/env bash
# Run as the developer who uses Orca Desktop.
set -euo pipefail
fail() { printf 'setup: %s\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }
usage() { printf '%s\n' 'Usage: ./setup.sh [--check]' 'Run on your laptop. --check validates the release files offline.'; }

repo=$(cd "$(dirname "$0")" && pwd -P)
export PATH="$HOME/.local/bin:$PATH"
case "${1:-}" in
    -h|--help) usage; exit ;;
    ''|--check) [[ $# -le 1 ]] || { usage >&2; exit 2; } ;;
    *) usage >&2; exit 2 ;;
esac
base=tpl-keycloak-base
worker=tpl-keycloak-opencode
coordinator=tpl-keycloak-orca
assets=(scripts/install-host-tools.sh scripts/bundle-assets.tsv scripts/keycloak-private-triage.sh
        scripts/setup-orca.sh prompts/coordinator.txt "templates/$base.yaml" "templates/$worker.yaml"
        "examples/orca/$coordinator.yaml" examples/orca/orca.yaml)
for asset in "${assets[@]}"; do [[ -s $repo/$asset ]] || fail "Missing installer file: $asset"; done
if [[ ${1:-} == --check ]]; then
    for asset in "${assets[@]}"; do
        if [[ $asset == *.sh ]]; then bash -n "$repo/$asset"; fi
    done
    printf '%s\n' 'Installer files and shell syntax checked.'
    exit
fi
[[ $EUID != 0 ]] || fail 'Run setup as the developer, without sudo.'
for tool in curl git; do have "$tool" || fail "Install $tool and rerun setup."; done
case "$(uname -s)/$(uname -m)" in
    Linux/x86_64) platform=linux-x64 ;;
    Linux/aarch64) platform=linux-arm64 ;;
    Darwin/arm64) platform=macos-arm64
        [[ $(sw_vers -productVersion | cut -d. -f1) -ge 15 ]] || fail 'Apple Silicon requires macOS 15+.' ;;
    *) fail 'Supported hosts are Linux x86_64/aarch64 and Apple Silicon macOS 15+.' ;;
esac
app_dir="$HOME/.local/share/keycloak-ai-environment"
state_dir="$HOME/.local/state/keycloak-ai-environment"
isx_config="$HOME/.config/incus-spawn"
mkdir -p "$app_dir" "$state_dir/templates"
stage=$(mktemp -d "${TMPDIR:-/tmp}/keycloak-setup.XXXXXXXX")
mounted=false
cleanup() {
    if $mounted; then hdiutil detach "$stage/volume" >/dev/null || return 1; fi
    find "$stage" -depth -delete
}
trap cleanup EXIT
source "$repo/scripts/install-host-tools.sh"
same_file() { [[ -f $1 && -f $2 && $(digest "$1") == "$(digest "$2")" ]]; }
install_host_tools

if [[ ! -e $isx_config/.init-complete ]]; then
    printf '%s\n' 'Follow isx initialization. On Linux, Incus setup can prompt for sudo.'
    isx init
fi
if [[ $platform != macos-arm64 ]] && ! id -Gn | tr ' ' '\n' | grep -Fxq incus-admin \
        && id -Gn "$(id -un)" | tr ' ' '\n' | grep -Fxq incus-admin; then
    sg incus-admin -c "$(printf '%q' "$repo/setup.sh")"
    exit
fi

# A changed helper must invalidate the worker image. Include its digest in the resource source path.
helper_hash=$(digest "$repo/scripts/keycloak-private-triage.sh")
helper_dir="$app_dir/workers/$helper_hash"
mkdir -p "$helper_dir"
helper="$helper_dir/keycloak-private-triage.sh"
if [[ ! -e $helper ]]; then install -m 755 "$repo/scripts/keycloak-private-triage.sh" "$helper"; fi
same_file "$repo/scripts/keycloak-private-triage.sh" "$helper" || fail "Unexpected contents at $helper."
sed "s/@HELPER_SHA256@/$helper_hash/" "$repo/templates/$worker.yaml" > "$stage/$worker.yaml"

names=("$base" "$worker" "$coordinator")
sources=("$repo/templates/$base.yaml" "$stage/$worker.yaml" "$repo/examples/orca/$coordinator.yaml")
changed=()
for i in "${!names[@]}"; do
    name=${names[i]}
    desired=${sources[i]}
    target="$isx_config/images/$name.yaml"
    previous="$state_dir/templates/$name.yaml"
    changed[i]=false
    if [[ ! -e $target ]]; then
        isx templates new "$name" --from "$desired"
        changed[i]=true
    elif ! same_file "$desired" "$target"; then
        same_file "$previous" "$target" || fail "$target has local changes. Review it before rerunning setup."
        isx templates new "$name" --from "$desired" --replace
        changed[i]=true
    fi
    cp "$desired" "$previous"
done

isx templates list --format=json > "$stage/inventory"
pending=()
rebuild=false
for i in "${!names[@]}"; do
    name=${names[i]}
    ready=$(jq -er --arg name "$name" '
        map(select(.name == $name)) | if length != 1 then error("missing template: " + $name)
        elif (.[0] | .built and (.version_outdated or .definition_changed or .parent_rebuilt | not))
        then "ready" else "build" end' "$stage/inventory")
    if ${changed[i]} || [[ $ready == build ]]; then rebuild=true; fi
    if $rebuild; then pending+=("$name"); fi
done
if ((${#pending[@]})); then
    printf '%s\n' 'Configure the OpenAI account and a GitHub account with read access to keycloak/keycloak-private when prompted.'
    isx build "${pending[@]}"
fi

# Keep the server input open until its asynchronous list_templates reply arrives.
# Named pipe + Bash process substitution also works with macOS Bash 3.2.
mkfifo "$stage/mcp-reply"
worker_approved() (
    [[ -f $isx_config/mcp.yaml ]] || return 1
    exec 3> >(isx mcp > "$stage/mcp-reply")
    exec 4< "$stage/mcp-reply"
    printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"keycloak-ai-environment","version":"0.1.0"}}}' >&3
    local response
    IFS= read -r -t 60 response <&4 && jq -e '.id == 1 and .result.serverInfo.name == "isx"' <<< "$response" >/dev/null || return 1
    printf '%s\n' '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
        '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"list_templates","arguments":{}}}' >&3
    IFS= read -r -t 60 response <&4 && jq -e --arg worker "$worker" \
        '.id == 2 and any(.result.structuredContent.templates[]?; .template == $worker and .built)' <<< "$response" >/dev/null
)
if ! worker_approved; then
    printf 'In isx MCP setup, approve %s. The coordinator can delegate only to this template.\n' "$worker"
    isx mcp setup
    worker_approved || fail "Approve $worker with isx mcp setup, then rerun the installer."
fi

project="$app_dir/keycloak"
if [[ ! -e $project && ! -L $project ]]; then
    git clone --filter=blob:none https://github.com/keycloak/keycloak.git "$project"
fi
[[ -d $project/.git && $(git -C "$project" rev-parse --show-toplevel) == "$(cd "$project" && pwd -P)" ]] &&
    [[ $(git -C "$project" config --get remote.origin.url) == https://github.com/keycloak/keycloak.git ]] \
    || fail "Expected a main Keycloak checkout at $project. Review that path and rerun setup."
if [[ ! -e $project/orca.yaml && ! -L $project/orca.yaml ]]; then
    cp "$repo/examples/orca/orca.yaml" "$project/orca.yaml"
elif ! same_file "$repo/examples/orca/orca.yaml" "$project/orca.yaml"; then
    fail "$project/orca.yaml has local changes. Merge the supplied recipe before creating the workspace."
fi
printf '%s\n' \
    'Allow drivers.orca.destroy in ~/.config/incus-spawn/config.yaml for the recipe to manage its own instances.' \
    "In Orca, enable Settings → Experimental → Cloud VM and add $project." \
    'Create a worktree with Run on → Keycloak in isx, then register the smoke test with:' \
    "  \"$repo/scripts/setup-orca.sh\" <coordinator-environment> <workspace-selector>"
