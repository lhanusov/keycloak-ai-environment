#!/usr/bin/env bash
# Install a user-local shortcut pointing at this checkout.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd -P)
start="$root/scripts/start-orca.sh"
# Desktop launches may not see a shell-managed Node installation.
node_bin=$(type -P node) || { echo "Node.js must be on PATH during setup." >&2; exit 1; }
node_dir=$(cd "$(dirname "$node_bin")" && pwd -P)

case "$(uname -s)" in
  Linux)
    shortcut="${XDG_DATA_HOME:-$HOME/.local/share}/applications/keycloak-ai-environment.desktop"
    # The freedesktop Exec field has argument quoting, then key-file escaping.
    # Percent signs are literal only when doubled.
    entry=$(node - "$node_dir" "$start" <<'JS'
const quote = (arg) => {
  if (/[\r\n]/.test(arg)) throw new Error('A desktop shortcut path cannot contain a newline')
  const escaped = arg.replace(/["$`\\]/g, '\\$&').replace(/\\/g, '\\\\').replace(/%/g, '%%')
  return '"' + escaped + '"'
}
const [, , nodeDir, start] = process.argv
console.log('[Desktop Entry]\nType=Application\nName=Orca Team')
console.log('Exec=/usr/bin/env ' + quote('KEYCLOAK_TEAM_BIN=' + nodeDir) + ' ' + quote(start))
console.log('Terminal=true\nCategories=Development;')
JS
)
    ;;
  Darwin)
    shortcut="$HOME/Applications/Orca Team.command"
    entry=$(printf '#!/bin/bash\nexport KEYCLOAK_TEAM_BIN=%q\nexec %q' "$node_dir" "$start")
    ;;
  *) echo "Orca Team supports Linux and macOS." >&2; exit 1 ;;
esac

mkdir -p "$(dirname "$shortcut")"
if [[ -e "$shortcut" || -L "$shortcut" ]]; then
  if [[ -L "$shortcut" || ! -f "$shortcut" || $(< "$shortcut") != "$entry" ]]; then
    echo "Shortcut already exists with different contents: $shortcut" >&2
    echo "Move it aside or use $start directly." >&2
    exit 1
  fi
else
  (set -C; printf '%s\n' "$entry" > "$shortcut")
fi
chmod u+x "$shortcut"
printf 'Orca Team shortcut: %s\n' "$shortcut"
