# Keycloak AI Environment

Run OpenCode in ISX sandboxes from Orca Desktop or the CLI. Open the same remote files in IntelliJ IDEA through JetBrains Gateway.

## Install

On Linux x64/ARM64 or Apple Silicon macOS 15+, use Bash, Git and curl as your desktop user. Download `keycloak-ai-environment-install.sh` from [Releases](https://github.com/lhanusov/keycloak-ai-environment/releases) when available and run `bash keycloak-ai-environment-install.sh`. To try the PR, run `./setup.sh` from this branch.

1. In ISX, choose OpenCode or, for Bob alone, Bob Shell. In setup select `openai` (API key), `anthropic`, `both`, `ibm-bob` or `all`. Bob uses the [OpenCode extension](https://github.com/gcoadour/opencode-ibm-bob) and ISX's Bob account.
2. Name an ISX GitHub account restricted to public repositories. To enable private work, add a **different** account with `isx account add github` and enter its name when prompted. Check the permissions yourself. ISX account names cannot prove repository access.
3. Approve the listed workers in ISX MCP. In Orca, enable **General → Orca CLI** and **Experimental → Cloud VM**. When prompted, create one **Keycloak coordinator** worktree in the registered `workspace` project and keep it running.

## Choose a workspace

| Orca project | Run on | ISX template | Includes |
| --- | --- | --- | --- |
| `workspace` | OpenCode | `tpl-opencode-orca` | Blank Git workspace |
| `workspace` | GitHub and Java | `tpl-java-orca` | GitHub CLI, JDK 25 and Maven 3 |
| `keycloak` | Keycloak development | `tpl-keycloak-opencode` | Java tools, Keycloak and [AI Skills](https://github.com/lhanusov/keycloak-ai-skills) |
| `keycloak-private` | Keycloak private | `tpl-keycloak-private` | Keycloak development plus `keycloak-private` |
| `workspace` | Keycloak coordinator | `tpl-keycloak-orca` | ISX MCP delegation to approved workers |

For a CLI session without a repository use `isx branch personal --from tpl-opencode`. Use `tpl-java-opencode` for Java. Reopen with `isx run personal`.

Install [JetBrains Gateway](https://www.jetbrains.com/remote-development/gateway/) on the laptop. Find the sandbox with `isx list` and run `~/.local/bin/keycloak-idea <sandbox> [remote-directory]`. The IDE backend and code stay inside ISX.

## Automations

Choose **Automations → Keycloak worker smoke test → Run now** or use the CLI command printed by setup. Both bundled jobs start paused. Set schedules in Orca and keep the laptop awake. Avoid overlapping runs on one coordinator because ISX supports one active MCP connection there. Set `max-concurrent-tasks` and `max-instances` in [ISX's user-wide MCP settings](https://github.com/Sanne/incus-spawn/blob/v0.6.4/docs/MCP.md) to limit resource use.

Edit `~/.config/keycloak-ai-environment/` and rerun the installer to apply changes.

- `settings.yaml` selects accounts and providers. `models.yaml` sets model and effort per role.
- Copy a `workers/tpl-worker-*.yaml` file and change its name and parent. Use `tpl-keycloak-private` only for private tasks.
- Copy a matching `scenarios/<name>.yaml` and `<name>.md` pair. Set a unique name, worker and initial cron schedule. Optional `inputs` supply task data and `model` selects a profile in `models.yaml`.

| Scenario mode | Coordinator instructions |
| --- | --- |
| `review` (default) | Keep local changes for human review. |
| `report` | Save the report and remove only a successful, unchanged worker. |
| `draft-pr` | Require `repository: owner/repo`. Allow a tested change on a new branch and a draft PR. Never merge. |

These are agent instructions. Use scoped GitHub permissions to enforce access. Review results in Orca and `~/.local/state/keycloak-ai-environment/reports/` inside the coordinator. Resume retained work with `isx shell <sandbox> --task`. Keep the coordinator until you have collected the reports and handed off any work you need.

Updates preserve local edits. Changed or removed scenarios are paused in Orca. Rebuilds affect new sandboxes. If upgrading from the single-job installer, pause the old smoke test, collect any work, stop the old coordinator and create one under `workspace`.

[ISX setup](https://github.com/Sanne/incus-spawn/blob/v0.6.4/docs/guides/orca.md) · [Orca automations](https://github.com/stablyai/orca/blob/v1.4.305/docs/site/content/docs/cli/automations.mdx) · [Optional private triage script](scripts/keycloak-private-triage.sh)

For contributors, run `./setup.sh --check` and `node --test` with jq and Mike Farah yq v4 installed. Build the release asset with `scripts/package-release.sh HEAD > keycloak-ai-environment-install.sh`.
