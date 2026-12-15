#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd -P)
source "$repo/scripts/render-herdr-templates.sh"

stage=$(mktemp -d "${TMPDIR:-/tmp}/keycloak-herdr-check.XXXXXXXX")
trap 'find "$stage" -depth -delete' EXIT
register_fixture_tool() {
    local name=$1 definition=$2
    if isx tools show "$name" >/dev/null 2>&1; then
        # A real user tool with this name can already exist after setup.
        mkdir -p .incus-spawn/tools
        cp "$definition" ".incus-spawn/tools/$name.yaml"
        isx tools validate ".incus-spawn/tools/$name.yaml"
    else
        isx tools new --project --from "$definition" "$name"
    fi
}

for private in '' private; do
    cd "$stage"
    mkdir -p "profile-${private:-public}/.incus-spawn/images"
    cd "profile-${private:-public}"
    for tool in opencode2 opencode2-coordinator opencode2-ibm-bob keycloak-node24 pnpm sandbox-idea; do
        register_fixture_tool "$tool" "$repo/config/$tool.yaml"
    done
    if [[ -n $private ]]; then
        register_fixture_tool keycloak-private-triage "$repo/config/keycloak-private-triage.yaml"
    fi
    isx tools show opencode2 >/dev/null
    render_herdr_templates "$repo" .incus-spawn/images public "$private"
    render_bifrost_tool https://bifrost.isx.internal/v1 both "$repo/config/models.yaml" bifrost.yaml
    register_fixture_tool opencode2-bifrost bifrost.yaml
    yq -i '.tools += ["opencode2-bifrost","opencode2-ibm-bob"]' .incus-spawn/images/tpl-opencode2-minimal.yaml
    set_herdr_model .incus-spawn/images/tpl-opencode2-minimal.yaml general both "$repo/config/models.yaml" set-if-unset
    set_herdr_model .incus-spawn/images/tpl-opencode2-dev.yaml development both "$repo/config/models.yaml"
    set_herdr_model .incus-spawn/images/tpl-coordinator.yaml coordinator both "$repo/config/models.yaml"
    yq -r '.files[0].content' bifrost.yaml |
        jq -e '.providers.bifrost.models | has("openai/gpt-6.2-sol") and has("anthropic/claude-sonnet-5-5")' >/dev/null
    # Validate as files outside the project template directory. In production
    # the coordinator definition must come from the trusted ISX user layer.
    mkdir candidates
    mv .incus-spawn/images/tpl-coordinator.yaml candidates/
    for file in candidates/*.yaml .incus-spawn/images/*.yaml; do
        isx templates validate "$file" --format=json |
            jq -e '.valid' >/dev/null
    done

    coordinator=candidates/tpl-coordinator.yaml
    yq -e '.parent == "tpl-opencode2-minimal"' "$coordinator" >/dev/null
    if [[ -n $private ]]; then
        yq -o=json "$coordinator" |
            jq -e '(.coordinator["control-over"] | sort) == ["tpl-worker-keycloak", "tpl-worker-keycloak-private"]' >/dev/null
    else
        yq -o=json "$coordinator" |
            jq -e '.coordinator["control-over"] == ["tpl-worker-keycloak"]' >/dev/null
        [[ ! -e .incus-spawn/images/tpl-keycloak-private.yaml &&
           ! -e .incus-spawn/images/tpl-worker-keycloak-private.yaml ]]
    fi
    yq -e '.accounts.github == "public"' .incus-spawn/images/tpl-opencode2-dev.yaml >/dev/null
    printf 'Validated %s template profile\n' "${private:-public}"
done

"$repo/scripts/render-herdr-automation.sh" "$repo/scenarios/keycloak-private-triage.yaml" \
    workspace-fixture /home/agentuser/sandbox both "$repo/config/models.yaml" |
    yq -o=json | jq -e '.automations[0] |
        .disabled and .cron == "0 9 * * 1-5" and .workspace == "existing" and
        .workspace_id == "workspace-fixture" and (.prompt | contains("bifrost/openai/gpt-6-luna"))' >/dev/null
echo 'Validated disabled Herdr triage job'
