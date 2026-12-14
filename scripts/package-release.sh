#!/usr/bin/env bash
# Build the single GitHub Releases asset from a tag, commit or test tree.
set -euo pipefail
if [[ $# != 1 || -t 1 ]]; then
    echo 'Usage: scripts/package-release.sh <revision> > keycloak-ai-environment-install.sh' >&2
    exit 2
fi
cd "$(dirname "$0")/.."
tree=$(git rev-parse --verify --end-of-options "$1^{tree}")
files=(setup.sh orca.yaml scripts/bundle-assets.tsv)
while IFS= read -r path; do
    case "$path" in
        scripts/package-release.sh) continue ;;
        scripts/*.sh|scripts/*.jq|templates/*.yaml|config/*.yaml|config/*.json|\
        scenarios/*.yaml|scenarios/*.md|prompts/*.txt|prompts/*.md) files+=("$path") ;;
    esac
done < <(git ls-tree -r --name-only "$tree" -- scripts templates config scenarios prompts)

cat <<'INSTALLER'
#!/usr/bin/env bash
set -euo pipefail
stage=$(mktemp -d "${TMPDIR:-/tmp}/keycloak-installer.XXXXXXXX")
trap 'find "$stage" -depth -delete' EXIT
# macOS and GNU base64 use different decode flags.
if base64 --decode </dev/null >/dev/null 2>&1; then decode=--decode; else decode=-D; fi
base64 "$decode" <<'KEYCLOAK_ARCHIVE' | tar -xzf - -C "$stage"
INSTALLER
git -c tar.umask=0022 archive --format=tar --mtime=2000-01-01T00:00:00Z "$tree" -- "${files[@]}" |
    gzip -n | base64 | tr -d '\r\n'
printf '\n'
cat <<'INSTALLER'
KEYCLOAK_ARCHIVE
"$stage/setup.sh" "$@"
INSTALLER
