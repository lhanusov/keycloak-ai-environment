# Release notes

## 0.1.0

Initial release of the local Orca, OpenCode, and isx workflow.

- Set up a laptop with a reusable Keycloak worker template and an **Orca Team** launcher.
- Assign each startup task its own sandbox, OpenCode model, working directory, and instructions in `demands.json`.
- Select OpenAI, Anthropic, or both for the standard worker. Run IBM Bob on its own or alongside them using its community OpenCode provider.
- Use the Keycloak skill collection or plain-language tasks. The included examples cover finding a test command and drafting a review.
- Check the task configuration offline and inspect each worker's result from the host coordinator.
- `v0.1.0-rc.1` introduced a downloadable configuration ZIP. Orca opens the extracted directory as a folder workspace.
- `v0.1.0-rc.2` provides a complete bundle for each supported laptop platform. Each ZIP includes Orca Desktop and its CLI, OpenCode 2, isx, Node.js, and the upstream isx recipe with a Keycloak worktree example. Maintainers can also build a single universal ZIP with `scripts/package-release.sh v0.1.0-rc.2 > keycloak-ai-environment.zip`.

This version reads an explicit task list at startup. The included review operates on revisions in the worker's checkout. GitHub PR discovery and a recurring schedule are separate workflows.
