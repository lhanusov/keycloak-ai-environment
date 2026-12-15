#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd -P)
source "$repo/scripts/render-herdr-templates.sh"

stage=$(mktemp -d "${TMPDIR:-/tmp}/keycloak-herdr-check.XXXXXXXX")
trap 'find "$stage" -depth -delete' EXIT
register_fixture_tool() {
    local name=$1 definition=$2
    isx tools validate "$definition"
    cp "$definition" ".incus-spawn/tools/$name.yaml"
}

for private in '' private; do
    cd "$stage"
    mkdir -p "profile-${private:-public}/.incus-spawn/"{images,tools}
    cd "profile-${private:-public}"
    selected=$(selected_providers all)
    render_pi_routing "$repo" "$repo/config/models.yaml" "$selected" pi-routing.yaml
    register_fixture_tool pi-routing pi-routing.yaml
    for tool in pi-private pi-coordinator keycloak-node24 pnpm sandbox-idea; do
        register_fixture_tool "$tool" "$repo/config/$tool.yaml"
    done
    if [[ -n $private ]]; then
        register_fixture_tool keycloak-private-triage "$repo/config/keycloak-private-triage.yaml"
    fi
    isx tools show pi >/dev/null
    render_pi_bob "$repo" fixture-instance fixture-team pi-ibm-bob.yaml
    register_fixture_tool pi-ibm-bob pi-ibm-bob.yaml
    render_herdr_templates "$repo" .incus-spawn/images public "$private"
    configure_pi_templates .incus-spawn/images "$repo/config/models.yaml" "$selected" '["openai"]' "$PWD/policy"
    yq -ei '.tools += ["pi-ibm-bob"]' .incus-spawn/images/tpl-pi-minimal.yaml
    yq -e '.tools[] | select(has("pi")) | .pi.providers == "anthropic"' .incus-spawn/images/tpl-pi-minimal.yaml >/dev/null
    # Validate as files outside the project template directory. In production
    # the coordinator definition must come from the trusted ISX user layer.
    mkdir candidates
    mv .incus-spawn/images/tpl-coordinator.yaml candidates/
    for file in candidates/*.yaml .incus-spawn/images/*.yaml; do
        isx templates validate "$file" --format=json |
            jq -e '.valid' >/dev/null
    done

    coordinator=candidates/tpl-coordinator.yaml
    yq -e '.parent == "tpl-pi-minimal"' "$coordinator" >/dev/null
    if [[ -n $private ]]; then
        yq -o=json "$coordinator" |
            jq -e '(.coordinator["control-over"] | sort) == ["tpl-worker-keycloak", "tpl-worker-keycloak-private"]' >/dev/null
    else
        yq -o=json "$coordinator" |
            jq -e '.coordinator["control-over"] == ["tpl-worker-keycloak"]' >/dev/null
        [[ ! -e .incus-spawn/images/tpl-keycloak-private.yaml &&
           ! -e .incus-spawn/images/tpl-worker-keycloak-private.yaml ]]
    fi
    yq -e '.accounts.github == "public"' .incus-spawn/images/tpl-pi-dev.yaml >/dev/null
    printf 'Validated %s template profile\n' "${private:-public}"
done

"$repo/scripts/render-herdr-automation.sh" "$repo/scenarios/keycloak-private-triage.yaml" \
    workspace-fixture /home/agentuser/sandbox both "$repo/config/models.yaml" '["openai"]' |
    yq -o=json | jq -e '.automations[0] |
        .disabled and .cron == "0 9 * * 1-5" and .workspace == "existing" and
        .workspace_id == "workspace-fixture" and .agent == "pi" and
        (.prompt | contains("openai/"))' >/dev/null
echo 'Validated disabled Herdr triage job'
