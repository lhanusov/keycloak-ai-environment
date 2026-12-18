import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'

const root = fileURLToPath(new URL('../', import.meta.url))
const config = '.config/keycloak-ai-environment'
const images = '.config/incus-spawn/images'

function fixture(t) {
  const home = mkdtempSync(join(tmpdir(), 'Keycloak setup '))
  t.after(() => rmSync(home, { recursive: true, force: true }))
  const bin = join(home, '.local/bin')
  mkdirSync(bin, { recursive: true })
  const write = (path, data) => writeFileSync(join(home, path), data, { mode: 0o755 })
  const read = path => readFileSync(join(home, path), 'utf8')
  const stub = (name, body) => write('.local/bin/' + name, '#!/bin/bash\nset -eu\n' + body + '\n')
  function run(script, input = '', extra = {}) {
    const env = { HOME: home, PATH: bin + ':/usr/bin:/bin', GIT_CONFIG_NOSYSTEM: '1', ...extra }
    return spawnSync('bash', ['-ec', script], { cwd: root, env, input, encoding: 'utf8', timeout: 15000 })
  }
  return { home, read, write, stub, run }
}

function laptop(t) {
  const f = fixture(t)
  const dir = '.config/incus-spawn'
  f.stub('uname', 'if [[ $1 == -s ]]; then echo Linux; else echo x86_64; fi')
  f.stub('id', 'echo incus-admin')
  f.stub('curl', 'exit 55')
  f.stub('herdr', `echo "$*" >> "$HOME/herdr-calls"
    case "$*" in
      'plugin list --plugin dnzzl.automations --json')
        if [[ -f $HOME/plugin.json ]]; then cat "$HOME/plugin.json"
        else echo '{"result":{"plugins":[]}}'; fi;;
      'plugin install DnzzL/herdr-automations --ref v0.15.0 --yes')
        echo '{"result":{"plugins":[{"plugin_id":"dnzzl.automations","enabled":true,"source":{"kind":"github","owner":"DnzzL","repo":"herdr-automations"}}]}}' > "$HOME/plugin.json";;
      'plugin config-dir dnzzl.automations') echo "$HOME/.config/herdr/plugins/config/dnzzl.automations";;
      *) exit 2;;
    esac`)
  f.stub('systemctl', 'echo "$*" >> "$HOME/systemctl-calls"')
  f.stub('isx', `
    dir="$HOME/.config/incus-spawn"
    echo "$*" >> "$HOME/calls"
    case "$1 \${2:-}" in
      'init ') mkdir -p "$dir/images"; touch "$dir/.init-complete";;
      'account list') jq -n '[{namespace:"github",account:"public",default:true},
          {namespace:"github",account:"restricted"},
          {namespace:"openai",account:"default",default:true,description:($ENV.OPENAI_DESCRIPTION // "API key")},
          {namespace:"claude",account:"default",default:true,description:($ENV.CLAUDE_DESCRIPTION // "API key")}]';;
      'tools validate') test -s "$3";;
      'tools show') :;;
      'templates validate') echo '{"valid":true}';;
      'validate '*) echo '{"valid":true}';;
      'tools new'|'templates new')
        folder=tools
        if [[ $1 == templates ]]; then folder=images; fi
        shift 2
        if [[ $1 == --replace ]]; then shift; fi
        [[ $1 == --from ]]
        cp "$2" "$dir/$folder/$3.yaml";;
      'templates list') jq -n --arg built "$(cat "$HOME/built" 2>/dev/null || true)" --args '
        $ARGS.positional | map(select(endswith(".yaml")) | split("/")[-1] | rtrimstr(".yaml") |
          {name:., built:($built=="yes"), definition_changed:false,
           parent_rebuilt:false, version_outdated:false})' "$dir/images/"*.yaml;;
      'build '*) if [[ -z \${DECLINE:-} ]]; then echo yes > "$HOME/built"; fi;;
      *) exit 24;;
    esac`)
  return {
    ...f,
    dir,
    setup(input = '', option = '', extra = {}) {
      return f.run('exec bash "$KEYCLOAK_INSTALLER" ' + option, input + '\n', {
        KEYCLOAK_INSTALLER: process.env.KEYCLOAK_INSTALLER || 'setup.sh',
        ...extra
      })
    }
  }
}

const normal = 'both\npublic'

test('installs Pi and IBM Bob profiles and registers the upstream Herdr plugin once', t => {
  const f = laptop(t)
  let result = f.setup(normal)
  assert.equal(result.status, 0, result.stderr)
  const minimal = f.read(f.dir + '/images/tpl-pi-minimal.yaml')
  assert.match(minimal, /default-action: pi/)
  assert.match(minimal, /"provider": "openai"/)
  assert.match(minimal, /"providers": "anthropic"/)
  assert.match(f.read(f.dir + '/images/tpl-pi-coordinator.yaml'), /gpt-6-luna/)
  assert.doesNotMatch(minimal, /pi-routing|host-resources/)
  assert.match(f.read(f.dir + '/tools/pi-environment.yaml'), /herdr integration install pi/)
  assert.match(f.read(f.dir + '/tools/pi-environment.yaml'), /pi install npm:pi-auto-model@0\.10\.0/)
  assert.match(f.read(f.dir + '/tools/pi-environment.yaml'), /\.pi\/agent\/AGENTS\.md/)
  assert.match(f.read(f.dir + '/tools/bob-environment.yaml'), /name: bob-environment/)
  assert.match(f.read(f.dir + '/tools/bob-environment.yaml'), /\.bob\/rules\/global\.md/)
  assert.match(f.read(f.dir + '/images/tpl-bob-minimal.yaml'), /default-action: bob/)
  assert.match(f.read(f.dir + '/images/tpl-bob-dev.yaml'), /agent-cli-tools/)
  assert.match(f.read(f.dir + '/images/tpl-bob-dev.yaml'), /obra\/superpowers/)
  assert.match(f.read(f.dir + '/images/tpl-pi-keycloak.yaml'), /keycloak\.git/)
  assert.match(f.read(f.dir + '/images/tpl-pi-keycloak-private.yaml'), /keycloak-private\.git/)
  assert.match(f.read(f.dir + '/images/tpl-bob-keycloak.yaml'), /keycloak\.git/)
  assert.match(f.read(f.dir + '/images/tpl-bob-keycloak-private.yaml'), /keycloak-private\.git/)
  assert.match(f.read(f.dir + '/images/tpl-pi-dev.yaml'), /agent-cli-tools/)
  assert.match(f.read(f.dir + '/images/tpl-pi-dev.yaml'), /obra\/superpowers/)
  assert.match(f.read(f.dir + '/images/tpl-pi-coordinator.yaml'), /tpl-worker-pi-keycloak-private/)
  assert.doesNotMatch(f.read(f.dir + '/images/tpl-pi-coordinator.yaml'), /tpl-worker-bob-keycloak/)
  assert.match(f.read(f.dir + '/images/tpl-bob-coordinator.yaml'), /tpl-worker-bob-keycloak/)
  assert.match(f.read(f.dir + '/images/tpl-bob-coordinator.yaml'), /tpl-worker-bob-keycloak-private/)
  assert.doesNotMatch(f.read(f.dir + '/images/tpl-bob-coordinator.yaml'), /tpl-worker-pi-keycloak"|tpl-worker-pi-keycloak\n/)
  const before = f.read('calls').match(/^build /gm).length
  result = f.setup()
  assert.equal(result.status, 0, result.stderr)
  assert.equal(f.read('calls').match(/^build /gm).length, before)
  f.write('.config/keycloak-ai-environment/herdr/workers/tpl-worker-example.yaml',
    'name: tpl-worker-example\nparent: tpl-pi-dev\n')
  result = f.setup()
  assert.equal(result.status, 0, result.stderr)
  assert.match(f.read(f.dir + '/images/tpl-pi-coordinator.yaml'), /tpl-worker-example/)
  const installs = f.read('herdr-calls').match(/^plugin install /gm)
  assert.equal(installs.length, 1)
  assert.match(f.read('herdr-calls'), /plugin install DnzzL\/herdr-automations --ref v0\.15\.0 --yes/)
  assert.ok(!existsSync(join(f.home, '.local/bin/keycloak-herdr-automations')))
  assert.ok(!existsSync(join(f.home, '.config/systemd/user/keycloak-ai-triage.service')))

})

test('uses native Pi Anthropic settings with the existing Vertex AI Claude account', t => {
  const f = laptop(t)
  const accounts = { CLAUDE_DESCRIPTION: 'Vertex AI' }
  let result = f.setup(normal, '', accounts)
  assert.equal(result.status, 0, result.stderr)
  const minimal = images + '/tpl-pi-minimal.yaml'
  assert.match(f.read(minimal), /"provider": "openai"/)
  assert.match(f.read(minimal), /"providers": "anthropic"/)
  assert.doesNotMatch(f.read(minimal), /google-vertex|gemini/)
  result = f.setup('anthropic\n', '--configure', accounts)
  assert.equal(result.status, 0, result.stderr)
  assert.match(f.read(minimal), /"provider": "anthropic"/)
  assert.match(f.read(minimal), /claude-sonnet-5-5/)
  assert.doesNotMatch(f.read('calls'), /^account add/m)
})

test('rejects ChatGPT login and preserves a conflicting template', t => {
  const f = laptop(t)
  assert.match(f.setup(normal, '', { OPENAI_DESCRIPTION: 'ChatGPT sign-in' }).stderr, /needs an OpenAI API key/)
  mkdirSync(join(f.home, f.dir, 'images'), { recursive: true })
  const conflict = f.dir + '/images/tpl-pi-keycloak.yaml'
  f.write(conflict, 'name: tpl-pi-keycloak\nparent: tpl-agent\n')
  const result = f.setup(normal)
  assert.equal(result.status, 0, result.stderr)
  assert.match(result.stdout, /using -herdr names/)
  assert.match(f.read(conflict), /parent: tpl-agent/)
  assert.match(f.read(f.dir + '/images/tpl-worker-pi-keycloak-herdr.yaml'), /parent: tpl-pi-keycloak-herdr/)
  assert.match(f.read(f.dir + '/images/tpl-pi-coordinator.yaml'), /tpl-worker-pi-keycloak-herdr/)
})

test('returns failure if ISX declines to build', t => {
  const f = laptop(t)
  const result = f.setup(normal, '', { DECLINE: '1' })
  assert.notEqual(result.status, 0)
  assert.match(result.stderr, /tpl-pi-minimal is missing or out of date/)
})

test('keeps private functionality unavailable with stock upstream tools', t => {
  const f = laptop(t)
  assert.match(f.setup('ibm-bob').stderr, /Stock ISX does not connect IBM Bob to Pi/)
  assert.match(f.setup('', '--triage coordinator w1').stderr, /requires upstream support/)
  assert.ok(!existsSync(join(f.home, 'herdr-calls')))
  assert.ok(!existsSync(join(f.home, config, 'herdr/automations')))
})

test('--herdr-layout installs the layout, starter jobs and Bob timer without touching ISX templates', t => {
  const f = laptop(t)
  const jobs = '.config/herdr/plugins/config/dnzzl.automations/automations.yaml'
  let result = f.setup('', '--herdr-layout')
  assert.equal(result.status, 0, result.stderr)
  assert.match(f.read('.config/herdr/project.sh'), /herdr-automations/)
  assert.match(f.read('.config/herdr/bob-scheduled.sh'), /bob run/)
  assert.match(f.read(jobs), /disabled: true/)
  assert.match(f.read('.config/systemd/user/bob-keycloak-summary.timer'), /OnCalendar=Mon\.\.Fri/)
  assert.match(f.read('systemctl-calls'), /--user daemon-reload/)
  assert.doesNotMatch(f.read('systemctl-calls'), /enable|start/)
  assert.match(f.read('herdr-calls'), /plugin install DnzzL\/herdr-automations --ref v0\.15\.0 --yes/)
  assert.ok(!existsSync(join(f.home, 'calls')))
  f.write(jobs, 'automations: []\n')
  result = f.setup('', '--herdr-layout')
  assert.equal(result.status, 0, result.stderr)
  assert.equal(f.read(jobs), 'automations: []\n')
})

test('preserves earlier private templates, pauses managed jobs, and leaves user jobs enabled', t => {
  const f = laptop(t)
  const legacy = 'name: tpl-pi-minimal\nparent: tpl-minimal\ntools: [pi, pi-routing]\n'
  const oldImages = '.local/state/keycloak-ai-environment/herdr/templates'
  const jobs = config + '/herdr/automations'
  const settings = config + '/herdr/settings.yaml'
  for (const dir of [images, oldImages, jobs]) mkdirSync(join(f.home, dir), { recursive: true })
  f.write(settings, 'engine: pi\nprovider: both\ngithub: public\nprivate_github: restricted\n')
  f.write(oldImages + '/tpl-pi-minimal.yaml', legacy)
  f.write(images + '/tpl-pi-minimal.yaml', legacy)
  const privateTemplate = 'name: tpl-keycloak-private\nparent: tpl-keycloak\naccounts: {github: restricted}\n'
  f.write(images + '/tpl-keycloak-private.yaml', privateTemplate)
  f.write(jobs + '/managed-jobs', 'keycloak-private-triage\n')
  f.write(jobs + '/automations.yaml',
    'automations:\n  - name: keycloak-private-triage\n    cron: 0 9 * * 1-5\n    disabled: false\n' +
    '  - name: keycloak-private\n    cron: 0 11 * * 1-5\n    disabled: false\n')
  let result = f.setup()
  assert.equal(result.status, 0, result.stderr)
  assert.match(f.read(jobs + '/automations.yaml'), /cron: 0 9 \* \* 1-5\n    disabled: true/)
  assert.match(f.read(jobs + '/automations.yaml'), /cron: 0 11 \* \* 1-5\n    disabled: false/)
  assert.equal(f.read(images + '/tpl-pi-minimal.yaml'), legacy)
  assert.equal(f.read(images + '/tpl-keycloak-private.yaml'), privateTemplate)
  assert.match(f.read(images + '/tpl-pi-coordinator-native.yaml'), /tpl-worker-pi-keycloak-native/)
  assert.match(f.read(images + '/tpl-pi-minimal-native.yaml'), /pi-environment/)
  assert.match(f.read(settings), /private_github: restricted/)
  result = f.setup()
  assert.equal(result.status, 0, result.stderr)
  assert.match(result.stdout, /tpl-pi-minimal-native/)
})

test('a bad download never reaches the install path', t => {
  const f = fixture(t)
  f.stub('curl', 'while [[ $1 != -o ]]; do shift; done; echo corrupt > "$2"')
  const result = f.run(`
    repo=$PWD
    have() { command -v "$1" >/dev/null; }
    fail() { echo "$*" >&2; exit 1; }
    source scripts/install-host-tools.sh
    install_asset linux-x64/herdr "$HOME/herdr"`)
  assert.notEqual(result.status, 0)
  assert.match(result.stderr, /checksum mismatch/)
  assert.ok(!existsSync(join(f.home, 'herdr')))
})
