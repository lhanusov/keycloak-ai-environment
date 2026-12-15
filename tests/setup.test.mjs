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
  f.stub('herdr', `[[ $* == '--machine coordinator workspace list' ]] || exit 2
    echo '{"result":{"workspaces":[{"workspace_id":"w1"}]}}'`)
  f.stub('systemctl', 'echo "$*" >> "$HOME/systemctl"')
  f.stub('podman', `echo "$*" >> "$HOME/podman"
    [[ $* != 'container exists keycloak-ai-bifrost' ]]`)
  f.stub('herdr-automations', 'echo "$*" >> "$HOME/automations-calls"')
  f.stub('isx', `
    dir="$HOME/.config/incus-spawn"
    echo "$*" >> "$HOME/calls"
    case "$1 \${2:-}" in
      'init ') mkdir -p "$dir/images"; touch "$dir/.init-complete";;
      'account list') jq -n '[{namespace:"github",account:"public",default:true},
          {namespace:"github",account:"restricted"},{namespace:"bob",account:"default",default:true}]';;
      'tools validate') test -s "$3";;
      'tools show') :;;
      'templates validate') echo '{"valid":true}';;
      'validate '*) echo '{"valid":true}';;
      'list --format=json')
        echo '[{"name":"coordinator","parent":"tpl-coordinator","status":"running","mcp_client":true}]';;
      'exec coordinator') echo 'opencode v2.5.1';;
      'mcp ')
        agents='[{"agent":"opencode"}]'
        while IFS= read -r line; do
          case "$(jq -r '.id' <<< "$line")" in
            1) echo '{"jsonrpc":"2.0","id":1,"result":{"serverInfo":{"name":"isx"}}}';;
            2) jq -e '.method == "tools/call" and .params.name == "list_templates"' <<< "$line" >/dev/null
               jq -cn --argjson agents "\${DELEGATE_AGENTS:-$agents}" '
                 {jsonrpc:"2.0",id:2,result:{structuredContent:{templates:[
                   {template:"tpl-worker-keycloak-private",built:true,tools:["opencode2"],delegate_agents:$agents}
                 ]}}}' ;;
          esac
        done;;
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

const normal = 'both\nhttps://bifrost.isx.internal/v1\npublic\n-'

test('installs public profiles and adds private access only when selected', t => {
  const f = laptop(t)
  let result = f.setup(normal)
  assert.equal(result.status, 0, result.stderr)
  assert.match(f.read(f.dir + '/images/tpl-opencode2-minimal.yaml'), /opencode2-bifrost/)
  assert.match(f.read(f.dir + '/images/tpl-opencode2-minimal.yaml'), /strategy: set-if-unset/)
  assert.match(f.read(f.dir + '/tools/opencode2-bifrost.yaml'), /X-Isx-Instance-Secret/)
  assert.match(f.read(f.dir + '/images/tpl-coordinator.yaml'), /bifrost\/openai\/gpt-6-luna/)
  assert.match(f.read(f.dir + '/images/tpl-coordinator.yaml'), /strategy: set$/m)
  assert.doesNotMatch(f.read(f.dir + '/images/tpl-coordinator.yaml'), /keycloak-private/)
  const before = f.read('calls').match(/^build /gm).length
  result = f.setup()
  assert.equal(result.status, 0, result.stderr)
  assert.equal(f.read('calls').match(/^build /gm).length, before)
  f.write('.config/keycloak-ai-environment/herdr/workers/tpl-worker-example.yaml',
    'name: tpl-worker-example\nparent: tpl-opencode2-dev\n')
  result = f.setup()
  assert.equal(result.status, 0, result.stderr)
  assert.match(f.read(f.dir + '/images/tpl-coordinator.yaml'), /tpl-worker-example/)
  result = f.setup('\n\n\nrestricted', '--configure')
  assert.equal(result.status, 0, result.stderr)
  assert.match(f.read(f.dir + '/images/tpl-keycloak-private.yaml'), /github: restricted/)
  assert.match(f.read(f.dir + '/images/tpl-coordinator.yaml'), /tpl-worker-keycloak-private/)
  result = f.setup('\n\n\n-', '--configure')
  assert.equal(result.status, 0, result.stderr)
  assert.doesNotMatch(f.read(f.dir + '/images/tpl-coordinator.yaml'), /keycloak-private/)
  assert.ok(existsSync(join(f.home, f.dir, 'images/tpl-keycloak-private.yaml')))
})

test('rejects an endpoint outside the ISX route namespace and preserves a conflicting template', t => {
  const f = laptop(t)
  assert.match(f.setup(normal.replace('bifrost.isx.internal','localhost')).stderr, /inference-only ISX/)
  mkdirSync(join(f.home, f.dir, 'images'), { recursive: true })
  const conflict = f.dir + '/images/tpl-keycloak.yaml'
  f.write(conflict, 'name: tpl-keycloak\nparent: tpl-agent\n')
  const result = f.setup(normal)
  assert.equal(result.status, 0, result.stderr)
  assert.match(result.stdout, /using -herdr names/)
  assert.match(f.read(conflict), /parent: tpl-agent/)
  assert.match(f.read(f.dir + '/images/tpl-worker-keycloak-herdr.yaml'), /parent: tpl-keycloak-herdr/)
  assert.match(f.read(f.dir + '/images/tpl-coordinator.yaml'), /tpl-worker-keycloak-herdr/)
})

test('returns failure if ISX declines to build', t => {
  const f = laptop(t)
  const result = f.setup(normal, '', { DECLINE: '1' })
  assert.notEqual(result.status, 0)
  assert.match(result.stderr, /tpl-opencode2-minimal is missing or out of date/)
})

test('configures the isolated Bifrost service and keeps triage bound to the coordinator', t => {
  const f = laptop(t)
  const result = f.setup('openai\n\npublic\nrestricted')
  assert.equal(result.status, 0, result.stderr)
  assert.match(f.read('podman'), /127.0.0.1:18080:8080/)
  const route = f.read(f.dir + '/config.yaml')
  assert.match(route, /keycloak-bifrost\.isx\.internal:/)
  assert.match(route, /target: 127\.0\.0\.1:18081/)
  assert.match(route, /tpl-worker-keycloak-private/)
  const triage = f.setup('', '--triage coordinator w1')
  assert.equal(triage.status, 0, triage.stderr)
  assert.match(f.read('calls'), /^mcp$/m)
  assert.match(f.read('.local/share/keycloak-ai-environment/herdr/coordinator-herdr'), /--machine "coordinator"/)
  const job = f.read('.config/keycloak-ai-environment/herdr/automations/automations.yaml')
  assert.match(job, /workspace_id: w1/)
  assert.match(job, /disabled: true/)
  assert.match(f.read('systemctl'), /enable --now keycloak-ai-triage.service/)
  const cleared = f.setup('\n\n\n-', '--configure')
  assert.equal(cleared.status, 0, cleared.stderr)
  assert.match(f.read('automations-calls'), /pause keycloak-private-triage/)
  assert.doesNotMatch(f.read(f.dir + '/config.yaml'), /tpl-worker-keycloak-private/)
})

test('blocks triage installation when the ISX release lacks OpenCode 2 delegation', t => {
  const f = laptop(t)
  const setup = f.setup('ibm-bob\npublic\nrestricted')
  assert.equal(setup.status, 0, setup.stderr)
  assert.match(setup.stdout, /Stock ISX 0\.6\.4 lacks this support/)
  const triage = f.setup('', '--triage coordinator w1', { DELEGATE_AGENTS: '[]' })
  assert.notEqual(triage.status, 0)
  assert.match(triage.stderr, /ISX MCP does not advertise a ready OpenCode 2 private worker/)
  assert.match(f.read('calls'), /^mcp$/m)
  assert.ok(!existsSync(join(f.home, config, 'herdr/automations')))
  assert.ok(!existsSync(join(f.home, '.local/bin/keycloak-herdr-automations')))
  assert.ok(!existsSync(join(f.home, 'systemctl')))
})

test('configures IBM Bob without a Bifrost route', t => {
  const f = laptop(t)
  const result = f.setup('ibm-bob\npublic\n-')
  assert.equal(result.status, 0, result.stderr)
  const minimal = f.read(f.dir + '/images/tpl-opencode2-minimal.yaml')
  assert.match(minimal, /opencode2-ibm-bob/)
  assert.match(minimal, /ibm-bob\/premium/)
  assert.doesNotMatch(minimal, /bifrost/)
  assert.ok(!existsSync(join(f.home, 'podman')))
})

test('uses managed yq and refreshes the triage provider without changing job settings', t => {
  const f = laptop(t)
  const managed = '.local/share/keycloak-ai-environment'
  const yq = f.run('command -v yq').stdout.trim()
  mkdirSync(join(f.home, managed), { recursive: true })
  f.write(managed + '/yq', `#!/bin/bash\nexec ${JSON.stringify(yq)} "$@"\n`)
  f.stub('yq', 'echo incompatible yq >&2; exit 1')
  let result = f.setup('openai\nhttps://bifrost.isx.internal/v1\npublic\nrestricted')
  assert.equal(result.status, 0, result.stderr)
  result = f.setup('', '--check')
  assert.equal(result.status, 0, result.stderr)
  result = f.setup('', '--triage coordinator w1')
  assert.equal(result.status, 0, result.stderr)
  const job = config + '/herdr/automations/automations.yaml'
  const previous = f.read(job)
  assert.match(previous, /model: bifrost\/openai\/gpt-6-luna/)
  f.write(job, previous.replace('0 9 * * 1-5', '15 10 * * 1-5') +
    '  - name: my-job\n    cron: 0 12 * * 1-5\n    disabled: false\n')
  result = f.setup('ibm-bob\n\n', '--configure')
  assert.equal(result.status, 0, result.stderr)
  assert.match(f.read('automations-calls'), /pause keycloak-private-triage/)
  result = f.setup('', '--triage coordinator w1')
  assert.equal(result.status, 0, result.stderr)
  const refreshed = f.read(job)
  assert.match(refreshed, /    model: ibm-bob\/premium/)
  assert.match(refreshed, /"model":"ibm-bob\/premium"/)
  assert.doesNotMatch(refreshed, /bifrost\/openai/)
  assert.match(refreshed, /cron: 15 10 \* \* 1-5/)
  assert.match(refreshed, /disabled: true/)
  assert.match(refreshed, /name: my-job\n    cron: 0 12 \* \* 1-5\n    disabled: false/)
  f.write(job, refreshed.replace('disabled: true', 'disabled: false'))
  result = f.setup('', '--triage coordinator w1')
  assert.equal(result.status, 0, result.stderr)
  assert.doesNotMatch(f.read(job), /disabled: true/)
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

test('triage checks all pages, excludes PRs and fails closed on bad data or access', t => {
  const f = fixture(t)
  const repo = 'https://github.com/keycloak/keycloak-private'
  const filters = 'is%3Aopen++label%3Ateam%2Fcore-protocols+is%3Aissue+label%3Astatus%2Ftriage'
  const table = scope => `<div><div>CVEs per team - ${scope}</div><div><table>
    <tr><th>Team</th><th>Overdue</th><th>Triage</th></tr><tr><td>core-protocols</td>
    <td>7</td><td><a href="${repo}/issues?q=${filters}">4</a></td></tr></table></div></div>`
  f.stub('curl', '[[ $* == *www.keycloak.org/dashboard/bugs ]]; cat "$HOME/dashboard"')
  f.stub('gh', `[[ $* == *"--method GET repos/keycloak/keycloak-private/issues"*"state=open"*"labels=status/triage,team/core-protocols"*"--paginate"* ]]
    cat "$HOME/pages"; exit "\${DENIED:-0}"`)
  f.write('dashboard', table('Public') + table('Private'))
  const item = { number: 42, html_url: repo + '/issues/42', assignees: [], body: 'sensitive' }
  const run = extra => f.run("set -o pipefail; yq -r '.files[0].content' config/keycloak-private-triage.yaml | bash", '', extra)
  f.write('pages', [JSON.stringify([{ assignees: [{}] }, { ...item, pull_request: {} }]), JSON.stringify([item])].join('\n'))
  assert.deepEqual(JSON.parse(run().stdout), { dashboard_triage: 4, live_triage: 2, unassigned: [{ number: 42, url: item.html_url }] })
  const denied = run({ DENIED: '1' })
  assert.notEqual(denied.status, 0)
  assert.equal(denied.stdout, '')
  f.write('pages', '[]')
  assert.equal(JSON.parse(run().stdout).live_triage, 0)
  for (const html of [table('Public'), table('Private').replace(filters, filters + '+extra')]) {
    f.write('dashboard', html)
    assert.match(run().stderr, /Triage/)
  }
})
