# Keycloak AI Environment

Run OpenCode in ISX sandboxes from Orca Desktop or the CLI. Open the same remote files in IntelliJ IDEA through JetBrains Gateway.

## Install

On Linux x64/ARM64 or Apple Silicon macOS 15+, use Bash, Git and curl as your desktop user. Download `keycloak-ai-environment-install.sh` from [Releases](https://github.com/lhanusov/keycloak-ai-environment/releases) when available and run `bash keycloak-ai-environment-install.sh`. To try the PR, run `./setup.sh` from this branch.

1. In ISX, choose OpenCode or, for Bob alone, Bob Shell. In setup select `openai` (API key), `anthropic`, `both`, `ibm-bob` or `all`. Bob uses the [OpenCode extension](https://github.com/gcoadour/opencode-ibm-bob) and ISX's Bob account.
2. Choose an **ISX account name** restricted to public repositories. Leave private access blank to skip it. For private triage, enter a separate account name or type `+` to add one with read access to contents and issues in `keycloak/keycloak-private`.
3. In Orca, enable **General → Orca CLI** and **Experimental → Cloud VM**. For automation, approve the workers in ISX MCP and create a **Keycloak coordinator** worktree under `workspace` when setup asks.

## Choose a workspace

Orca lists two projects by default. Create a worktree and choose an ISX sandbox under **Run on**. Under **Agent**, choose **OpenCode**. If it’s missing, choose **Blank Terminal** and run `opencode` inside the sandbox.

| Orca project | Run on | ISX template | Includes |
| --- | --- | --- | --- |
| `workspace` | OpenCode | `tpl-opencode-orca` | Blank Git workspace |
| `workspace` | GitHub and Java | `tpl-java-orca` | GitHub CLI, JDK 25 and Maven 3 |
| `keycloak` | Keycloak development | `tpl-keycloak-opencode` | Java tools, Keycloak and [AI Skills](https://github.com/lhanusov/keycloak-ai-skills) |
| `keycloak-private` | Keycloak private | `tpl-keycloak-private-opencode` | Keycloak development plus `keycloak-private` |
| `workspace` | Keycloak coordinator | `tpl-keycloak-orca` | ISX MCP delegation to approved workers |

For a CLI session without a repository use `isx branch personal --from tpl-opencode`. Use `tpl-java-opencode` for Java. Reopen with `isx run personal`.

## IntelliJ IDEA

Install [JetBrains Gateway](https://www.jetbrains.com/remote-development/gateway/) on your laptop. Open the same remote files the agent edits.

- **ISX repository or worker** — press **F9 → Open repo in Gateway** on a running instance, or **F12 → g** in `isx shell`.
- **Orca worktree** — find the instance with `isx list` and run `~/.local/bin/keycloak-idea <orca-sandbox>`. If several worktrees exist, pass the absolute worktree path as the second argument.

Optional [indexing](https://github.com/Sanne/incus-spawn/blob/v0.6.4/docs/TOOLS.md#jetbrains-intellij-gateway) can run before opening a large checkout with `isx exec <sandbox> -- idea-warm-up <absolute-project-path>`.

## Try private triage

Choose **Automations → Keycloak private triage → Run now** or use the command printed by setup. This is the only bundled job. It starts paused and requires private access. Enable its weekday 09:00 schedule in Orca when ready. Keep the laptop awake and the coordinator running.

A fresh private worker compares the `core-protocols` triage count on the [Keycloak dashboard](https://www.keycloak.org/dashboard/bugs) with GitHub. Its report contains counts and private links to unassigned issues. Access failures leave the count unknown. The coordinator saves the report in Orca and under `~/.local/state/keycloak-ai-environment/reports/` inside its sandbox. It removes a successful, unchanged worker and retains failures for follow-up via `isx shell <sandbox> --task`.

## Customize

Run `./setup.sh --configure` to change accounts or providers. The release installer accepts the same flag. Press Enter to keep a saved choice. At the private account prompt, enter `-` to return to public-only setup. This leaves existing ISX accounts and workspaces intact. A normal rerun uses the saved settings.

For other changes, edit `~/.config/keycloak-ai-environment/` and rerun setup. Changed or retired jobs are paused. Rebuilds affect new sandboxes.

- `settings.yaml` selects accounts and providers. `models.yaml` sets model and effort by role.
- Copy a `workers/tpl-worker-*.yaml` file and change its name and parent.
- Copy [the scenario](scenarios/keycloak-private-triage.yaml) under `scenarios/` and change the name, worker, task and initial schedule. Set later schedules in Orca.

`report` requests a read-only check. `review` (default) keeps edits for a person. `draft-pr` requires an explicit `repository`. These are agent instructions. Enforce permissions with scoped accounts.

For contributors, run `./setup.sh --check` and `node --test` with jq, Mike Farah yq v4 and xmllint installed. Build the release asset with `scripts/package-release.sh HEAD > keycloak-ai-environment-install.sh`.
