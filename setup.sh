#!/usr/bin/env bash
# Run as the developer who uses Orca Desktop.
set -euo pipefail
fail() { printf 'setup: %s\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }
repo=$(cd "$(dirname "$0")" && pwd -P)
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
coordinator=tpl-keycloak-orca
source "$repo/scripts/profiles.sh"
stage=$(mktemp -d "${TMPDIR:-/tmp}/keycloak-setup.XXXXXXXX")
mounted=false
cleanup() {
    if $mounted; then hdiutil detach "$stage/volume" >/dev/null || return 1; fi
    find "$stage" -depth -delete
}
trap cleanup EXIT

usage='Usage: ./setup.sh [--configure | --check]'
[[ $# -le 1 ]] || fail "$usage"
case "${1:-}" in
    -h|--help) echo "$usage"; exit ;;
    ''|--configure|--check) ;;
    *) fail "$usage" ;;
esac
for file in "$repo/setup.sh" "$repo"/scripts/*.sh; do bash -n "$file"; done
if [[ ${1:-} == --check ]]; then
    have jq && have yq || fail 'The offline check needs jq and Mike Farah yq v4.'
    choice=all bob=true public=public private=private
    workers_dir="$repo/templates/workers"
    scenarios_dir="$repo/scenarios"
    models_file="$repo/config/models.yaml"
    prepare_profiles
    yq -r '.files[0].content' "$repo/config/keycloak-private-triage.yaml" | bash -n
    if have isx; then
        cd "$stage"
        mkdir -p .incus-spawn/{images,tools}
        for tool in opencode-ibm-bob keycloak-private-triage; do
            isx tools validate "$repo/config/$tool.yaml"
            cp "$repo/config/$tool.yaml" .incus-spawn/tools/
        done
        for name in "${templates[@]}"; do
            isx templates validate "$stage/$name.yaml"
            # Project-local definitions cannot include host sources or coordinator privileges.
            if [[ $name != "$coordinator" ]]; then
                yq 'del(.repos[] | select(has("host-source")))' "$stage/$name.yaml" > ".incus-spawn/images/$name.yaml"
            fi
        done
    else
        echo 'Skipping template validation until isx is installed.'
    fi
    echo 'Checked installer files, templates and scenarios.'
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
    echo 'In isx init choose OpenCode, or Bob Shell for Bob only. Use a public-only GitHub account.'
    isx init
fi
if [[ $platform != macos-arm64 ]] && ! id -Gn | tr ' ' '\n' | grep -Fxq incus-admin \
        && id -Gn "$(id -un)" | tr ' ' '\n' | grep -Fxq incus-admin; then
    sg incus-admin -c "$(printf '%q ' "$repo/setup.sh" "$@")"
    exit
fi

config_dir="$HOME/.config/keycloak-ai-environment"
settings="$config_dir/settings.yaml"
workers_dir="$config_dir/workers"
scenarios_dir="$config_dir/scenarios"
models_file="$config_dir/models.yaml"
mkdir -p "$workers_dir" "$scenarios_dir" "$isx_config/tools"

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
choice=openai public= private=
if [[ -e $settings ]]; then
    choice=$(yq -er '.provider' "$settings")
    public=$(yq -r '.github // ""' "$settings")
    private=$(yq -r '.private_github // ""' "$settings")
fi
if [[ ! -e $settings || ${1:-} == --configure ]]; then
    configure=true
    read -r -p "OpenCode (openai, anthropic, both, ibm-bob, all) [$choice] " answer
    choice=${answer:-$choice}
else
    echo 'Using saved settings. Rerun with --configure to change providers or GitHub accounts.'
fi
bob=false
case "${choice:=openai}" in
    openai) accounts=(openai) ;;
    anthropic) accounts=(claude) ;;
    both) accounts=(openai claude) ;;
    ibm-bob|bob) choice=ibm-bob; accounts=(bob); bob=true ;;
    all) accounts=(openai claude bob); bob=true ;;
    *) fail 'Choose openai, anthropic, both, ibm-bob or all.' ;;
esac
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
for account in "${accounts[@]}"; do
    if ! has_account "$account"; then
        isx account add "$account"
        available=$(list_accounts)
        has_account "$account" || fail "No usable default $account account. Rerun setup after configuring it."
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

install_tool() {
    install_default "$repo/config/$1.yaml" "$isx_config/tools/$1.yaml"
    isx tools validate "$isx_config/tools/$1.yaml"
}
if $bob; then install_tool opencode-ibm-bob; fi
if [[ -n $private ]]; then install_tool keycloak-private-triage; fi
install_default "$repo/config/models.yaml" "$models_file"
for file in "$repo"/templates/workers/*.yaml; do install_default "$file" "$workers_dir/${file##*/}"; done
mkdir -p "$state_dir/defaults/scenarios"
for file in "$repo"/scenarios/*.yaml; do
    # A deleted scenario must stay deleted on the next run.
    snapshot="$state_dir/defaults/scenarios/${file##*/}"
    if [[ -e $scenarios_dir/${file##*/} || ! -e $snapshot ]]; then
        install_default "$file" "$scenarios_dir/${file##*/}" "$snapshot"
    fi
done
install_default "$repo/scripts/idea.sh" "$HOME/.local/bin/keycloak-idea"
prepare_profiles

# ISX lists ChatGPT sign-ins as complete but warns that OpenCode needs an API key.
report=$(isx templates validate "$stage/tpl-opencode.yaml" --format=json) ||
    fail "ISX could not validate the OpenCode template for $choice."
if ! jq -e '.valid and all(.findings[]; .field != "tools" and .field != "accounts")' <<< "$report" >/dev/null; then
    jq -r '.findings[].message' <<< "$report" >&2
    fail "Check the default ISX accounts for $choice and rerun setup."
fi
if $configure; then
    if [[ -e $settings ]]; then
        provider_choice="$choice" public_name="$public" private_name="$private" yq -i \
            '.provider = strenv(provider_choice) | .github = strenv(public_name) | .private_github = strenv(private_name)' "$settings"
    else
        jq -n --arg provider "$choice" --arg github "$public" --arg private "$private" \
            '{provider:$provider, github:$github, private_github:$private}' | yq -p=json -o=yaml > "$settings"
    fi
fi

# Orca links the sandbox to the local project by GitHub identity. Only ISX
# needs the actual checkout. A blank host-source exports no remote or files.
projects=()
prepare_project() {
    local project="$app_dir/$1" origin="https://github.com/$2.git"
    if [[ ! -e $project && ! -L $project ]]; then
        git init -q -b main "$project"
        git -C "$project" -c user.name=Workspace -c user.email=workspace@localhost \
            commit --allow-empty -qm "Initialize blank workspace"
        git -C "$project" config remote.origin.url "$origin"
        git -C "$project" config remote.origin.skipDefaultUpdate true
        git -C "$project" config push.default nothing
    fi
    [[ -d $project/.git && ! -L $project && $(git -C "$project" config --get remote.origin.url) == "$origin" ]] ||
        fail "Expected $origin in $project."
    projects+=("$project")
}
prepare_project workspace lhanusov/keycloak-ai-environment
prepare_project keycloak keycloak/keycloak
if [[ -n $private ]]; then prepare_project keycloak-private keycloak/keycloak-private; fi
[[ $(git -C "$app_dir/workspace" rev-list --count --branches --tags) == 1 &&
    -z $(git -C "$app_dir/workspace" ls-tree HEAD) ]] || fail "Expected an empty seed repository at $app_dir/workspace."

# Replace only our own unmodified definitions.
for name in "${templates[@]}"; do
    target="$isx_config/images/$name.yaml"
    previous="$state_dir/templates/$name.yaml"
    desired="$stage/$name.yaml"
    if [[ ! -e $target ]]; then
        isx templates new "$name" --from "$desired"
    elif ! cmp -s "$desired" "$target"; then
        cmp -s "$previous" "$target" || fail "Local changes in $target. Review before retrying."
        isx templates new "$name" --from "$desired" --replace
    fi
    cp "$desired" "$previous"
done
# Include the descendants of each changed template, leaving unrelated branches alone.
current_templates() {
    isx templates list --format=json | jq -r '
        .[] | select(.built and .version_outdated == false and
            .definition_changed == false and .parent_rebuilt == false) | .name'
}
current=$(current_templates)
rebuild=()
for name in "${templates[@]}"; do
    parent=$(yq -r '.parent' "$stage/$name.yaml")
    if ! grep -Fxq "$name" <<< "$current" || [[ " ${rebuild[*]-} " == *" $parent "* ]]; then
        rebuild+=("$name")
    fi
done
if [[ -n ${rebuild[*]-} ]]; then
    isx build "${rebuild[@]}"
    # ISX returns success even when a user declines the rebuild.
    current=$(current_templates)
    for name in "${templates[@]}"; do
        grep -Fxq "$name" <<< "$current" || fail "$name is missing or out of date. Rerun setup and accept the rebuild."
    done
fi
printf 'Open a plain session with %q branch personal --from tpl-opencode\n' "$(command -v isx)"
workers_approved() {
    [[ -s $isx_config/mcp.yaml ]] && yq -o=json "$isx_config/mcp.yaml" |
        jq -e --argjson required "$worker_names" '($required - (.templates // [])) == []' >/dev/null
}
if [[ -s $stage/jobs ]] && ! workers_approved; then
    echo "In ISX MCP setup, approve these workers for delegation: ${workers[*]}"
    isx mcp setup
    workers_approved || fail "Confirm ${workers[*]} with isx mcp setup, then rerun setup."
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

install_default "$stage/orca.yaml" "$app_dir/workspace/orca.yaml"
# Reuse the previous installer's snapshot for the existing public checkout.
install_default "$stage/orca-keycloak.yaml" "$app_dir/keycloak/orca.yaml" "$state_dir/orca.yaml"
if [[ -n $private ]]; then
    install_default "$stage/orca-keycloak-private.yaml" "$app_dir/keycloak-private/orca.yaml"
fi
"$repo/scripts/setup-orca.sh" "$stage/jobs" "$state_dir" "${projects[@]}"
