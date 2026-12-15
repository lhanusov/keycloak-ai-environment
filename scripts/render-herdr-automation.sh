#!/usr/bin/env bash
# Generate a disabled job for an already verified coordinator workspace.
set -euo pipefail
if [[ $# -ne 5 ]]; then
    echo 'Usage: render-herdr-automation.sh SCENARIO WORKSPACE_ID COORDINATOR_DIR PROVIDER MODELS' >&2
    exit 2
fi
source_dir=$(cd "$(dirname "$0")/.." && pwd -P)
scenario=$1 workspace=$2 workdir=$3 provider=$4 models_file=$5
suffix=${KEYCLOAK_WORKER_SUFFIX:-}
[[ -z $suffix || $suffix == -herdr ]] || exit 2
[[ $workspace =~ ^[A-Za-z0-9._:-]+$ && $workdir == /* ]] || {
    echo 'Expected an existing Herdr workspace ID and absolute coordinator directory.' >&2
    exit 2
}
case "$provider" in
    both|all) provider=openai ;;
    openai|anthropic|ibm-bob) ;;
    *) echo 'Unsupported provider selection.' >&2; exit 2 ;;
esac
models=$(yq -o=json "$models_file" | jq -ce --arg provider "$provider" '.[$provider] | objects')
yq -o=json "$scenario" |
    jq -ce --argjson models "$models" --arg provider "$provider" \
        --arg workspace "$workspace" --arg workdir "$workdir" --arg suffix "$suffix" \
        --rawfile coordinator "$source_dir/prompts/coordinator.txt" -f "$source_dir/scripts/scenario.jq" |
    jq '{backend:"herdr",automations:[.]}' | yq -p=json -o=yaml
