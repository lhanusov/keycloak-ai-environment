#!/usr/bin/env bash
# Sourced by setup and the launcher when the release includes vendor/.
use_bundled_node() {
    local vendor=$1 os=$2 arch=$3 target
    case "$os/$arch" in
        Linux/x86_64) target=linux-x64 ;;
        Linux/aarch64) target=linux-arm64 ;;
        Darwin/arm64) target=macos-arm64 ;;
        *) echo "The release has no host tools for $os/$arch." >&2; return 1 ;;
    esac
    host_bundle="$vendor/$target"
    if [[ ! -x $host_bundle/runtime/node ]]; then
        echo "Missing bundled Node.js for $target. Extract the complete release archive and try again." >&2
        return 1
    fi
    export PATH="$host_bundle/runtime:$PATH"
}

link_bundled_tool() {
    local source=$1 target=$2
    [[ -f $source && -x $source ]] || fail "Missing bundled executable: $source"
    if [[ $source -ef $target ]]; then return; fi
    [[ ! -e $target && ! -L $target ]] || fail "Another file already occupies $target. Review it and rerun setup."
    ln -s "$source" "$target"
}

install_mac_orca() (
    local target="$HOME/Applications/Orca.app" image="$host_bundle/Orca.dmg"
    [[ -f $image ]] || fail "Missing bundled disk image: $image"
    [[ ! -e $target && ! -L $target ]] || fail "Another file already occupies $target."
    mkdir -p "$HOME/Applications"
    local scratch mounted=false
    scratch=$(mktemp -d "$HOME/Applications/.keycloak-orca.XXXXXXXX")
    mkdir "$scratch/volume"
    cleanup_orca() {
        if $mounted; then hdiutil detach "$scratch/volume" >/dev/null || return 1; fi
        node -e 'require("node:fs").rmSync(process.argv[1], { recursive: true, force: true })' "$scratch/Orca.app"
        if [[ -d $scratch/volume ]]; then rmdir "$scratch/volume"; fi
        rmdir "$scratch"
    }
    trap cleanup_orca EXIT
    hdiutil attach -readonly -nobrowse -mountpoint "$scratch/volume" "$image" >/dev/null
    mounted=true
    ditto "$scratch/volume/Orca.app" "$scratch/Orca.app"
    # Publish the fully copied, signed app in one rename.
    node -e 'require("node:fs").renameSync(process.argv[1], process.argv[2])' "$scratch/Orca.app" "$target"
)

install_bundled_tools() {
    local bin="$HOME/.local/bin" helper v2="$host_bundle/opencode"
    mkdir -p "$bin"
    if ! have isx; then
        for helper in isx-proxy git-remote-isx; do link_bundled_tool "$host_bundle/$helper" "$bin/$helper"; done
        if [[ $platform == Darwin ]]; then link_bundled_tool "$host_bundle/isx-vm" "$bin/isx-vm"; fi
        link_bundled_tool "$host_bundle/isx" "$bin/isx"
    fi
    if ! have opencode2; then
        if ! have opencode; then
            link_bundled_tool "$v2" "$bin/opencode"
        elif opencode_v2 opencode; then
            v2=$(command -v opencode)
        fi
        link_bundled_tool "$v2" "$bin/opencode2"
    fi
    if [[ $platform == Darwin ]]; then
        if [[ ! -d /Applications/Orca.app && ! -d "$HOME/Applications/Orca.app" ]]; then install_mac_orca; fi
    elif ! have orca-ide && [[ ! -x $app_dir/Orca.AppImage ]]; then
        mkdir -p "$app_dir"
        link_bundled_tool "$host_bundle/Orca.AppImage" "$app_dir/Orca.AppImage"
    fi
}
