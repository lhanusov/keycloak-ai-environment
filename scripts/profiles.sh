#!/usr/bin/env bash
# Sourced by setup.sh. Render the selected profile before asking ISX to install it.
render_template() {
    local name=$1 role= file="$repo/templates/$1.yaml"
    case "$name" in
        tpl-opencode) role=general ;;
        tpl-java-opencode) role=development ;;
        tpl-keycloak-orca) role=coordinator ;;
        tpl-worker-*) file="$workers_dir/$name.yaml" ;;
    esac
    {
        echo '# yaml-language-server: $schema=https://isx.run/schema/template.json'
        yq -o=json "$file" | jq --arg name "$name" --arg role "$role" --argjson models "$models" \
            --arg provider "$provider" --arg choice "$choice" --argjson bob "$bob" \
            --arg public "$public" --arg private "$private" --argjson workers "$worker_names" '
            if .name != $name then error("Filename must match template name") else . end |
            if $role != "" then
                ($models[$role] // error("Missing model for " + $role)) as $model |
                (.tools[] | objects | select(has("opencode")) | .opencode) =
                    ({provider:$provider,model:$model.model}
                     + if $model.effort then {effort:$model.effort} else {} end
                     + if $choice == "both" or $choice == "all" then {providers:"anthropic"} else {} end)
            else . end |
            if $name == "tpl-opencode" then
                .accounts.github = $public | if $bob then .tools += ["bob","opencode-ibm-bob"] else . end
            elif $name == "tpl-keycloak-private" then .accounts.github = $private
            elif $name == "tpl-keycloak-orca" then .coordinator["control-over"] = $workers
            else . end' | yq -p=json -o=yaml
    } > "$stage/$name.yaml"
}

prepare_profiles() {
    local file name parent
    provider=$choice
    if [[ $choice == both || $choice == all ]]; then provider=openai; fi
    models=$(yq -o=json "$models_file" | jq -ce --arg provider "$provider" '.[$provider] | objects')
    templates=(tpl-opencode tpl-opencode-orca tpl-java-opencode tpl-java-orca tpl-keycloak-opencode)
    if [[ -n $private ]]; then templates+=(tpl-keycloak-private); fi
    workers=()
    for file in "$workers_dir"/*.yaml; do
        name=${file##*/}
        name=${name%.yaml}
        [[ $name =~ ^tpl-worker-[a-z0-9-]+$ ]] || fail "Use tpl-worker-<name>.yaml in $workers_dir."
        parent=$(yq -o=json "$file" | jq -er '
            if has("coordinator") or has("accounts") or has("host-resources") then
                error("Workers must inherit their account and isolation settings") else .parent end')
        case "$parent" in
            tpl-keycloak-private) [[ -n $private ]] || continue ;;
            tpl-keycloak-opencode|tpl-java-opencode|tpl-opencode) ;;
            *) fail "Choose a development template as the parent in $file." ;;
        esac
        workers+=("$name")
    done
    worker_names=$(jq -nc --args '$ARGS.positional' "${workers[@]}")
    templates+=("${workers[@]}" "$coordinator")
    for name in "${templates[@]}"; do render_template "$name"; done

    # Resolve every scenario before registering any of them.
    : > "$stage/jobs"
    for file in "$scenarios_dir"/*.yaml; do
        [[ -e $file ]] || continue
        [[ -s ${file%.yaml}.md ]] || fail "Missing task for $file."
        yq -o=json "$file" | jq -ce --argjson workers "$worker_names" --argjson models "$models" \
            --arg provider "$provider" --rawfile coordinator "$repo/prompts/coordinator.txt" \
            --rawfile task "${file%.yaml}.md" -f "$repo/scripts/scenario.jq" >> "$stage/jobs" ||
            fail "Check $file."
    done
    jq -es 'length == (unique_by(.name) | length)' "$stage/jobs" >/dev/null ||
        fail 'Use a unique name for each scenario.'
}
