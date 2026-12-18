# Keycloak AI Environment

Run native Pi in ISX sandboxes from Herdr TUI or the CLI. The installer registers the upstream Herdr Automations TUI plugin and builds public development profiles.

## Install

Run the release installer or `./setup.sh` as your desktop user. Setup installs ISX and Herdr where needed. On Apple Silicon macOS 15+, install Herdr TUI first.

Choose OpenAI, Anthropic, or both. ISX provides the credentials. OpenAI needs an ISX API-key account. For Claude, ISX accepts an Anthropic API key, Claude OAuth, or a Vertex AI account. With a Vertex AI account, choose `anthropic` for Claude or `both` for OpenAI and Claude. ISX routes the Claude requests through Vertex AI. Choose an ISX GitHub account restricted to public repositories.

| Start from | Includes |
| --- | --- |
| `tpl-pi-minimal` | Pi in an empty `~/sandbox` |
| `tpl-pi-dev` | Empty sandbox with Java, Maven, Node, pnpm, Podman, review tools, IntelliJ and Superpowers skills |
| `tpl-pi-keycloak` | Public Keycloak checkout and Keycloak AI Skills |
| `tpl-pi-keycloak-private` | Private Keycloak checkout and Keycloak AI Skills |
| `tpl-bob-minimal` | IBM Bob in an empty `~/sandbox` |
| `tpl-bob-dev` | Empty sandbox with Java, Maven, Node, pnpm, Podman, review tools, IntelliJ and Superpowers skills using IBM Bob |
| `tpl-bob-keycloak` | Public Keycloak checkout and Keycloak AI Skills with IBM Bob |
| `tpl-bob-keycloak-private` | Private Keycloak checkout and Keycloak AI Skills with IBM Bob |
| `tpl-pi-coordinator` | Native ISX MCP coordination for approved Pi workers |
| `tpl-bob-coordinator` | Native ISX MCP coordination for approved IBM Bob workers |

## Work in a sandbox

Run `isx branch personal --from tpl-pi-minimal` to start Pi from the CLI. In Herdr, open the registered machine and run `cd ~/sandbox && pi`. Use `pi --continue` in that workspace or `isx run personal` from the laptop to resume. Use `/model` inside Pi to choose a model. In the ISX TUI, press F9 on a development instance for Gateway.

Edit the Pi defaults in `~/.config/keycloak-ai-environment/herdr/models.yaml` and rerun setup. To add a public worker, copy the installed worker YAML in the `workers/` configuration folder, choose a unique name and a public parent, then rerun setup and approve the worker in ISX MCP.

## Upstream support

The official Herdr Automations board is available with `herdr plugin pane open --plugin dnzzl.automations --entrypoint board --placement overlay`. Version 0.15.0 schedules local Herdr sessions. Laptop jobs that target a saved SSH machine and serialization across jobs require upstream support.

Stock ISX 0.6.4 provides OpenAI and Anthropic account integration for Pi. IBM Bob through the ISX account, private-provider restrictions for Auto routing, and private Keycloak profiles and scheduled triage require upstream support. The installer provisions public profiles only. Existing installer-managed jobs are paused on upgrade. Earlier private template chains are preserved, and the new profiles use `-native` names when needed.

Run `./setup.sh --configure` to change accounts or providers. Run `./setup.sh --check` and `node tests/setup.test.mjs` to validate the installer.

## Herdr layout and schedules

Run `./setup.sh --herdr-layout` to install the project layout, the starter Automations jobs and, on Linux, a Bob timer. It installs the host tools and the Automations plugin if needed, but skips ISX initialization and the templates. Create the workspace with `~/.config/herdr/project.sh [root] [name]`. Existing Automations jobs are kept.

The Automations plugin cannot start IBM Bob, so Bob runs from the systemd user timer `bob-keycloak-summary.timer`. Both starter jobs are off. To turn them on, remove `disabled: true` from the installed `automations.yaml` in `herdr plugin config-dir dnzzl.automations`, and run `systemctl --user enable --now bob-keycloak-summary.timer`.
