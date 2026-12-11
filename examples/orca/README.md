# Open a Keycloak workspace in Orca

Use this example when you want a Keycloak worktree with its own sandbox and an interactive OpenCode session in Orca. Orca can suspend and resume that sandbox with the workspace. For tasks that start automatically from `demands.json`, use the **Orca Team** launcher in the [bundle guide](../../README.md).

1. Run the bundle's `./setup.sh` with your chosen provider. The example inherits the standard OpenCode worker's Keycloak checkout, model access, and skills. For a Bob-only installation, change the child template's `parent` to `tpl-keycloak-opencode-bob`.
2. From the extracted bundle directory, import and build the child template.

   ```sh
   isx templates new tpl-keycloak-orca --from examples/orca/tpl-keycloak-orca.yaml
   isx build tpl-keycloak-orca
   ```

3. Put the bundled recipe on the Orca desktop app's `PATH`. Create this link once and keep the bundle in place.

   ```sh
   mkdir -p "$HOME/.local/bin"
   ln -s "$PWD/vendor/shared/isx-orca-recipe" "$HOME/.local/bin/isx-orca-recipe"
   ```

   Orca must also be able to run `isx`, `bash`, `jq`, and either `sha256sum` or `shasum`. On macOS the Dock may give Orca a different `PATH` from your shell.
4. To allow Orca to delete sandboxes it owns when you delete their workspaces, merge this setting into `~/.config/incus-spawn/config.yaml`. The recipe also uses this permission to clean up a failed create.

   ```yaml
   drivers:
     orca:
       destroy: true
   ```

5. Add the entry from [orca.yaml](orca.yaml) to `orca.yaml` in your **main Keycloak checkout on the laptop**. If that file is new, copy the example there. The upstream recipe requires a Git worktree. In Orca, enable **Settings → Experimental → Cloud VM**.
6. From the main Keycloak checkout, run `orca-ide vm recipe doctor keycloak-isx --repo-path "$PWD" --json` on Linux, or `orca vm recipe doctor keycloak-isx --repo-path "$PWD" --json` on macOS. This validates the recipe without creating a sandbox. Warnings about commands on `PATH` are expected. When creating a worktree in Orca, select **Keycloak in isx** under **Run on**, then start OpenCode in the workspace.

Deleting the workspace destroys its sandbox. Save any changes you want to keep before deleting it. [Upstream isx Orca guide](https://github.com/Sanne/incus-spawn/blob/v0.6.4/docs/guides/orca.md)
