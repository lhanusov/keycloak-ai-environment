#!/usr/bin/env bash
# Invoked by setup.sh after validating the installer-owned definitions.
set -euo pipefail

start_managed_bifrost() {
    local route=keycloak-bifrost.isx.internal
    local container=keycloak-ai-bifrost
    local image=docker.io/maximhq/bifrost@sha256:f258ac001ad64e708be5b477f1648683cc1edc6dbe693aa48195a0526caa7fac
    local config="$isx_config/config.yaml" snapshot="$state_dir/bifrost-route.yaml"
    local dir="$app_dir/herdr" units="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
    local candidate="$stage/isx-config.yaml" declared="$stage/bifrost-route.yaml" active="$stage/current-route.yaml"
    local allowed service template key="$state_dir/bifrost.key" bootstrap="$dir/bifrost.json"
    for template in podman python3 systemctl; do
        have "$template" || fail "Install $template or supply an inference-only Bifrost URL."
    done
    systemctl --user show --property=Version >/dev/null ||
        fail 'Start your systemd user session or supply an existing Bifrost URL.'
    allowed=$(jq -nc --args '$ARGS.positional' "${templates[@]}")
    jq -n --argjson allow "$allowed" '{target:"127.0.0.1:18081",templates:$allow}' |
        yq -p=json -o=yaml >"$declared"
    if [[ -e $config || -L $config ]]; then
        [[ -f $config && ! -L $config ]] || fail "Expected a regular ISX config at $config."
        route="$route" yq '.["host-routes"][strenv(route)] // null' "$config" >"$active"
        if [[ $(cat "$active") != null ]] && ! cmp -s "$active" "$declared" && ! cmp -s "$active" "$snapshot"; then
            fail "The ISX host route $route already belongs to another setup."
        fi
        cp "$config" "$candidate"
    else
        printf '{}\n' >"$candidate"
    fi
    route="$route" declaration="$declared" yq -i '.["host-routes"][strenv(route)] = load(strenv(declaration))' "$candidate"
    isx validate --kind=config --format=json "$candidate" | jq -e '.valid' >/dev/null ||
        fail 'ISX rejected the proposed inference route.'

    mkdir -p "$dir" "$units"
    service="$units/keycloak-ai-bifrost.service"
    cat >"$stage/bifrost.service" <<UNIT
[Unit]
Description=Keycloak AI Bifrost and ISX inference relay

[Service]
Type=simple
ExecStartPre=$(command -v podman) start $container
ExecStart=$(command -v python3) "%h/.local/share/keycloak-ai-environment/herdr/bifrost-relay.py" 18081 18080 "%h/.config/incus-spawn/host-routes/$route.secret" "%h/.local/state/keycloak-ai-environment/herdr/bifrost.key"
ExecStopPost=-$(command -v podman) stop -t 10 $container
Restart=on-failure

[Install]
WantedBy=default.target
UNIT
    check_owned "$stage/bifrost.service" "$service" "$state_dir/defaults/bifrost.service"
    if [[ ! -e $key && ! -L $key ]]; then
        # The relay authenticates to Bifrost with a key that stays on the laptop.
        (umask 077; set -o noclobber; python3 -c 'import secrets; print("sk-bf-" + secrets.token_hex(32))' > "$key")
    fi
    [[ -f $key && ! -L $key ]] || fail "Expected a regular gateway key at $key."
    jq -n --rawfile key "$key" '
        {client:{disable_content_logging:true},
         governance:{virtual_keys:[{id:"keycloak-ai-environment",
             name:"Keycloak AI inference", value:($key|rtrimstr("\n")), is_active:true,
             provider_configs:["openai","anthropic"|{provider:.,allowed_models:["*"],key_ids:["*"],weight:1}]}]}}
    ' >"$stage/bifrost.json"
    check_owned "$stage/bifrost.json" "$bootstrap" "$state_dir/defaults/bifrost.json"
    install_default "$stage/bifrost.json" "$bootstrap"
    if podman container exists "$container"; then
        [[ $(podman container inspect --format '{{.Config.Image}}' "$container") == "$image" ]] &&
            [[ $(podman container inspect --format '{{index .Config.Labels "io.keycloak.ai.owner"}}' "$container") == herdr ]] ||
            fail "Container $container already exists with a different owner or image."
    else
        podman create --name "$container" --label io.keycloak.ai.owner=herdr \
            --userns=keep-id:uid=1000,gid=1000 --user 1000:1000 \
            -p 127.0.0.1:18080:8080 -v keycloak-ai-bifrost-data:/app/data \
            -v "$bootstrap:/app/data/config.json:ro,Z" "$image" >/dev/null
    fi
    install_default "$repo/scripts/bifrost-relay.py" "$dir/bifrost-relay.py"
    install_default "$stage/bifrost.service" "$service"
    (umask 077; cp "$candidate" "$config")
    cp "$declared" "$snapshot"
    systemctl --user daemon-reload
    systemctl --user enable --now keycloak-ai-bifrost.service
    systemctl --user is-active --quiet keycloak-ai-bifrost.service ||
        fail 'Bifrost service failed to start.'
    echo 'Configure providers in the Bifrost dashboard at http://127.0.0.1:18080.'
}
