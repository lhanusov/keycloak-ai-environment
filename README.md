# Keycloak AI Environment

Use OpenCode on your laptop, with a plain sandbox for everyday work and a Keycloak workspace for development and automation.

## Install

On Linux (x64 or ARM64) or Apple Silicon macOS 15+, run as your desktop user with Bash, Git and curl.

```sh
git clone https://github.com/lhanusov/keycloak-ai-environment.git
cd keycloak-ai-environment
./setup.sh
```

1. Choose OpenCode in ISX. Connect OpenAI, Anthropic or both, plus GitHub for the public checkout. For OpenAI, the default ISX account needs an API key. ChatGPT sign-in works only with Codex. Approve `tpl-keycloak-opencode` for MCP delegation.
2. In Orca Desktop settings, enable **General → Orca CLI** and **Experimental → Cloud VM**.
3. When setup asks, create one worktree with **Run on → Keycloak coordinator** and wait for it to connect. Keep it for automations. Rerun `./setup.sh` to resume.

## Start working

| In Orca, choose **Run on** | What you get |
| --- | --- |
| OpenCode | Public checkout without bundled skills |
| Keycloak development | JDK 25, GitHub CLI and [Keycloak AI Skills](https://github.com/lhanusov/keycloak-ai-skills) |
| Keycloak coordinator | ISX MCP for delegating to separate Keycloak workers |

For a plain CLI session without a repository, run `isx branch personal --from tpl-opencode`. Reopen it with `isx run personal`. If your shell cannot find ISX, use the full path printed by setup.

## Run a task

Open **Automations → Keycloak worker smoke test → Run now**, or use the CLI command printed by setup. The worker checks Java, the checkout and installed skills. Review its report and cleanup in the Orca session. No private repository access is needed.

The job starts paused. Enable it for weekdays at 09:00 or edit its cron schedule and timezone in Orca. Keep the laptop awake and the coordinator running. If you delete the coordinator, rerun setup to register a new paused job.

[ISX setup](https://github.com/Sanne/incus-spawn/blob/v0.6.4/docs/guides/orca.md) · [Orca automations](https://github.com/stablyai/orca/blob/v1.4.305/docs/site/content/docs/cli/automations.mdx) · [Optional private triage script](scripts/keycloak-private-triage.sh)

For contributors, run `./setup.sh --check` and `node --test`. The offline check validates templates when ISX is installed.
