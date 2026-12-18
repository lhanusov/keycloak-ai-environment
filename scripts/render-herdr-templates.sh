#!/usr/bin/env bash
set -euo pipefail

render_herdr_templates() {
    local source_dir=$1 output_dir=$2 public_account=$3
    local worker_dir=${4:-"$source_dir/templates/workers"}
    local name worker_names file parent
    local templates=(tpl-pi-minimal tpl-pi-dev tpl-pi-keycloak tpl-pi-keycloak-private tpl-bob-minimal tpl-bob-dev tpl-bob-keycloak tpl-bob-keycloak-private tpl-pi-coordinator tpl-bob-coordinator)
    local pi_workers=()
    local bob_workers=()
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
            tpl-pi-keycloak-private|tpl-pi-keycloak-private-herdr|tpl-pi-keycloak-private-native|tpl-pi-minimal|tpl-pi-dev|tpl-pi-keycloak|tpl-keycloak-private|tpl-keycloak)
                cp "$file" "$output_dir/$name.yaml"
                pi_workers+=("$name")
                ;;
            tpl-bob-keycloak-private|tpl-bob-minimal|tpl-bob-dev|tpl-bob-keycloak)
                cp "$file" "$output_dir/$name.yaml"
                bob_workers+=("$name")
                ;;
            *)
                echo "Unsupported worker parent $parent in $file." >&2
                return 1
                ;;
        esac
    done
    for name in "${templates[@]}"; do
        [[ -f "$source_dir/templates/$name.yaml" ]] || continue
        case "$name" in
            tpl-pi-dev|tpl-bob-dev)
                account="$public_account" yq '.accounts.github = strenv(account)' \
                    "$source_dir/templates/$name.yaml" > "$output_dir/$name.yaml"
                ;;
            tpl-pi-coordinator)
                worker_names=$(jq -nc --args '$ARGS.positional' "${pi_workers[@]}")
                worker_names="$worker_names" yq '.coordinator.control-over = env(worker_names)' \
                    "$source_dir/templates/$name.yaml" > "$output_dir/$name.yaml"
                ;;
            tpl-bob-coordinator)
                worker_names=$(jq -nc --args '$ARGS.positional' "${bob_workers[@]}")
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
        openai|anthropic) jq -nc --arg provider "$1" '[$provider]' ;;
        both) echo '["openai","anthropic"]' ;;
        *) echo 'Choose openai, anthropic or both with --configure. Stock ISX does not connect IBM Bob to Pi.' >&2; return 1 ;;
    esac
}

configure_pi_templates() {
    local output=$1 models=$2 selected=$3
    local name role tool
    for name in tpl-pi-minimal tpl-pi-dev tpl-pi-coordinator; do
        case "$name" in
            tpl-pi-minimal) role=general ;;
            tpl-pi-dev) role=development ;;
            tpl-pi-coordinator) role=coordinator ;;
        esac
        tool=$(yq -o=json "$models" | jq -ce --argjson selected "$selected" --arg role "$role" '
            ($selected[0]) as $provider |
            .[$provider][$role] as $profile |
            {pi: ({provider: $provider, model: $profile.model, effort: $profile.effort}
                + if ($selected | length) > 1 then {providers: ($selected[1:] | join(" "))} else {} end)}
        ') || return
        pi_tool="$tool" yq -i '.tools = ((.tools // []) | map(select(. != "pi"))) + [env(pi_tool)]' "$output/$name.yaml"
    done
}
