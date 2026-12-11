# Release notes

## 0.1.0

Initial release of the local Orca, OpenCode, and isx workflow.

- Set up a laptop with a reusable Keycloak worker template and an **Orca Team** launcher.
- Assign each startup task its own sandbox, OpenCode model, working directory, and instructions in `demands.json`.
- Select OpenAI, Anthropic, or both for the standard worker. Run IBM Bob on its own or alongside them using its community OpenCode provider.
- Use the Keycloak skill collection or plain-language tasks. The included examples cover finding a test command and drafting a review.
- Check the task configuration offline and inspect each worker's result from the host coordinator.
- Download the runtime ZIP, extract it, and run `./setup.sh`. Orca opens the extracted directory as a folder workspace. The first downloadable release candidate is `v0.1.0-rc.1`.

This version reads an explicit task list at startup. The included review operates on revisions in the worker's checkout. GitHub PR discovery and a recurring schedule are separate workflows.
