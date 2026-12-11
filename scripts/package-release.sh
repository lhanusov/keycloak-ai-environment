#!/usr/bin/env bash
# Build a release ZIP on Linux or macOS with Git, curl, tar, zip, unzip, and a SHA-256 utility.
# Set KCE_ASSET_CACHE to a directory to reuse verified downloads across releases.
set -euo pipefail
export LC_ALL=C TZ=UTC
unset ZIPOPT UNZIP UNZIPOPT
umask 022

if [[ $# -lt 1 || $# -gt 2 || -t 1 ]]; then
    echo 'Usage: scripts/package-release.sh <tag-or-commit> [linux-x64|linux-arm64|macos-arm64] > release.zip' >&2
    exit 2
fi
platform=${2:-}
case "$platform" in
    ''|linux-x64|linux-arm64|macos-arm64) ;;
    *) echo "Unknown release platform: $platform" >&2; exit 2 ;;
esac
root=$(cd "$(dirname "$0")/.." && pwd -P)
commit=$(git -C "$root" rev-parse --verify --end-of-options "$1^{commit}")
stage=$(mktemp -d)
trap 'find "$stage" -depth -delete' EXIT
app="$stage/keycloak-ai-environment"
cache=${KCE_ASSET_CACHE:-$stage/downloads}
mkdir -p "$cache" "$app/vendor"
cache=$(cd "$cache" && pwd -P)
git -C "$root" -c tar.umask=0022 archive --format=tar "$commit" -- README.md CHANGELOG.md setup.sh demands.json templates examples/orca \
    scripts/configure-mcp.mjs scripts/demands.mjs scripts/setup-orca.sh scripts/start-orca.sh \
    scripts/install-bundled-tools.sh | tar -xf - -C "$app"
git -C "$root" show "$commit:scripts/bundle-assets.tsv" > "$app/vendor/SOURCES.tsv"
if [[ -n "$platform" ]]; then
    # The manifest's destination column starts with a platform or shared/.
    grep -e '^#' -e $'\tshared/' -e $'\t'"$platform/" "$app/vendor/SOURCES.tsv" > "$stage/selected.tsv"
    mv "$stage/selected.tsv" "$app/vendor/SOURCES.tsv"
fi

if command -v sha256sum >/dev/null; then
    sha=(sha256sum)
else
    sha=(shasum -a 256)
fi
while IFS=$'\t' read -r digest url destination member; do
    [[ -n "$digest" && "$digest" != \#* ]] || continue
    asset="$cache/$digest"
    if [[ ! -f "$asset" ]] || ! printf '%s  %s\n' "$digest" "$asset" | "${sha[@]}" -c - >/dev/null; then
        echo "Downloading ${url##*/}" >&2
        # Download to a private temporary file before publishing it to a shared cache.
        download=$(mktemp "$cache/.download.XXXXXXXX")
        if ! curl -fLsS --retry 2 "$url" -o "$download" ||
                ! printf '%s  %s\n' "$digest" "$download" | "${sha[@]}" -c - >&2; then
            rm -f "$download"
            exit 1
        fi
        mv -f "$download" "$asset"
    fi

    target="$app/vendor/$destination"
    mkdir -p "$(dirname "$target")"
    case "$url" in
        *.tar.gz) tar -xzOf "$asset" "$member" > "$target" ;;
        *.zip) unzip -p "$asset" "$member" > "$target" ;;
        *) cp "$asset" "$target" ;;
    esac
    case "$destination" in
        shared/licenses/*|*.dmg) chmod 644 "$target" ;;
        *) chmod 755 "$target" ;;
    esac
done < "$app/vendor/SOURCES.tsv"

# Info-ZIP encodes local timestamps. Use the commit time in UTC for every entry.
stamp=$(git -C "$root" show -s --date=format-local:%Y%m%d%H%M.%S --format=%cd "$commit")
find "$app" -type f -exec touch -t "$stamp" {} +
(cd "$stage" && find keycloak-ai-environment -type f | sort | zip -X -q -n .AppImage:.dmg bundle.zip -@)
cat "$stage/bundle.zip"
