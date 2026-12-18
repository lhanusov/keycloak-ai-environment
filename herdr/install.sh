#!/usr/bin/env bash
# Install the Herdr project layout, starter Automations jobs and (on Linux) the Bob timer.
# Run through `./setup.sh --herdr-layout`, or directly after installing Herdr and the Automations plugin.
# Copies files, so it also works from the temporary tree of the release installer.
# Existing Automations jobs are never overwritten. No scheduled job is enabled: enable the Bob timer with
#   systemctl --user enable --now bob-keycloak-summary.timer
# and remove `disabled: true` from the pi job in the Automations config.
set -euo pipefail
src=$(cd "$(dirname "$0")" && pwd -P)

automations_dir=$(herdr plugin config-dir dnzzl.automations)
herdr_dir=$HOME/.config/herdr
mkdir -p "$automations_dir" "$herdr_dir"

install -m 755 "$src/project.sh" "$herdr_dir/project.sh"
install -m 755 "$src/bob-scheduled.sh" "$herdr_dir/bob-scheduled.sh"
echo "Installed $herdr_dir/project.sh and bob-scheduled.sh"

if [[ -e $automations_dir/automations.yaml ]]; then
    echo "Kept existing $automations_dir/automations.yaml"
else
    install -m 644 "$src/automations.yaml" "$automations_dir/automations.yaml"
    echo "Installed starter jobs (disabled) in $automations_dir/automations.yaml"
fi

if [[ $(uname -s) == Linux ]] && command -v systemctl >/dev/null 2>&1; then
    mkdir -p "$HOME/.config/systemd/user"
    install -m 644 "$src"/systemd/* "$HOME/.config/systemd/user/"
    systemctl --user daemon-reload
    echo 'Installed the Bob timer (not enabled).'
else
    echo 'Skipped the Bob timer: it needs systemd.'
fi
