#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd -P)
source "$repo/scripts/render-herdr-templates.sh"

stage=$(mktemp -d "${TMPDIR:-/tmp}/keycloak-herdr-check.XXXXXXXX")
trap 'find "$stage" -depth -delete' EXIT
cd "$stage"
mkdir -p .incus-spawn/{images,tools}
for tool in pi-environment bob-environment keycloak-node24 pnpm sandbox-idea; do
    cp "$repo/config/$tool.yaml" ".incus-spawn/tools/$tool.yaml"
    isx tools validate ".incus-spawn/tools/$tool.yaml"
done
isx tools show pi >/dev/null
render_herdr_templates "$repo" .incus-spawn/images public
configure_pi_templates .incus-spawn/images "$repo/config/models.yaml" "$(selected_providers both)"
# Validate the coordinator outside the project template directory. Its actual
# definition comes from the trusted ISX user layer.
mv .incus-spawn/images/tpl-coordinator.yaml "$stage/tpl-coordinator.yaml"
for file in "$stage/tpl-coordinator.yaml" .incus-spawn/images/*.yaml; do
    isx templates validate "$file" --format=json | jq -e '.valid' >/dev/null
done
yq -o=json "$stage/tpl-coordinator.yaml" |
    jq -e '(.coordinator["control-over"] | length) >= 4' >/dev/null
yq -e '.accounts.github == "public"' .incus-spawn/images/tpl-pi-dev.yaml >/dev/null
yq -e '.accounts.github == "public"' .incus-spawn/images/tpl-bob-dev.yaml >/dev/null
echo 'Validated Pi and IBM Bob profiles'
