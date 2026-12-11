#!/usr/bin/env bash
# Run this from the developer account that will open Orca.
set -euo pipefail

usage() {
    printf '%s\n' 'Usage: ./setup.sh [--provider openai|anthropic|both|bob] [--with-bob]' \
        '       ./setup.sh --check   Validate demands without installing or launching anything.' \
        'Default worker provider: openai. Run on your laptop, as your regular user.'
}
fail() { printf 'setup: %s\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }
opencode_v2() { [[ $("$1" --version) =~ (^|[[:space:]])v?2\. ]]; }
same_file() {
    [[ -f $1 && -f $2 ]] && node -e '
        const fs = require("node:fs");
        process.exit(fs.readFileSync(process.argv[1]).equals(fs.readFileSync(process.argv[2])) ? 0 : 1);
    ' "$1" "$2"
}

provider=openai
bob=false
check=false
while (($#)); do
    case "$1" in
        --provider) [[ $# -ge 2 ]] || fail '--provider needs a value'
            provider=$2; shift 2 ;;
        --with-bob) bob=true; shift ;;
        --check) check=true; shift ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; fail "Unknown option: $1" ;;
    esac
done
case "$provider" in openai|anthropic|both) ;; bob) bob=true ;; *) fail "Unknown provider: $provider" ;; esac

repo=$(cd "$(dirname "$0")" && pwd -P)
cd "$repo"
export PATH="$HOME/.local/bin:$HOME/.opencode/bin:$PATH"

platform=$(uname -s)
arch=$(uname -m)
case "$platform/$arch" in
    Linux/x86_64|Linux/aarch64) ;;
    Darwin/arm64) [[ $(sw_vers -productVersion | cut -d. -f1) -ge 15 ]] || fail 'isx needs macOS 15 or later.' ;;
    *) fail 'Supported hosts are Linux x86_64/aarch64 and Apple Silicon macOS 15+.' ;;
esac

if [[ -d $repo/vendor ]]; then
    source "$repo/scripts/install-bundled-tools.sh"
    use_bundled_node "$repo/vendor" "$platform" "$arch"
fi
have node && node -e 'process.exit(Number(process.versions.node.split(".")[0]) < 22 ? 1 : 0)' \
    || fail 'Install Node.js 22 or later, then rerun setup.'
if $check; then exec node "$repo/scripts/demands.mjs" --check; fi
[[ $EUID != 0 ]] || fail 'Run ./setup.sh as the developer, without sudo.'
have curl || fail 'Install curl, then rerun setup.'

stage=$(mktemp -d "${TMPDIR:-/tmp}/keycloak-setup.XXXXXXXX")
trap 'rm -f "$stage"/*; rmdir "$stage"' EXIT
app_dir="$HOME/.local/share/keycloak-ai-environment"
state_dir="$HOME/.local/state/keycloak-ai-environment"
isx_config="$HOME/.config/incus-spawn"

if [[ -d $repo/vendor ]]; then install_bundled_tools; fi

if ! have isx; then
    if [[ $platform == Darwin ]]; then
        have brew || fail 'Install Homebrew, then rerun setup.'
        brew install Sanne/tap/incus-spawn
    else
        curl -fsSL https://isx.run -o "$stage/install-isx"
        sh "$stage/install-isx"
    fi
fi

if ! have opencode2; then
    if ! have opencode; then
        curl -fsSL https://opencode.ai/v2/install -o "$stage/install-opencode"
        bash "$stage/install-opencode" --version 2.5.1 --no-modify-path
    else
        binary=$(command -v opencode)
        if ! opencode_v2 opencode; then
            # The curl installer replaces ~/.opencode/bin/opencode. Preserve an installed v1.
            have npm || fail 'Install npm to add OpenCode 2 alongside the existing OpenCode installation.'
            npm install --prefix "$app_dir/opencode-v2" --no-audit --no-fund @opencode/cli@2.5.1
            binary="$app_dir/opencode-v2/node_modules/.bin/opencode2"
        fi
        mkdir -p "$HOME/.local/bin"
        ln -s "$binary" "$HOME/.local/bin/opencode2"
    fi
fi
have opencode2 && opencode_v2 opencode2 || fail 'Orca Team requires opencode2 version 2.x on PATH.'

if [[ $platform == Darwin ]]; then
    if [[ ! -d /Applications/Orca.app && ! -d "$HOME/Applications/Orca.app" ]]; then
        have brew || fail 'Install Homebrew or Orca Desktop, then rerun setup.'
        brew install --cask stablyai/orca/orca
    fi
elif ! have orca-ide; then
    if [[ ! -e $app_dir/Orca.AppImage ]]; then
        if [[ $arch == x86_64 ]]; then
            asset=orca-linux.AppImage
            digest=372ce2aa80b43b6118849254d025e66c8024616cdfb288a8b26616613556c1cb
        else
            asset=orca-linux-arm64.AppImage
            digest=f8e5fa782d9ef11bbe8005eaaf46bec96b91c9bb2bf2da2504948604377d19d2
        fi
        curl -fLsS "https://github.com/stablyai/orca/releases/download/v1.4.305/$asset" -o "$stage/Orca.AppImage"
        (cd "$stage" && printf '%s  %s\n' "$digest" Orca.AppImage | sha256sum -c -)
        mkdir -p "$app_dir"
        chmod 755 "$stage/Orca.AppImage"
        mv "$stage/Orca.AppImage" "$app_dir/Orca.AppImage"
    fi
    printf 'Open %s once and register the CLI in Settings → General → Orca CLI.\n' "$app_dir/Orca.AppImage"
fi

if [[ ! -e $isx_config/.init-complete ]]; then
    if [[ $platform == Linux ]]; then
        printf '%s\n' 'First-time isx initialization may ask for sudo to configure Incus, networking, firewall and services.'
    fi
    printf '%s\n' 'Complete isx initialization. You can decline to open the example agent.'
    isx init
fi

# isx init can add a Linux user to incus-admin after their shell has started.
if [[ $platform == Linux ]] && ! id -Gn | tr ' ' '\n' | grep -Fxq incus-admin \
        && id -Gn "$(id -un)" | tr ' ' '\n' | grep -Fxq incus-admin; then
    have sg || fail 'Log out and back in to activate incus-admin membership, then rerun setup.'
    options="--provider $provider"
    if $bob; then options="$options --with-bob"; fi
    sg incus-admin -c "./setup.sh $options"
    exit
fi

common=tpl-keycloak-base
standard=tpl-keycloak-opencode
workers=()
cp "templates/$common.yaml" "$stage/$common.yaml"
case "$provider" in
    openai) cp "templates/$standard.yaml" "$stage/$standard.yaml" ;;
    anthropic) sed 's/^      provider: openai$/      provider: anthropic/' "templates/$standard.yaml" > "$stage/$standard.yaml" ;;
    both) sed 's/^      provider: openai$/      provider: openai\
      providers: anthropic/' "templates/$standard.yaml" > "$stage/$standard.yaml" ;;
esac
if [[ $provider != bob ]]; then workers+=("$standard"); fi
if $bob; then
    workers+=("$standard-bob")
    cp "templates/$standard-bob.yaml" "$stage/$standard-bob.yaml"
fi
names=("$common" "${workers[@]}")

mkdir -p "$state_dir/templates"
for name in "${names[@]}"; do
    desired="$stage/$name.yaml"
    target="$isx_config/images/$name.yaml"
    previous="$state_dir/templates/$name.yaml"
    if [[ ! -e $target ]]; then
        isx templates new "$name" --from "$desired"
    elif ! same_file "$desired" "$target"; then
        same_file "$previous" "$target" || fail "$target has local changes. Review it before re-running setup."
        isx templates new "$name" --from "$desired" --replace
    fi
    cp "$desired" "$previous"
done

# Compare only this project's images. Global --missing/--out-of-sync also rebuilds unrelated images.
isx templates list --format=json > "$stage/inventory.json"
pending=()
rebuild_parent=false
for name in "${names[@]}"; do
    status=$(node -e '
        const rows = JSON.parse(require("node:fs").readFileSync(process.argv[1], "utf8"));
        const row = rows.find(item => item.name === process.argv[2]);
        if (!row) throw Error("Host template not found: " + process.argv[2]);
        console.log(row.built && !row.version_outdated && !row.definition_changed && !row.parent_rebuilt ? "ready" : "build");
    ' "$stage/inventory.json" "$name")
    if [[ $status == build ]] || $rebuild_parent; then
        pending+=("$name")
        if [[ $name == "$common" ]]; then rebuild_parent=true; fi
    fi
done
if ((${#pending[@]})); then
    printf '%s\n' 'isx may ask you to configure GitHub and the chosen model provider accounts.'
    isx build "${pending[@]}"
fi

node "$repo/scripts/configure-mcp.mjs" "${workers[@]}"
"$repo/scripts/setup-orca.sh"
