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
    if ! have herdr; then
        [[ $platform != macos-arm64 ]] || fail 'Install Herdr TUI 0.9.5 on this Mac and rerun setup.'
        install_asset "$platform/herdr" "$bin/herdr"
    fi
}

install_automation_plugin() {
    local plugins
    plugins=$(herdr plugin list --plugin dnzzl.automations --json) ||
        fail 'Cannot read the Herdr plugin registry.'
    if jq -e '.result.plugins == []' <<< "$plugins" >/dev/null; then
        herdr plugin install DnzzL/herdr-automations --ref v0.15.0 --yes
    elif ! jq -e '
        .result.plugins | length == 1 and any(.[];
            .plugin_id == "dnzzl.automations" and .source.kind == "github" and
            (.source.owner | ascii_downcase) == "dnzzl" and
            (.source.repo | ascii_downcase) == "herdr-automations")
    ' <<< "$plugins" >/dev/null; then
        fail 'Cannot reuse the Herdr Automations entry. Expected the upstream DnzzL/herdr-automations plugin.'
    fi
}
