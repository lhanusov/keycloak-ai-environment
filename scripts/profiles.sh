#!/usr/bin/env bash
# Sourced by setup.sh. Render the selected profile before asking ISX to install it.
orca_recipe() {
    local command='env PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH" isx-orca-recipe'
    cat <<EOF
  - id: $1
    name: $2
    create: $command create --from $3
    suspend: $command suspend
    resume: $command resume
    destroy: $command destroy
EOF
}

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
            elif $name == "tpl-keycloak-private-opencode" then .accounts.github = $private
            elif .parent == "tpl-keycloak-private" then .parent = "tpl-keycloak-private-opencode"
            elif $name == "tpl-keycloak-orca" then .coordinator["control-over"] = $workers
            else . end' | yq -p=json -o=yaml
    } > "$stage/$name.yaml"
}

prepare_profiles() {
    local file name parent legacy_task
    provider=$choice
    if [[ $choice == both || $choice == all ]]; then provider=openai; fi
    models=$(yq -o=json "$models_file" | jq -ce --arg provider "$provider" '.[$provider] | objects')
    templates=(tpl-opencode tpl-opencode-orca tpl-java-opencode tpl-java-orca tpl-keycloak-opencode)
    if [[ -n $private ]]; then templates+=(tpl-keycloak-private-opencode); fi
    workers=()
    for file in "$workers_dir"/*.yaml; do
        name=${file##*/}
        name=${name%.yaml}
        [[ $name =~ ^tpl-worker-[a-z0-9-]+$ ]] || fail "Use tpl-worker-<name>.yaml in $workers_dir."
        parent=$(yq -o=json "$file" | jq -er '
            if has("coordinator") or has("accounts") or has("host-resources") then
                error("Workers must inherit their account and isolation settings") else .parent end')
        case "$parent" in
            tpl-keycloak-private-opencode|tpl-keycloak-private) [[ -n $private ]] || continue ;;
            tpl-keycloak-opencode|tpl-java-opencode|tpl-opencode) ;;
            *) fail "Choose a development template as the parent in $file." ;;
        esac
        workers+=("$name")
    done
    worker_names=$(jq -nc --args '$ARGS.positional' "${workers[@]}")
    templates+=("${workers[@]}" "$coordinator")
    for name in "${templates[@]}"; do render_template "$name"; done

    # Orca needs the recipes in each project's own main checkout.
    {
        echo 'environmentRecipes:'
        orca_recipe opencode-isx OpenCode tpl-opencode-orca
        orca_recipe java-isx 'GitHub and Java' tpl-java-orca
        orca_recipe keycloak-isx 'Keycloak coordinator' "$coordinator"
    } > "$stage/orca.yaml"
    {
        echo 'environmentRecipes:'
        orca_recipe keycloak-dev 'Keycloak development' tpl-keycloak-opencode
    } > "$stage/orca-keycloak.yaml"
    if [[ -n $private ]]; then
        {
            echo 'environmentRecipes:'
            orca_recipe keycloak-private 'Keycloak private' tpl-keycloak-private-opencode
        } > "$stage/orca-keycloak-private.yaml"
    fi

    # Resolve every scenario before registering any of them.
    : > "$stage/jobs"
    for file in "$scenarios_dir"/*.yaml; do
        [[ -e $file ]] || continue
        name=${file##*/}
        if [[ $name == keycloak-private-triage.yaml && -z $private ]]; then continue; fi
        # Ignore retired examples only when both installed files are unchanged.
        if [[ ! -e $repo/scenarios/$name && -f $state_dir/defaults/$name ]] &&
            cmp -s "$file" "$state_dir/defaults/$name" &&
            cmp -s "${file%.yaml}.md" "$state_dir/defaults/${name%.yaml}.md"; then continue; fi
        legacy_task=
        if [[ -s ${file%.yaml}.md ]]; then legacy_task=$(< "${file%.yaml}.md"); fi
        yq -o=json "$file" | jq -ce --argjson workers "$worker_names" --argjson models "$models" \
            --arg provider "$provider" --rawfile coordinator "$repo/prompts/coordinator.txt" \
            --arg legacy_task "$legacy_task" -f "$repo/scripts/scenario.jq" >> "$stage/jobs" ||
            fail "Check $file."
    done
    jq -es 'length == (unique_by(.name) | length)' "$stage/jobs" >/dev/null ||
        fail 'Use a unique name for each scenario.'
}
