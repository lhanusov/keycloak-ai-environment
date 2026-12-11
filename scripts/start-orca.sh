#!/usr/bin/env bash
# Start the coordinator in the local Orca workspace.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd -P)
export PATH="${KEYCLOAK_TEAM_BIN:+$KEYCLOAK_TEAM_BIN:}$HOME/.local/bin:$HOME/.opencode/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
if [[ -d $root/vendor ]]; then
  source "$root/scripts/install-bundled-tools.sh"
  use_bundled_node "$root/vendor" "$(uname -s)" "$(uname -m)"
fi

case "$(uname -s)" in
  Linux)
    orca=orca-ide
    if ! command -v "$orca" >/dev/null; then
      echo "In Orca, register the CLI in Settings → General → Orca CLI, then open Orca Team again." >&2
      image="$HOME/.local/share/keycloak-ai-environment/Orca.AppImage"
      if [[ -x "$image" ]]; then exec "$image"; fi
      exit 1
    fi ;;
  Darwin)
    orca="$HOME/Applications/Orca.app/Contents/Resources/bin/orca"
    if [[ ! -x "$orca" ]]; then orca=/Applications/Orca.app/Contents/Resources/bin/orca; fi
    if [[ ! -x "$orca" ]]; then orca=orca; fi
    if ! command -v "$orca" >/dev/null; then
      echo "Register Orca's CLI in Settings → General → Orca CLI and reopen Orca Team." >&2
      exit 1
    fi ;;
  *) echo "Orca Team supports Linux and macOS." >&2; exit 1 ;;
esac

cd "$root"
# The Orca CLI waits for a desktop window and reports a timeout on startup failure.
"$orca" open --json >/dev/null
prompt=$(node scripts/demands.mjs --prompt "$@")
if [[ -z "$prompt" ]]; then
  echo "No enabled demands."
  exit 0
fi
if [[ ! $(opencode2 --version 2>/dev/null) =~ ^(opencode[[:space:]]+)?v?2\. ]]; then
  echo "Orca Team requires OpenCode 2. Run ./setup.sh in $root, then reopen Orca Team." >&2
  exit 1
fi
workspace="path:$root"
if ! "$orca" worktree show --worktree "$workspace" --json >/dev/null 2>&1; then
  kind=folder
  if [[ -e .git ]]; then kind=git; fi
  "$orca" repo add --path "$root" --kind "$kind" --json >/dev/null
fi
exec "$orca" agent launch --agent opencode2 --worktree "$workspace" --focus --prompt "$prompt"
