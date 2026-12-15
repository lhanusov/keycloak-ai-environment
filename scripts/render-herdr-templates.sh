#!/usr/bin/env bash
set -euo pipefail

render_herdr_templates() {
    local source_dir=$1 output_dir=$2 public_account=$3 private_account=${4:-}
    local worker_dir=${5:-"$source_dir/templates/workers"}
    local name worker_names file parent
    local templates=(tpl-pi-minimal tpl-pi-dev tpl-keycloak tpl-coordinator)
    local workers=()
    if [[ -n $private_account ]]; then templates+=(tpl-keycloak-private); fi
    for file in "$worker_dir"/*.yaml; do
        [[ -e $file ]] || continue
        name=${file##*/}
        name=${name%.yaml}
        if ! [[ $name =~ ^tpl-worker-[a-z0-9-]+$ ]] ||
                ! worker_name="$name" yq -e '
                    .name == strenv(worker_name) and
                    (has("accounts") or has("host-resources") or has("coordinator") | not)
                ' "$file" >/dev/null; then
            echo "Invalid worker definition at $file. Use a matching name and inherit the account and permissions." >&2
            return 1
        fi
        parent=$(yq -er '.parent' "$file")
        case "$parent" in
            tpl-keycloak-private) [[ -n $private_account ]] || continue ;;
            tpl-pi-minimal|tpl-pi-dev|tpl-keycloak) ;;
            *) echo "Unsupported worker parent $parent in $file." >&2; return 1 ;;
        esac
        cp "$file" "$output_dir/$name.yaml"
        workers+=("$name")
    done
    for name in "${templates[@]}"; do
        case "$name" in
            tpl-pi-dev)
                account="$public_account" yq '.accounts.github = strenv(account)' \
                    "$source_dir/templates/$name.yaml" > "$output_dir/$name.yaml"
                ;;
            tpl-keycloak-private)
                account="$private_account" yq '.accounts.github = strenv(account)' \
                    "$source_dir/templates/$name.yaml" > "$output_dir/$name.yaml"
                ;;
            tpl-coordinator)
                worker_names=$(jq -nc --args '$ARGS.positional' "${workers[@]}")
                worker_names="$worker_names" yq '.coordinator.control-over = env(worker_names)' \
                    "$source_dir/templates/$name.yaml" > "$output_dir/$name.yaml"
                ;;
            *)
                cp "$source_dir/templates/$name.yaml" "$output_dir/$name.yaml"
                ;;
        esac
    done

}

selected_providers() {
    case "$1" in
        openai|anthropic|ibm-bob) jq -nc --arg provider "$1" '[$provider]' ;;
        both) echo '["openai","anthropic"]' ;;
        openai+bob) echo '["openai","ibm-bob"]' ;;
        anthropic+bob) echo '["anthropic","ibm-bob"]' ;;
        all) echo '["openai","anthropic","ibm-bob"]' ;;
        *) echo 'Choose openai, anthropic, both, ibm-bob, openai+bob, anthropic+bob or all.' >&2; return 1 ;;
    esac
}

private_providers() {
    jq -ce --argjson selected "$2" '
        if type != "array" then error("Private providers must be a JSON array")
        elif any(.[]; IN("openai", "anthropic", "ibm-bob") | not)
        then error("Private providers must be openai, anthropic, or ibm-bob")
        else reduce .[] as $provider ([];
            if ($selected | index($provider)) == null or index($provider) != null
            then . else . + [$provider] end)
        end' "$1"
}

configure_pi_templates() {
    local output=$1 models=$2 selected=$3 approved=$4 policy_dir=$5
    local public_tool name providers role
    public_tool=$(pi_tool "$selected" "$models" general) || return
    # ISX accepts one default provider and a space-delimited list of additional managed providers.
    pi_tool="$public_tool" policy_dir="$policy_dir" yq -i '
        .tools |= map(select(. != "pi")) | .tools += [env(pi_tool)] |
        .["host-resources"] = [{"source": strenv(policy_dir), "path": "/mnt/keycloak-ai-policy", "mode": "readonly"}]
    ' "$output/tpl-pi-minimal.yaml"
    for name in tpl-pi-dev tpl-coordinator tpl-keycloak-private; do
        [[ -f $output/$name.yaml ]] || continue
        providers=$approved role=development
        case "$name" in
            tpl-pi-dev) providers=$selected ;;
            tpl-coordinator) role=coordinator ;;
        esac
        pi_tool=$(pi_tool "$providers" "$models" "$role") || return
        pi_tool="$pi_tool" yq -i '.tools += [env(pi_tool)]' "$output/$name.yaml"
    done
}

pi_tool() {
    local selected=$1 models=$2 role=$3
    yq -o=json "$models" | jq -ce --argjson selected "$selected" --arg role "$role" '
        . as $models |
        ($selected[0] // "restricted") as $provider |
        {pi: {provider: $provider, providers: (
            $selected[1:] | map(select(. != "ibm-bob")) | if length == 0 then null else join(" ") end
        ), model: ($models[$provider][$role].model // null), effort: ($models[$provider][$role].effort // null)}}'
}

render_pi_routing() {
    local repo=$1 models=$2 selected=$3 destination=$4 policy
    policy=$(yq -o=json "$models" | jq -ce --argjson providers "$selected" '
        . as $models | {providers:$providers, models:$models} |
        if any($providers[]; $models[.] | type != "object")
        then error("A selected provider is missing from the model map")
        else . end')
    policy="$policy" router="$repo/config/pi-router.js" yq '
        .files[0].content = load_str(strenv(router)) |
        .files[1].content = strenv(policy)
    ' "$repo/config/pi-routing.yaml" > "$destination"
}

render_pi_bob() {
    local repo=$1 instance=$2 team=$3 destination=$4
    instance="$instance" team="$team" yq '
        (.env[] | select(.name == "IBM_BOB_INSTANCE_ID").value) = strenv(instance) |
        (.env[] | select(.name == "IBM_BOB_TEAM_ID").value) = strenv(team)
    ' "$repo/config/pi-ibm-bob.yaml" > "$destination"
}
