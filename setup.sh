#!/usr/bin/env bash
# Run as the developer who uses Orca Desktop.
set -euo pipefail
fail() { printf 'setup: %s\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }
repo=$(cd "$(dirname "$0")" && pwd -P)
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
worker=tpl-keycloak-opencode
coordinator=tpl-keycloak-orca
templates=(tpl-opencode tpl-opencode-orca "$worker" "$coordinator")
stage=$(mktemp -d "${TMPDIR:-/tmp}/keycloak-setup.XXXXXXXX")
mounted=false
cleanup() {
    if $mounted; then hdiutil detach "$stage/volume" >/dev/null || return 1; fi
    find "$stage" -depth -delete
}
trap cleanup EXIT

[[ $# -le 1 ]] || fail 'Usage: ./setup.sh [--check]'
case "${1:-}" in
    -h|--help) echo 'Usage: ./setup.sh [--check]'; exit ;;
    ''|--check) ;;
    *) fail 'Usage: ./setup.sh [--check]' ;;
esac
for name in "${templates[@]}"; do
    [[ -s $repo/templates/$name.yaml ]] || fail "Missing templates/$name.yaml"
done
for file in setup.sh scripts/{install-host-tools.sh,setup-orca.sh,bundle-assets.tsv} orca.yaml prompts/coordinator.txt; do
    [[ -s $repo/$file ]] || fail "Missing $file"
    if [[ $file == *.sh ]]; then bash -n "$repo/$file"; fi
done
if [[ ${1:-} == --check ]]; then
    if have isx; then
        # Make parent definitions visible without touching the user's template registry.
        cd "$stage"
        mkdir -p .incus-spawn/images
        for name in "${templates[@]}"; do
            isx templates validate "$repo/templates/$name.yaml"
            # isx ignores coordinator privileges in project-local templates.
            if [[ $name != "$coordinator" ]]; then cp "$repo/templates/$name.yaml" .incus-spawn/images/; fi
        done
    else
        echo 'Skipping template validation until isx is installed.'
    fi
    echo 'Checked installer files and shell syntax.'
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
source "$repo/scripts/install-host-tools.sh"
install_host_tools

if [[ ! -e $isx_config/.init-complete ]]; then
    echo 'Choose OpenCode in isx init. A public GitHub account is sufficient.'
    isx init
fi
if [[ $platform != macos-arm64 ]] && ! id -Gn | tr ' ' '\n' | grep -Fxq incus-admin \
        && id -Gn "$(id -un)" | tr ' ' '\n' | grep -Fxq incus-admin; then
    sg incus-admin -c "$(printf '%q' "$repo/setup.sh")"
    exit
fi

if [[ -s $state_dir/provider ]]; then
    choice=$(< "$state_dir/provider")
else
    read -r -p 'OpenCode provider (openai, anthropic, both) [openai] ' choice
fi
case "${choice:=openai}" in
    openai) provider=openai; accounts=(openai) ;;
    anthropic) provider=anthropic; accounts=(claude) ;;
    both) provider='openai, providers: anthropic'; accounts=(openai claude) ;;
    *) fail 'Choose openai, anthropic or both.' ;;
esac
configured=$(isx account list --format=json | jq -r '.[].namespace')
for account in "${accounts[@]}" github; do
    if ! grep -Fxq "$account" <<< "$configured"; then
        isx account add "$account"
    fi
done
echo "$choice" > "$state_dir/provider"
sed "s/provider: openai/provider: $provider/" "$repo/templates/tpl-opencode.yaml" > "$stage/tpl-opencode.yaml"

# Replace only our own unmodified definitions.
for name in "${templates[@]}"; do
    target="$isx_config/images/$name.yaml"
    previous="$state_dir/templates/$name.yaml"
    desired="$repo/templates/$name.yaml"
    if [[ $name == tpl-opencode ]]; then desired="$stage/$name.yaml"; fi
    if [[ ! -e $target ]]; then
        isx templates new "$name" --from "$desired"
    elif ! cmp -s "$desired" "$target"; then
        cmp -s "$previous" "$target" || fail "Local changes in $target. Review before retrying."
        isx templates new "$name" --from "$desired" --replace
    fi
    cp "$desired" "$previous"
done
# A current child can hide a changed grandparent. Rebuild only our chain
# from its first stale image, never unrelated templates on this laptop.
isx templates list --format=json > "$stage/templates"
for i in "${!templates[@]}"; do
    if ! jq -e --arg name "${templates[i]}" '
        any(.[]; .name == $name and .built and
            (.version_outdated or .definition_changed or .parent_rebuilt | not))
    ' "$stage/templates" >/dev/null; then
        isx build "${templates[@]:i}"
        break
    fi
done
printf 'Open a plain session with %q branch personal --from tpl-opencode\n' "$(command -v isx)"
# The MCP step lists candidate templates still awaiting approval.
worker_approved() {
    isx init --plan --format=json | jq -e --arg worker "$worker" '
        .[] | select(.step == "mcp") |
        .state == "done" or (.state == "optional" and
            all(.changes[]; split("[^A-Za-z0-9_-]+"; "") | index($worker) == null))
    ' >/dev/null
}
if ! worker_approved; then
    echo "In isx MCP setup, approve $worker for delegation."
    isx mcp setup
    worker_approved || fail "Confirm $worker with isx mcp setup, then rerun setup."
fi

# The recipe needs permission to retire its own instances. Never rewrite an
# existing drivers section or print the account settings in this file.
config="$isx_config/config.yaml"
permission='drivers: {orca: {destroy: true}}'
if [[ ! -e $config ]] || ! grep -q '^drivers:' "$config"; then
    read -r -p 'Allow Orca to destroy its own ISX workspaces when removed? [y/N] ' answer
    [[ $answer == y || $answer == Y ]] || fail "Configure $permission in $config and rerun setup."
    { if [[ -e $config ]]; then cat "$config" || exit 1; fi; printf '\n%s\n' "$permission"; } |
        isx validate --kind=config - --format=json >/dev/null ||
        fail "Merge $permission into $config and rerun setup."
    (umask 077; printf '\n%s\n' "$permission" >> "$config")
elif ! grep -Fxq "$permission" "$config"; then
    echo "Keep your drivers settings. Verify drivers.orca.destroy is true in $config."
fi

project="$app_dir/keycloak"
if [[ ! -e $project && ! -L $project ]]; then
    git clone --filter=blob:none https://github.com/keycloak/keycloak.git "$project"
fi
[[ -d $project/.git && $(git -C "$project" rev-parse --show-toplevel) == "$(cd "$project" && pwd -P)" ]] &&
    [[ $(git -C "$project" config --get remote.origin.url) == https://github.com/keycloak/keycloak.git ]] \
    || fail "Expected a main Keycloak checkout at $project."
if [[ ! -e $project/orca.yaml && ! -L $project/orca.yaml ]] ||
        cmp -s "$state_dir/orca.yaml" "$project/orca.yaml"; then
    cp "$repo/orca.yaml" "$project/orca.yaml"
    cp "$repo/orca.yaml" "$state_dir/orca.yaml"
elif ! cmp -s "$repo/orca.yaml" "$project/orca.yaml"; then
    echo "Preserving the existing recipes in $project/orca.yaml."
fi
"$repo/scripts/setup-orca.sh" "$project"
