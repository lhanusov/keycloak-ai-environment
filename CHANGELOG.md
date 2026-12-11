# Release notes

## v0.1.0-rc.3

- Install from one small shell artifact on Linux x86_64, Linux ARM64, or Apple Silicon macOS. Setup downloads missing host tools and the upstream Orca recipe.
- Run OpenCode in a coordinator sandbox and one isolated worker with OpenAI `gpt-6-luna` and reasoning effort `none`. isx MCP lets the coordinator launch the Keycloak worker template.
- Register a native Orca automation for manual runs or a weekday 09:00 schedule. Its read-only smoke test lists unassigned issues in the private core-protocols Triage cell on the Keycloak bugs dashboard.
- When upgrading from an earlier candidate, run the new installer and register the new automation in the coordinator workspace. The previous Orca Team shortcut and any custom demand files belong to the earlier installation.

## v0.1.0-rc.2

Offered full bundles per laptop platform, including host OpenCode, Node.js, Orca Desktop, isx and a startup launcher.

## v0.1.0-rc.1

Provided the initial downloadable configuration ZIP for local OpenCode workers.
