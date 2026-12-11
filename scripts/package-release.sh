#!/usr/bin/env bash
# Write the end-user release ZIP to standard output.
set -euo pipefail

if [[ $# != 1 || -t 1 ]]; then
    echo 'Usage: scripts/package-release.sh <tag-or-commit> > keycloak-ai-environment.zip' >&2
    exit 2
fi
root=$(cd "$(dirname "$0")/.." && pwd -P)
commit=$(git -C "$root" rev-parse --verify --end-of-options "$1^{commit}")
exec git -C "$root" archive --format=zip --prefix=keycloak-ai-environment/ "$commit" -- \
    README.md CHANGELOG.md setup.sh demands.json templates \
    scripts/configure-mcp.mjs scripts/demands.mjs scripts/setup-orca.sh scripts/start-orca.sh
