# Keycloak AI Environment

Run OpenCode 2 in ISX sandboxes, connect through Herdr TUI, and open development files in IntelliJ through JetBrains Gateway.

## Install

On a Linux laptop with rootless Podman and a systemd user session, run the release installer or `./setup.sh`.
Run it as your desktop user.
Choose OpenAI, Anthropic, IBM Bob, or a combination, then select a public-only ISX GitHub account and optional separate private account.

Setup installs pinned ISX and Herdr binaries when needed.
For OpenAI and Anthropic, accept the suggested Bifrost URL to install the local gateway and its inference-only ISX route.
Add your provider keys to the Bifrost dashboard at `http://127.0.0.1:18080`.
Bob-only setup uses the ISX Bob account and the pinned OpenCode 2 plugin.

On Apple Silicon macOS 15+, install Herdr TUI first.
For OpenAI or Anthropic, provide the URL of an existing inference-only ISX host route.
If a Keycloak template name already belongs to you, setup preserves it and uses a `-herdr` name for the new branch.

## Start working

| Template | Includes |
| --- | --- |
| `tpl-opencode2-minimal` | OpenCode 2 in an empty `~/sandbox` |
| `tpl-opencode2-dev` | OpenCode 2, Java, Maven, Node.js, pnpm, Podman, review tools and IntelliJ |
| `tpl-keycloak` | Dev tools, public Keycloak checkout and Keycloak AI Skills |
| `tpl-keycloak-private` | Public and private Keycloak checkouts with a separate account |

Run `isx branch personal --from tpl-opencode2-minimal`, then find the machine in Herdr.
Resume from the CLI with `isx run personal`.
In ISX, press F9 on a development instance and choose the Gateway action.

## Private triage

The only bundled scenario compares dashboard and GitHub triage counts and reports unassigned issue links.
It launches a fresh worker through the coordinator and saves the report inside ISX.
The weekday 09:00 schedule starts disabled.

The installer pins ISX 0.6.4 for interactive sandboxes. Private triage requires an ISX build with OpenCode 2 delegation support.
`--triage` checks that ISX MCP advertises a built, current OpenCode 2 worker before it installs the job.
Approve the worker in ISX MCP and start the coordinator from `tpl-coordinator`.
Create a Herdr workspace on that coordinator in `/home/agentuser/sandbox`.
Run `./setup.sh --triage MACHINE WORKSPACE_ID` to install the dedicated scheduler configuration.
Use `keycloak-herdr-automations run keycloak-private-triage` for an on-demand run or `keycloak-herdr-automations resume keycloak-private-triage` to enable the schedule.
On macOS, start `keycloak-herdr-automations daemon` in your login session for scheduled runs.

## Configure and test

Run `./setup.sh --configure` to change accounts or providers.
Enter `-` at the private-account prompt to clear it and pause the managed triage job.
Edit role defaults in `~/.config/keycloak-ai-environment/herdr/models.yaml`.
Add a worker YAML file in `~/.config/keycloak-ai-environment/herdr/workers/` and approve the built template in ISX MCP.
Use the [triage scenario](scenarios/keycloak-private-triage.yaml) as the starting point for a custom job.

Run `./setup.sh --check`, `node tests/setup.test.mjs` and `python3 tests/test_bifrost_relay.py`.
Build the release artifact with `scripts/package-release.sh HEAD > keycloak-ai-environment-install.sh`.
