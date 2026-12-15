# Keycloak AI Environment

Run Pi in ISX sandboxes from Herdr TUI or the CLI. Open development files in IntelliJ through JetBrains Gateway.

## Install

Run the release installer or `./setup.sh` as your desktop user. Setup installs ISX 0.6.4 and Herdr 0.9.5 where needed, then builds the templates. On Apple Silicon macOS 15+, install Herdr TUI first.

Choose OpenAI, Anthropic, IBM Bob, or a combination. ISX provides the credentials. OpenAI needs an ISX API-key account. Bob uses pi-bob 0.2.7 and asks for the instance and team IDs used to route inference. Select a public-only ISX GitHub account and, optionally, a separate private account.

| Start from | Includes |
| --- | --- |
| `tpl-pi-minimal` | Pi and Herdr in an empty `~/sandbox` |
| `tpl-pi-dev` | Empty sandbox with Java, Maven, Node, pnpm, Podman, review tools and IntelliJ |
| `tpl-keycloak` | Public Keycloak checkout and Keycloak AI Skills |
| `tpl-keycloak-private` | Public and private Keycloak checkouts with separate credentials |

Setup may append `-herdr` to Keycloak template names when a local definition already uses the original name.

## Work in a sandbox

Run `isx branch personal --from tpl-pi-minimal` to start Pi from the CLI. In Herdr, open the registered machine and run `cd ~/sandbox && pi`. Use `pi --continue` in that workspace, or `isx run personal` from the laptop, to resume. In the ISX TUI, press F9 on a development instance for Gateway.

New interactive sessions choose **Auto**. Pi displays the selected model and thinking level. Use `/model` to choose a model manually or return to `keycloak/auto`. Edit the role map in `~/.config/keycloak-ai-environment/herdr/models.yaml` and rerun setup to rebuild matching templates.

## Private Keycloak triage

The private provider list starts empty. Edit `~/.config/keycloak-ai-environment/herdr/private-policy/providers.json` to approve a selected provider, for example `["openai"]`, then rerun setup. Pi reads this file through an ISX read-only mount for sessions with private context. For private text in a previously public Pi session, use `/private` before adding that context.

Approve the private worker in ISX MCP and run `isx branch coordinator --from tpl-coordinator --mcp-client`. Create a Herdr workspace there in `/home/agentuser/sandbox`. Run `./setup.sh --triage coordinator WORKSPACE_ID` to verify the scoped worker and configure the job.

The job starts paused on a weekday 09:00 local schedule. Run it with `keycloak-herdr-automations run keycloak-private-triage` or enable scheduled runs with `keycloak-herdr-automations resume keycloak-private-triage`. Start `keycloak-herdr-automations daemon --standby` in your login session on macOS.

For another private report, copy the installed scenario YAML to a new file in the `scenarios/` configuration folder. Give it a unique name and an approved private Pi worker. Set a separate schedule, such as `0 10 * * 1-5` for 10:00 on weekdays, and leave enough time for the previous job to finish. Then rerun `--triage`.

## Reconfigure and check

Run `./setup.sh --configure` to change accounts or providers. Enter `-` at the private-account prompt to clear it and pause managed jobs. Retained instances keep their files.

Run `./setup.sh --check` and `node --test tests/*.test.mjs`. To build a release installer from a committed tree, run `scripts/package-release.sh HEAD > keycloak-ai-environment-install.sh`.
