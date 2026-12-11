#!/usr/bin/env bash
# Produce a self-contained configuration installer from a committed revision.
set -euo pipefail
export LC_ALL=C TZ=UTC
if [[ $# != 1 || -t 1 ]]; then
    echo 'Usage: scripts/package-release.sh <tag-or-commit> > keycloak-ai-environment-install.sh' >&2
    exit 2
fi
root=$(cd "$(dirname "$0")/.." && pwd -P)
revision=$(git -C "$root" rev-parse --verify --end-of-options "$1^{commit}")
printf '#!/usr/bin/env bash\nset -euo pipefail\nrevision=%s\n' "$revision"
cat <<'INSTALLER'
releases="${XDG_DATA_HOME:-$HOME/.local/share}/keycloak-ai-environment/releases"
release="$releases/$revision"
if [[ ! -e $release && ! -L $release ]]; then
    mkdir -p "$releases"
    stage=$(mktemp -d "$releases/.install.XXXXXXXX")
    trap 'find "$stage" -depth -delete' EXIT
    # GNU and BSD base64 use different flags for decoding.
    if base64 --decode </dev/null >/dev/null 2>&1; then decode=--decode; else decode=-D; fi
    base64 "$decode" > "$stage/release.zip" <<'KEYCLOAK_RELEASE_FILES'
INSTALLER
git -C "$root" -c tar.umask=0022 archive --format=zip "$revision" -- \
    README.md CHANGELOG.md setup.sh \
    templates/tpl-keycloak-base.yaml templates/tpl-keycloak-opencode.yaml \
    examples/orca/orca.yaml examples/orca/tpl-keycloak-orca.yaml \
    scripts/bundle-assets.tsv scripts/install-host-tools.sh scripts/setup-orca.sh \
    scripts/keycloak-private-triage.sh prompts/coordinator.txt prompts/initial-skeleton.txt | base64 | tr -d '\r\n'
printf '\n'
cat <<'INSTALLER'
KEYCLOAK_RELEASE_FILES
    unzip -qo "$stage/release.zip" -d "$stage/$revision"
    printf '%s\n' "$revision" > "$stage/$revision/.release-commit"
    # Publish the complete directory on the same filesystem. A concurrent install can win.
    if ! mv -n "$stage/$revision" "$releases/"; then
        [[ -e $release || -L $release ]] || exit 1
    fi
    find "$stage" -depth -delete
    trap - EXIT
fi
if [[ ! -f $release/.release-commit || $(cat "$release/.release-commit") != "$revision" ]]; then
    echo "An existing path occupies $release. Review it before running this installer." >&2
    exit 1
fi
printf 'Release directory: %s\n' "$release"
exec "$release/setup.sh" "$@"
INSTALLER
