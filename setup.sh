#!/usr/bin/env bash
set -euo pipefail
fail() { printf 'setup: %s\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }
repo=$(cd "$(dirname "$0")" && pwd -P)
app_dir="$HOME/.local/share/keycloak-ai-environment"
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH:$app_dir"
if [[ -x $app_dir/yq ]]; then export PATH="$app_dir:$PATH"; fi
usage='Usage: ./setup.sh [--configure | --check | --triage MACHINE WORKSPACE_ID]'
if [[ ${1:-} == --triage ]]; then
    shift
    exec bash "$repo/scripts/setup-herdr-triage.sh" "$@"
fi
[[ $# -le 1 ]] || fail "$usage"
case "${1:-}" in
    -h|--help) echo "$usage"; exit ;;
    --check) exec bash "$repo/scripts/check-herdr-templates.sh" ;;
    ''|--configure) ;;
    *) fail "$usage" ;;
esac
source "$repo/scripts/render-herdr-templates.sh"
stage=$(mktemp -d "${TMPDIR:-/tmp}/keycloak-setup.XXXXXXXX")
trap 'find "$stage" -depth -delete' EXIT

[[ $EUID != 0 ]] || fail 'Run setup as the developer, without sudo.'
for tool in curl git; do have "$tool" || fail "Install $tool and rerun setup."; done
case "$(uname -s)/$(uname -m)" in
    Linux/x86_64) platform=linux-x64 ;;
    Linux/aarch64) platform=linux-arm64 ;;
    Darwin/arm64) platform=macos-arm64
        [[ $(sw_vers -productVersion | cut -d. -f1) -ge 15 ]] || fail 'Apple Silicon requires macOS 15+.' ;;
    *) fail 'Supported hosts are Linux x86_64/aarch64 and Apple Silicon macOS 15+.' ;;
esac

state_dir="$HOME/.local/state/keycloak-ai-environment/herdr"
umask 077
isx_config="$HOME/.config/incus-spawn"
mkdir -p "$app_dir" "$state_dir/templates"
source "$repo/scripts/install-host-tools.sh"
install_host_tools

if [[ ! -e $isx_config/.init-complete ]]; then
    echo 'Initialize ISX with a public-only GitHub account.'
    isx init
fi
if [[ $platform != macos-arm64 ]] && ! id -Gn | tr ' ' '\n' | grep -Fxq incus-admin \
        && id -Gn "$(id -un)" | tr ' ' '\n' | grep -Fxq incus-admin; then
    sg incus-admin -c "$(printf '%q ' "$repo/setup.sh" "$@")"
    exit
fi

config_dir="$HOME/.config/keycloak-ai-environment/herdr"
settings="$config_dir/settings.yaml"
scenarios_dir="$config_dir/scenarios"
workers_dir="$config_dir/workers"
models_file="$config_dir/models.yaml"
mkdir -p "$scenarios_dir" "$workers_dir" "$isx_config/tools" "$isx_config/images"

# Refresh installer defaults only while the local copy is unchanged.
install_default() {
    local source=$1 destination=$2 saved=${3:-"$state_dir/defaults/${1##*/}"}
    mkdir -p "$state_dir/defaults"
    if [[ ! -e $destination ]] || cmp -s "$saved" "$destination"; then
        cp "$source" "$destination"
        cp "$source" "$saved"
    elif ! cmp -s "$source" "$destination"; then
        echo "Keeping local changes in $destination."
    fi
}

configure=false
choice=openai public= private= gateway= managed_gateway=false
saved_choice= saved_private= keycloak_suffix=
if [[ -e $settings ]]; then
    choice=$(yq -er '.provider' "$settings")
    managed_gateway=$(yq -r '.managed_gateway // false' "$settings")
    gateway=$(yq -r '.gateway // ""' "$settings")
    public=$(yq -r '.github // ""' "$settings")
    private=$(yq -r '.private_github // ""' "$settings")
    keycloak_suffix=$(yq -r '.keycloak_suffix // ""' "$settings")
    saved_choice=$choice
    saved_private=$private
fi
if [[ ! -e $settings || ${1:-} == --configure ]]; then
    configure=true
    read -r -p "OpenCode (openai, anthropic, both, ibm-bob, all) [$choice] " answer
    choice=${answer:-$choice}
else
    echo 'Using saved settings. Rerun with --configure to change providers or GitHub accounts.'
fi
case "$choice" in
    openai|anthropic|both|ibm-bob|all) ;;
    *) fail 'Select openai, anthropic, both, ibm-bob or all.' ;;
esac
if [[ $choice != ibm-bob ]]; then
    if $configure; then
        if [[ -z $gateway && $platform != macos-arm64 ]]; then
            gateway=https://keycloak-bifrost.isx.internal/v1
            managed_gateway=true
        fi
        read -r -p "Inference-only Bifrost URL ${gateway:+[$gateway]}: " answer
        if [[ -n $answer && $answer != "$gateway" ]]; then
            managed_gateway=false
            gateway=$answer
        fi
    fi
    [[ $gateway =~ ^https://[a-z0-9][a-z0-9.-]*\.internal/v1$ ]] ||
        fail 'Use an inference-only ISX host route at https://NAME.internal/v1.'
else
    gateway=
    managed_gateway=false
fi
list_accounts() {
    isx account list --format=json | jq -c '[.[] | select(.problem == null) | {namespace,account,default}]'
}
has_account() {
    jq -e --arg ns "$1" --arg name "${2:-}" '
        any(.[]; .namespace == $ns and (if $name == "" then .default else .account == $name end))' \
        <<< "$available" >/dev/null
}
github_names() {
    jq -r '.[] | select(.namespace == "github" and .account != "inherit") | .account' <<< "$available"
}
available=$(list_accounts)
if [[ $choice == all || $choice == ibm-bob ]] && ! has_account bob; then
    isx account add bob
    available=$(list_accounts)
    has_account bob || fail 'Configure a usable default IBM Bob account in ISX.'
fi
if $configure; then
    names=$(github_names)
    if [[ -z $names ]]; then
        isx account add github
        available=$(list_accounts)
        names=$(github_names)
        [[ -n $names ]] || fail 'No usable GitHub account. Configure one with isx account add github.'
    fi
    echo 'Choose an ISX account restricted to public repositories. ISX cannot verify its permissions.'
    printf 'Available GitHub accounts in ISX:\n%s\n' "$names"
    suggestion=$public
    if [[ -z $public && $names != *$'\n'* ]]; then suggestion=$names; fi
    while true; do
        read -r -p "Public-only ISX account name${suggestion:+ [Enter for $suggestion]}: " public ||
            fail 'A public-only ISX GitHub account is required.'
        public=${public:-$suggestion}
        if [[ -n $public && $public != inherit ]] && has_account github "$public"; then break; fi
        echo 'Enter an ISX account name from the list above.' >&2
    done
    read -r -p "Separate private ISX account (+ to add, - to clear, Enter to ${private:+keep }${private:-skip}): " answer
    if [[ $answer == + ]]; then
        echo 'In ISX, give the private account a different name from the public account.'
        isx account add github
        available=$(list_accounts)
        github_names
        read -r -p 'Private ISX account name: ' answer
    fi
    case "$answer" in
        -) private= ;;
        '') ;; # Keep the saved choice.
        *) private=$answer ;;
    esac
else
    [[ -n $public && $public != inherit ]] && has_account github "$public" ||
        fail 'Select a usable public-only GitHub account with --configure.'
fi
if [[ -n $private ]]; then
    [[ $private != "$public" && $private != inherit ]] && has_account github "$private" ||
        fail 'Choose a separate private account with --configure.'
fi

install_default "$repo/config/models.yaml" "$models_file"
for file in "$repo"/templates/workers/*.yaml; do
    [[ ${file##*/} != tpl-worker-keycloak-private.yaml || -n $private ]] || continue
    install_default "$file" "$workers_dir/${file##*/}"
done
mkdir "$stage/templates"
render_herdr_templates "$repo" "$stage/templates" "$public" "$private" "$workers_dir"
custom_tools=(opencode2 opencode2-coordinator keycloak-node24 pnpm sandbox-idea)
if [[ $choice != ibm-bob ]]; then
    render_bifrost_tool "$gateway" "$choice" "$models_file" "$stage/opencode2-bifrost.yaml"
    yq -i '.tools += ["opencode2-bifrost"]' "$stage/templates/tpl-opencode2-minimal.yaml"
    custom_tools+=(opencode2-bifrost)
fi
if [[ $choice == ibm-bob || $choice == all ]]; then
    yq -i '.tools += ["opencode2-ibm-bob"]' "$stage/templates/tpl-opencode2-minimal.yaml"
    custom_tools+=(opencode2-ibm-bob)
fi
set_herdr_model "$stage/templates/tpl-opencode2-minimal.yaml" general "$choice" "$models_file" set-if-unset
set_herdr_model "$stage/templates/tpl-opencode2-dev.yaml" development "$choice" "$models_file"
set_herdr_model "$stage/templates/tpl-coordinator.yaml" coordinator "$choice" "$models_file"

templates=(tpl-opencode2-minimal tpl-opencode2-dev tpl-keycloak)
if [[ -n $private ]]; then
    templates+=(tpl-keycloak-private)
    custom_tools+=(keycloak-private-triage)
fi
for file in "$stage/templates"/tpl-worker-*.yaml; do
    [[ -e $file ]] || continue
    name=${file##*/}
    templates+=("${name%.yaml}")
done
templates+=(tpl-coordinator)

# Give the Keycloak branch distinct names when a laptop owns the original names.
[[ -z $keycloak_suffix || $keycloak_suffix == -herdr ]] || fail 'Invalid saved Keycloak template suffix.'
if [[ -z $keycloak_suffix ]]; then
    for name in "${templates[@]}"; do
        case "$name" in tpl-keycloak*|tpl-worker-*) ;; *) continue ;; esac
        target="$isx_config/images/$name.yaml"
        if [[ -L $target ]] || { [[ -e $target ]] &&
                ! cmp -s "$stage/templates/$name.yaml" "$target" &&
                ! cmp -s "$state_dir/templates/$name.yaml" "$target"; }; then
            keycloak_suffix=-herdr
            echo "Keeping $target and using -herdr names for the new Keycloak templates."
            break
        fi
    done
fi
if [[ -n $keycloak_suffix ]]; then
    for i in "${!templates[@]}"; do
        name=${templates[$i]}
        case "$name" in
            tpl-keycloak*|tpl-worker-*)
                yq -i '
                    .name += "-herdr" |
                    with(select(.parent == "tpl-keycloak" or .parent == "tpl-keycloak-private"); .parent += "-herdr")
                ' "$stage/templates/$name.yaml"
                mv "$stage/templates/$name.yaml" "$stage/templates/$name-herdr.yaml"
                templates[$i]=$name-herdr
                ;;
        esac
    done
    yq -i '.coordinator.control-over[] += "-herdr"' "$stage/templates/tpl-coordinator.yaml"
fi

# Inspect every target before changing any tools or templates.
check_owned() {
    local desired=$1 target=$2 snapshot=$3
    if [[ -L $target ]] ||
        { [[ -e $target ]] && ! cmp -s "$desired" "$target" && ! cmp -s "$snapshot" "$target"; }; then
        fail "Existing definition at $target. Setup preserves files it does not own."
    fi
}
for name in "${custom_tools[@]}"; do
    if [[ $name != opencode2-bifrost ]]; then cp "$repo/config/$name.yaml" "$stage/$name.yaml"; fi
    check_owned "$stage/$name.yaml" "$isx_config/tools/$name.yaml" "$state_dir/defaults/$name.yaml"
    isx tools validate "$stage/$name.yaml"
done
for name in "${templates[@]}"; do
    check_owned "$stage/templates/$name.yaml" "$isx_config/images/$name.yaml" "$state_dir/templates/$name.yaml"
done
for name in "${custom_tools[@]}"; do
    target="$isx_config/tools/$name.yaml"
    desired="$stage/$name.yaml"
    if [[ ! -e $target ]]; then
        isx tools new --from "$desired" "$name"
    elif ! cmp -s "$desired" "$target"; then
        isx tools new --replace --from "$desired" "$name"
    fi
    cp "$target" "$state_dir/defaults/$name.yaml"
done

for name in "${templates[@]}"; do
    target="$isx_config/images/$name.yaml"
    desired="$stage/templates/$name.yaml"
    if [[ ! -e $target ]]; then
        isx templates new --from "$desired" "$name"
    elif ! cmp -s "$desired" "$target"; then
        isx templates new --replace --from "$desired" "$name"
    fi
    cp "$target" "$state_dir/templates/$name.yaml"
done

if [[ $managed_gateway == true ]]; then
    [[ $gateway == https://keycloak-bifrost.isx.internal/v1 ]] || fail 'Managed Bifrost requires its reserved ISX route.'
    source "$repo/scripts/setup-bifrost.sh"
    start_managed_bifrost
fi

current_templates() {
    isx templates list --format=json | jq -r '
        .[] | select(.built and .version_outdated == false and
            .definition_changed == false and .parent_rebuilt == false) | .name'
}
current=$(current_templates)
rebuild=()
for name in "${templates[@]}"; do
    parent=$(yq -r '.parent' "$stage/templates/$name.yaml")
    if ! grep -Fxq "$name" <<< "$current" || [[ " ${rebuild[*]-} " == *" $parent "* ]]; then
        rebuild+=("$name")
    fi
done
if [[ ${#rebuild[@]} -gt 0 ]]; then isx build "${rebuild[@]}"; fi
current=$(current_templates)
for name in "${templates[@]}"; do
    grep -Fxq "$name" <<< "$current" || fail "$name is missing or out of date."
done

if [[ -f $config_dir/automations/automations.yaml ]] &&
        [[ $saved_private != "$private" || $saved_choice != "$choice" ]]; then
    scheduler="$HOME/.local/bin/keycloak-herdr-automations"
    [[ -x $scheduler ]] || fail 'Pause the existing private triage job before changing its provider or account.'
    "$scheduler" pause keycloak-private-triage
    echo 'Private triage is paused after the account or provider change.'
fi
jq -n --arg provider "$choice" --arg github "$public" --arg private "$private" --arg gateway "$gateway" \
    --argjson managed_gateway "$managed_gateway" --arg keycloak_suffix "$keycloak_suffix" \
    '{provider:$provider,github:$github,private_github:$private,gateway:$gateway,
      managed_gateway:$managed_gateway,keycloak_suffix:$keycloak_suffix}' |
    yq -p=json -o=yaml > "$stage/settings.yaml"
cp "$stage/settings.yaml" "$settings"
if [[ -n $private ]]; then
    install_default "$repo/scenarios/keycloak-private-triage.yaml" "$scenarios_dir/keycloak-private-triage.yaml"
    if ! have herdr-automations; then install_asset "$platform/herdr-automations" "$HOME/.local/bin/herdr-automations"; fi
fi
echo 'Interactive templates built. Start one with isx branch personal --from tpl-opencode2-minimal.'
if [[ -n $private ]]; then
    echo 'Private triage requires an ISX build with OpenCode 2 delegation support. Stock ISX 0.6.4 lacks this support.'
    echo 'With a compatible build, start the approved coordinator and run setup.sh --triage MACHINE WORKSPACE_ID.'
fi
