#!/usr/bin/env bash
# Sourced by setup.sh. Keep all host installations in the developer's own account.
digest() {
    if have sha256sum; then sha256sum < "$1" | cut -d' ' -f1
    else shasum -a 256 < "$1" | cut -d' ' -f1; fi
}

# Only publish a fully downloaded executable. Existing tools elsewhere on PATH are reused.
download_asset() {
    local key=$1 output=$2 sha= url= dest=
    while IFS=$'\t' read -r sha url dest; do
        if [[ $dest == "$key" ]]; then break; fi
    done < "$repo/scripts/bundle-assets.tsv"
    [[ $dest == "$key" && $sha =~ ^[0-9a-f]{64}$ && $url == https://* ]] || fail "Missing download for $key."
    curl -fLsS --retry 2 "$url" -o "$output"
    [[ $(digest "$output") == "$sha" ]] || fail "SHA-256 checksum mismatch for $key."
}

install_asset() (
    local key=$1 dst=$2 partial
    if [[ -e $dst || -L $dst ]]; then
        [[ -x $dst && -f $dst ]] || fail "Another file occupies $dst."
        return
    fi
    partial=$(mktemp "$(dirname "$dst")/.keycloak-download.XXXXXXXX")
    trap 'rm -f "$partial"' EXIT
    download_asset "$key" "$partial"
    chmod 755 "$partial"
    if ! ln "$partial" "$dst"; then
        cmp -s "$partial" "$dst" || fail "Another file occupies $dst."
    fi
)

install_host_tools() {
    local bin="$HOME/.local/bin" tool
    mkdir -p "$bin"
    if [[ $platform == macos-arm64 ]] && have brew; then
        if ! have isx; then brew install Sanne/tap/incus-spawn; fi
        if ! have jq; then brew install jq; fi
        if [[ ! -d /Applications/Orca.app && ! -d $HOME/Applications/Orca.app ]]; then
            brew install --cask --appdir="$HOME/Applications" stablyai/orca/orca
        fi
    fi
    if ! have isx; then
        for tool in isx-proxy git-remote-isx; do
            install_asset "$platform/$tool" "$bin/$tool"
        done
        if [[ $platform == macos-arm64 ]]; then install_asset "$platform/isx-vm" "$bin/isx-vm"; fi
        install_asset "$platform/isx" "$bin/isx"
    fi
    if ! have jq; then install_asset "$platform/jq" "$bin/jq"; fi
    if ! have yq || ! yq --version | grep -q 'mikefarah/yq/.*v4\.'; then
        install_asset "$platform/yq" "$app_dir/yq"
        export PATH="$app_dir:$PATH"
    fi
    if ! have isx-orca-recipe; then
        # These two upstream releases ship the same recipe.
        case "$(isx --version)" in
            'isx 0.6.3 '*|'isx 0.6.4 '*) install_asset shared/isx-orca-recipe "$bin/isx-orca-recipe" ;;
            *) fail 'Install isx-orca-recipe matching your isx release, then rerun setup.' ;;
        esac
    fi
    if [[ $platform == macos-arm64 ]]; then
        if [[ ! -d /Applications/Orca.app && ! -d $HOME/Applications/Orca.app ]]; then
            local target="$HOME/Applications/Orca.app"
            [[ ! -e $target && ! -L $target ]] || fail "Another file occupies $target."
            download_asset "$platform/Orca.dmg" "$stage/Orca.dmg"
            mkdir -p "$HOME/Applications" "$stage/volume"
            hdiutil attach -readonly -nobrowse -mountpoint "$stage/volume" "$stage/Orca.dmg" >/dev/null
            mounted=true
            local copy_dir
            copy_dir=$(mktemp -d "$HOME/Applications/.keycloak-orca.XXXXXXXX")
            if ! ditto "$stage/volume/Orca.app" "$copy_dir/Orca.app"; then
                find "$copy_dir" -depth -delete
                fail 'Could not copy Orca.app.'
            fi
            mv "$copy_dir/Orca.app" "$target"
            rmdir "$copy_dir"
            hdiutil detach "$stage/volume" >/dev/null
            mounted=false
        fi
    elif ! have orca-ide; then
        install_asset "$platform/Orca.AppImage" "$app_dir/Orca.AppImage"
        printf 'Open %s and enable its CLI under Settings → General → Orca CLI.\n' "$app_dir/Orca.AppImage"
    fi
}
