#!/usr/bin/env bash
set -euo pipefail
fail() { printf 'setup: %s\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }
repo=$(cd "$(dirname "$0")" && pwd -P)
app_dir="$HOME/.local/share/keycloak-ai-environment"
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH:$app_dir"
if [[ -x $app_dir/yq ]]; then export PATH="$app_dir:$PATH"; fi
usage='Usage: ./setup.sh [--configure | --check | --herdr-layout]'
if [[ ${1:-} == --triage ]]; then
    fail 'Private triage requires upstream support for remote scheduling and enforceable private-provider restrictions.'
fi
[[ $# -le 1 ]] || fail "$usage"
case "${1:-}" in
    -h|--help) echo "$usage"; exit ;;
    --check) exec bash "$repo/scripts/check-herdr-templates.sh" ;;
    ''|--configure|--herdr-layout) ;;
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
if [[ ${1:-} == --herdr-layout ]]; then
    install_automation_plugin
    bash "$repo/herdr/install.sh"
    exit
fi
isx tools show pi >/dev/null || fail 'Install an ISX release with built-in Pi support.'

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
workers_dir="$config_dir/workers"
models_file="$config_dir/models.yaml"
mkdir -p "$workers_dir" "$isx_config/tools" "$isx_config/images"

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
choice=openai public= keycloak_suffix= native_suffix=
if [[ -e $settings ]]; then
    choice=$(yq -er '.provider' "$settings")
    public=$(yq -r '.github // ""' "$settings")
    keycloak_suffix=$(yq -r '.keycloak_suffix // ""' "$settings")
    native_suffix=$(yq -r '.native_suffix // ""' "$settings")
fi
if [[ ! -e $settings || ${1:-} == --configure ]]; then
    configure=true
    case "$choice" in
        openai|anthropic|both) ;;
        vertex) choice=anthropic ;;
        openai+vertex) choice=both ;;
        *) choice=openai ;;
    esac
    read -r -p "Pi providers (openai, anthropic, both) [$choice] " answer ||
        fail 'A Pi provider selection is required.'
    choice=${answer:-$choice}
else
    echo 'Using saved settings. Rerun with --configure to change providers or GitHub accounts.'
fi
selected=$(selected_providers "$choice") || exit 1
list_accounts() {
    isx account list --format=json | jq -c '[.[] | select(.problem == null) | {namespace,account,default,description}]'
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
for provider in $(jq -r '.[]' <<< "$selected"); do
    namespace=$provider
    case "$provider" in
        # isx routes Anthropic requests through Vertex when the Claude account uses Vertex AI.
        anthropic) namespace=claude ;;
    esac
    if ! has_account "$namespace" && $configure; then
        isx account add "$namespace"
        available=$(list_accounts)
    fi
    has_account "$namespace" || fail "Configure a usable default $namespace account with isx account add $namespace."
    if [[ $provider == openai ]] && jq -e 'any(.[]; .namespace == "openai" and .default and
        ((.description // "") | test("ChatGPT"; "i")))' <<< "$available" >/dev/null; then
        fail 'Native Pi needs an OpenAI API key. Select an API-key account as the ISX default.'
    fi
done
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
else
    [[ -n $public && $public != inherit ]] && has_account github "$public" ||
        fail 'Select a usable public-only GitHub account with --configure.'
fi

# Retire managed jobs from earlier installer versions without touching user jobs.
legacy_jobs="$config_dir/automations/automations.yaml"
[[ ! -L $legacy_jobs ]] || fail 'Expected a regular legacy automation configuration.'
if [[ -f $legacy_jobs ]]; then
    managed_jobs="$config_dir/automations/managed-jobs"
    if [[ -f $managed_jobs ]]; then
        names=$(jq -Rsc 'split("\n") | map(select(length > 0))' "$managed_jobs")
    else
        names='["keycloak-private-triage"]'
    fi
    jobs="$names" yq '
        (.automations[] | select(.name as $name | env(jobs) | any_c(. == $name)).disabled) = true
    ' "$legacy_jobs" >"$stage/paused-jobs.yaml"
    if ! cmp -s "$legacy_jobs" "$stage/paused-jobs.yaml"; then
        cp "$stage/paused-jobs.yaml" "$legacy_jobs"
        echo 'Paused jobs managed by the previous installer.'
    fi
fi

install_default "$repo/config/models.yaml" "$models_file"
for file in "$repo"/templates/workers/*.yaml; do
    install_default "$file" "$workers_dir/${file##*/}"
done
mkdir "$stage/templates"
render_herdr_templates "$repo" "$stage/templates" "$public" "$workers_dir"
configure_pi_templates "$stage/templates" "$models_file" "$selected"
custom_tools=(pi-environment bob-environment keycloak-node24 pnpm sandbox-idea)
templates=(tpl-pi-minimal tpl-pi-dev tpl-pi-keycloak tpl-pi-keycloak-private tpl-bob-minimal tpl-bob-dev tpl-bob-keycloak tpl-bob-keycloak-private)
for file in "$stage/templates"/tpl-worker-*.yaml; do
    [[ -e $file ]] || continue
    name=${file##*/}
    templates+=("${name%.yaml}")
done
templates+=(tpl-pi-coordinator tpl-bob-coordinator)

# Keep existing private profiles attached to the toolchain that enforces their policy.
[[ -z $native_suffix || $native_suffix == -native ]] || fail 'Invalid saved native template suffix.'
[[ -z $keycloak_suffix || $keycloak_suffix == -herdr ]] || fail 'Invalid saved Keycloak template suffix.'
legacy_minimal="$state_dir/templates/tpl-pi-minimal.yaml"
if [[ -z $native_suffix && -f $legacy_minimal ]] &&
        yq -e '.tools | any_c(. == "pi-routing")' "$legacy_minimal" >/dev/null &&
        { compgen -G "$state_dir/templates/tpl-keycloak-private*.yaml" >/dev/null ||
          compgen -G "$isx_config/images/tpl-keycloak-private*.yaml" >/dev/null; }; then
    native_suffix=-native
    echo 'Using -native names to preserve the earlier private template chain.'
fi
if [[ -n $native_suffix ]]; then
    for i in "${!templates[@]}"; do
        name=${templates[$i]}
        yq -i '
            .name += "-native" |
            with(select(.parent != "tpl-minimal"); .parent += "-native") |
            with(select(has("coordinator")); .coordinator.control-over[] += "-native")
        ' "$stage/templates/$name.yaml"
        mv "$stage/templates/$name.yaml" "$stage/templates/$name-native.yaml"
        templates[$i]=$name-native
    done
else
    # Give the Keycloak branch distinct names when a laptop owns the original names.
    if [[ -z $keycloak_suffix ]]; then
        for name in "${templates[@]}"; do
            case "$name" in tpl-*keycloak*|tpl-worker-*) ;; *) continue ;; esac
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
                tpl-*keycloak*|tpl-worker-*)
                    yq -i '
                        .name += "-herdr" |
                        with(select(.parent == "tpl-pi-keycloak" or .parent == "tpl-pi-keycloak-private" or .parent == "tpl-bob-keycloak" or .parent == "tpl-bob-keycloak-private" or .parent == "tpl-keycloak" or .parent == "tpl-keycloak-private"); .parent += "-herdr")
                    ' "$stage/templates/$name.yaml"
                    mv "$stage/templates/$name.yaml" "$stage/templates/$name-herdr.yaml"
                    templates[$i]=$name-herdr
                    ;;
            esac
        done
        for coord in "$stage/templates"/tpl*coordinator*.yaml; do
            [[ -e $coord ]] || continue
            yq -i '.coordinator.control-over[] += "-herdr"' "$coord"
        done
    fi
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
    cp "$repo/config/$name.yaml" "$stage/$name.yaml"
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

if [[ -f $settings ]]; then cp "$settings" "$stage/settings.yaml"
else printf '{}\n' >"$stage/settings.yaml"; fi
choice="$choice" public="$public" keycloak_suffix="$keycloak_suffix" native_suffix="$native_suffix" yq -i '
    .engine = "pi-native" | .provider = strenv(choice) | .github = strenv(public) |
    .keycloak_suffix = strenv(keycloak_suffix) | .native_suffix = strenv(native_suffix)
' "$stage/settings.yaml"
cp "$stage/settings.yaml" "$settings"
install_automation_plugin
echo "Start Pi with isx branch personal --from tpl-pi-minimal$native_suffix."
echo 'This setup provisions public sandboxes. Private templates and triage require upstream provider enforcement.'
