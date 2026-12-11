# Keycloak AI Environment

Open **Orca Team** on your laptop to start the tasks you have enabled in [demands.json](demands.json). An OpenCode coordinator in Orca asks isx to start a separate Linux sandbox for each task. Each worker uses the model, repository directory, and instructions specified for that task. Results appear in the coordinator's conversation.

The first example has one read-only job. It looks for a documented test command in the Keycloak checkout. A second example shows how to assign a change review to a different model.

## Set up your laptop

Download **one ZIP for your laptop** from [GitHub Releases](https://github.com/lhanusov/keycloak-ai-environment/releases). Choose `keycloak-ai-environment-linux-x64.zip` for an Intel or AMD Linux desktop, `keycloak-ai-environment-linux-arm64.zip` for ARM Linux, or `keycloak-ai-environment-macos-arm64.zip` for an Apple Silicon Mac. Each contains Orca Desktop 1.4.305 and its CLI, OpenCode 2.5.1, isx 0.6.4, Node.js 22.24.0, and the Keycloak task and sandbox templates.

Extract the ZIP into your home directory and keep the resulting `keycloak-ai-environment` folder there. The **Orca Team** shortcut uses that folder. The release includes a SHA-256 checksum for each ZIP, and `vendor/SOURCES.tsv` lists its upstream downloads.

If you installed an earlier release, keep a copy of your edited `demands.json` and any customized templates before extracting the new ZIP. Restore them in the same installation folder before rerunning setup.

Use a Linux desktop (x86_64 or arm64), or macOS 15 or later on Apple Silicon. Have Git, Bash, and curl available. From a terminal on the laptop, run:

```sh
cd "$HOME/keycloak-ai-environment"
./setup.sh
export PATH="$HOME/.local/bin:$HOME/.opencode/bin:$PATH"
```

**Run setup as your regular user.** On a fresh Linux host, isx can ask for `sudo` to install and configure Incus, networking, and system services. On a managed laptop, install the isx CLI first and use `isx init --plan` to preview the changes. `isx init --no-sudo` writes the privileged steps to a script for your administrator. After those steps are complete, rerun setup. Daily launches use your regular account. [isx host setup](https://isx.run/docs/agent-install)

Setup selects the host tools for your laptop from the ZIP. It still needs network access to prepare the sandbox infrastructure, fetch Keycloak and its skills, and build worker images. Model requests use the provider account you configure. If you're using the bundled Linux AppImage for the first time, open it once and register its included CLI in **Settings → General → Orca CLI**. The terminal command is `orca-ide` on Linux and `orca` on macOS.

| Workers | Setup command | Template to use in `demands.json` |
| --- | --- | --- |
| OpenAI (default) | `./setup.sh` | `tpl-keycloak-opencode` |
| Anthropic | `./setup.sh --provider anthropic` | `tpl-keycloak-opencode` |
| OpenAI and Anthropic | `./setup.sh --provider both` | `tpl-keycloak-opencode` |
| IBM Bob | `./setup.sh --provider bob` | `tpl-keycloak-opencode-bob` |

During setup, configure the selected provider and the GitHub account used by `gh`, then approve the selected worker templates in isx. The upstream isx approval wizard also registers its connection with Claude Code if installed. For the coordinator, open `opencode2` on your laptop, run `/connect` to sign in, and use `/models` to select its model. Set each enabled demand to a model its worker account can access. The example starts with OpenAI. [OpenCode providers](https://opencode.ai/docs/providers/) · [isx delegation](https://isx.run/docs/mcp)

To add IBM Bob alongside other providers, append `--with-bob` to their setup command. The Bob worker uses a community OpenCode plugin and requires an IBM Bob account and license consent in isx. Set the demand's template to `tpl-keycloak-opencode-bob` and its model to `ibm-bob/premium` or another model your account supports. [Bob provider](https://github.com/gcoadour/opencode-ibm-bob) · [isx Bob configuration](https://isx.run/docs/agents#bob-shell)

## Start and follow work

1. Edit [demands.json](demands.json). Enable the jobs you want to run and set their model IDs. To inspect the configuration without starting work or contacting a model, run `./setup.sh --check`.
2. Open **Orca Team** from the Linux application menu, double-click `~/Applications/Orca Team.command` on macOS, or run `./scripts/start-orca.sh` from the installed folder. The launcher opens Orca and gives the enabled tasks to the local coordinator. Opening the standard Orca app starts its usual interface.
3. Read the sandbox name, task ID, and outcome in the coordinator's conversation. Use `isx list` on the laptop to see the instances and `isx shell <instance-name>` to inspect a worker. After saving any work you want to keep, use `isx destroy <instance-name>` to reclaim its disk space.

A demand has a unique `id`, a `template`, a `model` in `provider/model` form, and an `instruction`. Set `cwd` to a directory **inside the worker**. You can ask for an installed skill by name, such as `review-pr`, or give a plain-language task. To use another project's skills, include its checkout in the worker template, place the skills in that project's `.agents/skills/`, and set the demand's `cwd` to its checkout. [Keycloak AI Skills](https://github.com/lhanusov/keycloak-ai-skills) · [isx agent skills](https://isx.run/docs/agents#agent-skills)

The coordinator submits a stable key for each demand. isx can return the original task when you reopen Orca Team, for as long as isx retains that task and instance. Increment `revision` to rerun an unchanged job. Changing its instructions, model, or template also changes its key. After you remove the instance, opening the launcher can run that demand again. Disable completed jobs you no longer want to start. [isx retry behavior](https://isx.run/docs/mcp-protocol)

## Check the installation

- **Offline:** run `./setup.sh --check` in the extracted folder, including before installation. Developers can run the full test suite with `node --test` in a source checkout.
- **Host connection:** in a new OpenCode session in Orca, ask it to use isx `list_templates`. Look for the worker template you selected.
- **End to end:** enable only the first example, open Orca Team and check that the coordinator returns a task ID and a test command with a source file. This check launches a worker and uses the configured models.

For an interactive Keycloak worktree with its own sandbox, the bundle also includes the upstream isx recipe and a ready-to-use `orca.yaml`. In this mode Orca creates the sandbox with the workspace and can suspend, resume, or remove it. [Set up an Orca-managed workspace](examples/orca/README.md) · [Upstream recipe](https://github.com/Sanne/incus-spawn/blob/v0.6.4/docs/guides/orca.md)

See the [release notes](CHANGELOG.md) for version history.
