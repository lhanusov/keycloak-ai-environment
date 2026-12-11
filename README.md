# Keycloak AI Environment

Run a Keycloak task from Orca on your laptop. OpenCode runs in an isx coordinator sandbox, delegates to one fresh worker sandbox, and returns its report to the Orca session. Both use OpenAI `gpt-6-luna` with reasoning effort `none`. The script does the filtering, so the agents only need to call tools and relay their results. The worker has the Keycloak checkout, GitHub CLI, and Keycloak AI Skills. [GPT-6 Luna](https://developers.openai.com/api/docs/models/gpt-6-luna) · [Keycloak AI Skills](https://github.com/lhanusov/keycloak-ai-skills)

The first task answers **which private core-protocols triage issues have no assignee?** It reads the **CVEs per team - Private → core-protocols → Triage** cell and checks the matching issues in GitHub. The report contains the dashboard count, the live count, and links to the unassigned issues. A private repository access error fails the check. [Keycloak bugs dashboard](https://www.keycloak.org/dashboard/bugs)

## Install

Download **keycloak-ai-environment-install.sh** and **SHA256SUMS** from [GitHub Releases](https://github.com/lhanusov/keycloak-ai-environment/releases). Check the download with `sha256sum -c SHA256SUMS` on Linux or `shasum -a 256 -c SHA256SUMS` on macOS. Run the installer as the developer who will use Orca.

```sh
bash keycloak-ai-environment-install.sh
```

Use a Linux x86_64 or ARM64 desktop, or an Apple Silicon Mac running macOS 15 or later. Have Bash, Git, curl, base64 and unzip available. The installer downloads missing host tools with verified checksums, installs the upstream Orca recipe, and builds the isx templates. OpenCode is installed in the sandboxes. The installer prints the **release directory** for the commands below. To check the downloaded files offline, pass `--check`.

On first use, isx may request `sudo` on Linux for Incus, networking, and services. Configure the OpenAI account and a GitHub account with **Issues: read** access to `keycloak/keycloak-private` when prompted. In the isx MCP setup, approve the worker template `tpl-keycloak-opencode`. [isx setup](https://github.com/Sanne/incus-spawn/blob/v0.6.4/docs/AGENT-INSTALL.md) · [isx coordinator permissions](https://github.com/Sanne/incus-spawn/blob/v0.6.4/docs/MCP.md#a-coordinator-in-an-instance)

## Connect Orca once

1. Open Orca Desktop. On Linux, setup prints the AppImage location if it downloaded one. Register the Orca CLI under **Settings → General → Orca CLI**. Use `orca-ide` on Linux or `orca` on macOS. Ensure the desktop app's PATH contains the installed `isx`, `isx-orca-recipe`, and `jq`.
2. Enable **Settings → Experimental → Cloud VM**. In `~/.config/incus-spawn/config.yaml`, merge the following permission into your existing configuration. Orca uses it to clean up the sandboxes its own recipe creates.

   ```yaml
   drivers:
     orca:
       destroy: true
   ```

3. Add the Keycloak checkout printed by setup (normally `~/.local/share/keycloak-ai-environment/keycloak`) to Orca. Create a worktree with **Run on → Keycloak in isx** and wait for it to connect. [Upstream Orca recipe](https://github.com/Sanne/incus-spawn/blob/v0.6.4/docs/guides/orca.md)
4. In a terminal, list the environments, then the worktrees on the coordinator. From the **release directory** printed by setup, register the automation with the corresponding selectors. Use an IANA timezone if you want 09:00 to follow your local time.

   ```sh
   orca-ide environment list
   orca-ide worktree list --environment '<coordinator environment>'
   ./scripts/setup-orca.sh '<coordinator environment>' 'id:<workspace ID>' Europe/Prague
   ```

## Run the smoke test

Open **Automations → Keycloak worker smoke test → Run now**. Select the coordinator host if filtering by host. Open the run's OpenCode session for the worker's sandbox name, counts, and private issue links. A successful run can have zero unassigned issues. Results stay in that session.

The job starts paused. Enable it in **Automations** for weekday runs at 09:00. The laptop and the coordinator's Orca server must be awake for on-time execution. A manual run starts a fresh worker and uses the current GitHub assignments. [Orca automations](https://github.com/stablyai/orca/blob/v1.4.305/docs/site/content/docs/cli/automations.mdx)

## Change the configuration

- Edit the saved automation prompt in Orca to change the task. The [coordinator prompt](prompts/coordinator.txt) supplies its initial instructions.
- The worker's `provider`, `model`, and `effort` are in [its isx template](templates/tpl-keycloak-opencode.yaml). The coordinator inherits them. The shared Keycloak checkout and skills are configured in [the base template](templates/tpl-keycloak-base.yaml).
- To run the metadata check directly inside the worker, execute `bash "$HOME/.local/bin/keycloak-private-triage"`. It reads assignments and outputs JSON.

From a source checkout, run `node --test` for the test suite and `./setup.sh --check` for the offline installation check. To build a release asset, run `scripts/package-release.sh <tag-or-commit> > keycloak-ai-environment-install.sh`. [Release notes](CHANGELOG.md)
