#!/usr/bin/env bash
set -euo pipefail

render_herdr_templates() {
    local source_dir=$1 output_dir=$2 public_account=$3 private_account=${4:-}
    local worker_dir=${5:-"$source_dir/templates/workers"}
    local name worker_names file parent
    local templates=(tpl-opencode2-minimal tpl-opencode2-dev tpl-keycloak tpl-coordinator)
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
            tpl-opencode2-minimal|tpl-opencode2-dev|tpl-keycloak) ;;
            *) echo "Unsupported worker parent $parent in $file." >&2; return 1 ;;
        esac
        cp "$file" "$output_dir/$name.yaml"
        workers+=("$name")
    done
    for name in "${templates[@]}"; do
        case "$name" in
            tpl-opencode2-dev)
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

render_bifrost_tool() {
    local url=$1 provider=$2 models_file=$3 destination=$4
    local providers root
    [[ $url =~ ^https://[a-z0-9][a-z0-9.-]*\.internal/v1$ ]] || {
        echo 'Expected an inference-only ISX endpoint at https://NAME.internal/v1.' >&2
        return 1
    }
    case "$provider" in
        openai|anthropic) providers=$(jq -nc --arg provider "$provider" '[$provider]');;
        both|all) providers='["openai","anthropic"]';;
        *) echo 'Select openai, anthropic or both for Bifrost.' >&2; return 1;;
    esac
    root=$(yq -o=json "$models_file" | jq -ce --arg url "$url" --argjson providers "$providers" '
        . as $profiles |
        [$providers[] as $provider | $profiles[$provider][] |
          if (.model | type) != "string" or (.model | test("^[A-Za-z0-9._:/-]+$") | not)
          then error("Invalid model ID") else . end |
          ($provider + "/" + .model) as $id |
          {id:$id, effort:.effort}] |
        group_by(.id) | map(.[0].id as $id |
          (map(.effort | select(. != null)) | unique | map(
              if type != "string" or (test("^[a-z][a-z0-9-]*$") | not) then error("Invalid model effort") else . end |
              {id:.,body:{reasoning_effort:.}})) as $variants |
          {key:$id,value:({name:$id} + if ($variants | length) > 0 then {variants:$variants} else {} end)}) |
        from_entries |
        {providers:{bifrost:{
            name:"Local Bifrost",
            package:"@opencode/ai/providers/openai-compatible",
            settings:{baseURL:$url},
            headers:{"X-Isx-Instance-Secret":"{file:/run/isx/instance-secret}"},
            models:.
        }}}') || return
    jq -n --arg content "$root" '{
        name:"opencode2-bifrost", requires:["opencode2"],
        files:[{path:"/home/agentuser/.config/opencode/opencode.json",
            owner:"agentuser:agentuser",content:($content + "\n")}]
    }' | yq -p=json -o=yaml > "$destination"
}

set_herdr_model() {
    local file=$1 role=$2 provider=$3 models_file=$4 strategy=${5:-set} model
    case "$provider" in both|all) provider=openai ;; esac
    model=$(yq -o=json "$models_file" | jq -er --arg provider "$provider" --arg role "$role" '
        .[$provider][$role] |
        if (.model | type) != "string" or (.model | test("^[A-Za-z0-9._:/-]+$") | not)
        then error("Missing or invalid model for " + $role) else . end |
        (if $provider == "ibm-bob" then "" else "bifrost/" end) +
        $provider + "/" + .model + (if .effort then "#" + .effort else "" end)') || return
    model="$model" strategy="$strategy" yq -i '.env += [{"name": "ISX_OPENCODE_MODEL",
        "value": strenv(model), "strategy": strenv(strategy)}]' "$file"
}
