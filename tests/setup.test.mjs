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
  f.stub('herdr', `[[ $* == '--machine coordinator pane list --workspace w1' ]] || exit 2
    echo '{"result":{"panes":[{"cwd":"/home/agentuser/sandbox"}]}}'`)
  f.stub('systemctl', 'echo "$*" >> "$HOME/systemctl"')
  const systemYq = f.run('command -v yq').stdout.trim()
  f.stub('herdr-automations', `echo "$*" >> "$HOME/automations-calls"
    if [[ $1 == pause ]]; then
      job="$2" "${systemYq}" -i '(.automations[] | select(.name == strenv(job))).disabled = true' "$HERDR_PLUGIN_CONFIG_DIR/automations.yaml"
    elif [[ $* == 'list --json' ]]; then
      "${systemYq}" -o=json "$HERDR_PLUGIN_CONFIG_DIR/automations.yaml" | jq '{
        invalid: [.automations[] | select(.cron == "broken") |
          {name, line: 3, message: (.name + ": invalid cron (expected five fields)")}]
      }'
    fi`)
  f.stub('isx', `
    dir="$HOME/.config/incus-spawn"
    echo "$*" >> "$HOME/calls"
    case "$1 \${2:-}" in
      'init ') mkdir -p "$dir/images"; touch "$dir/.init-complete";;
      'account list') jq -n '[{namespace:"github",account:"public",default:true},
          {namespace:"github",account:"restricted"},{namespace:"bob",account:"default",default:true},
          {namespace:"openai",account:"default",default:true,description:($ENV.OPENAI_DESCRIPTION // "API key")},
          {namespace:"claude",account:"default",default:true}]';;
      'tools validate') test -s "$3";;
      'tools show') :;;
      'templates validate') echo '{"valid":true}';;
      'validate '*) echo '{"valid":true}';;
      'list --format=json')
        echo '[{"name":"coordinator","parent":"tpl-coordinator","status":"running","mcp_client":true}]';;
      'exec coordinator') :;;
      'exec --stdin')
        [[ $3 == coordinator && $* == *"--mode rpc --no-session --no-mcp --no-extensions --offline"* ]]
        levels=
        while IFS= read -r line; do
          request=$(jq -r '.id' <<< "$line")
          case "$(jq -r '.type' <<< "$line")" in
            set_model)
              case "$(jq -r '.provider + "/" + .modelId' <<< "$line")" in
                openai/gpt-6-luna) levels='["off","low","medium","high","xhigh","max"]';;
                anthropic/claude-haiku-5-5) levels='["off","low","medium","high"]';;
                ibm-bob/premium) levels='["off"]';;
                *) levels=;;
              esac
              jq -c --arg levels "$levels" \
                '{type:"response",id,success:($levels != ""),data:{provider, id:.modelId}}' <<< "$line";;
            get_available_thinking_levels)
              jq -cn --arg id "$request" --argjson levels "$levels" \
                '{type:"response",$id,success:true,data:{$levels}}';;
          esac
        done;;
      'mcp --caller-instance')
        agents='[{"agent":"pi"}]'
        while IFS= read -r line; do
          case "$(jq -r '.id' <<< "$line")" in
            1) echo '{"jsonrpc":"2.0","id":1,"result":{"serverInfo":{"name":"isx"}}}';;
            2) jq -e '.method == "tools/call" and .params.name == "list_templates"' <<< "$line" >/dev/null
               jq -cn --argjson agents "\${DELEGATE_AGENTS:-$agents}" '
                 {jsonrpc:"2.0",id:2,result:{structuredContent:{templates:[
                   {template:"tpl-worker-keycloak-private",built:true,tools:["pi","pi-private"],delegate_agents:$agents}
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

const normal = 'both\npublic\n-'

test('installs public profiles and adds private access only when selected', t => {
  const f = laptop(t)
  let result = f.setup(normal)
  assert.equal(result.status, 0, result.stderr)
  const minimal = f.read(f.dir + '/images/tpl-pi-minimal.yaml')
  assert.match(minimal, /default-action: pi/)
  assert.match(minimal, /"provider": "openai"/)
  assert.match(minimal, /"providers": "anthropic"/)
  assert.match(f.read(f.dir + '/images/tpl-coordinator.yaml'), /"provider": "restricted"/)
  assert.match(minimal, /\/mnt\/keycloak-ai-policy/)
  assert.match(f.read(f.dir + '/images/tpl-pi-dev.yaml'), /agent-cli-tools/)
  assert.doesNotMatch(f.read(f.dir + '/images/tpl-coordinator.yaml'), /keycloak-private/)
  const before = f.read('calls').match(/^build /gm).length
  result = f.setup()
  assert.equal(result.status, 0, result.stderr)
  assert.equal(f.read('calls').match(/^build /gm).length, before)
  f.write('.config/keycloak-ai-environment/herdr/workers/tpl-worker-example.yaml',
    'name: tpl-worker-example\nparent: tpl-pi-dev\n')
  result = f.setup()
  assert.equal(result.status, 0, result.stderr)
  assert.match(f.read(f.dir + '/images/tpl-coordinator.yaml'), /tpl-worker-example/)
  result = f.setup('\n\nrestricted', '--configure')
  assert.equal(result.status, 0, result.stderr)
  assert.match(f.read(f.dir + '/images/tpl-keycloak-private.yaml'), /github: restricted/)
  assert.match(f.read(f.dir + '/images/tpl-coordinator.yaml'), /tpl-worker-keycloak-private/)
  result = f.setup('\n\n-', '--configure')
  assert.equal(result.status, 0, result.stderr)
  assert.doesNotMatch(f.read(f.dir + '/images/tpl-coordinator.yaml'), /keycloak-private/)
  assert.ok(existsSync(join(f.home, f.dir, 'images/tpl-keycloak-private.yaml')))
})

test('rejects ChatGPT login and preserves a conflicting template', t => {
  const f = laptop(t)
  assert.match(f.setup(normal, '', { OPENAI_DESCRIPTION: 'ChatGPT sign-in' }).stderr, /needs an OpenAI API key/)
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
  assert.match(result.stderr, /tpl-pi-minimal is missing or out of date/)
})

const approval = config + '/herdr/private-policy/providers.json'
const job = config + '/herdr/automations/automations.yaml'

test('rejects a thinking level Pi does not offer for the exact coordinator model', t => {
  const f = laptop(t)
  const triage = '--triage coordinator w1'
  const setup = f.setup('openai\npublic\nrestricted')
  assert.equal(setup.status, 0, setup.stderr)
  f.write(approval, '["openai"]')
  const scenario = config + '/herdr/scenarios/keycloak-private-triage.yaml'
  const original = f.read(scenario)
  f.write(scenario, original + '\ncoordinator_model: {model: gpt-6-luna, effort: minimal}\n')
  const rejected = f.setup('', triage)
  assert.notEqual(rejected.status, 0)
  assert.match(rejected.stderr, /does not advertise openai\/gpt-6-luna with minimal thinking/)
  assert.ok(!existsSync(join(f.home, job)))
  f.write(scenario, original + '\ncoordinator_model: {model: gpt-6-luna, effort: low}\n')
  const accepted = f.setup('', triage)
  assert.equal(accepted.status, 0, accepted.stderr)
  assert.match(f.read(job), /gpt-6-luna/)
})

test('keeps private triage behind explicit approval and the scoped Pi capability check', t => {
  const f = laptop(t)
  let result = f.setup('both\npublic\nrestricted')
  assert.equal(result.status, 0, result.stderr)
  assert.deepEqual(JSON.parse(f.read(approval)), [])
  result = f.setup('', '--triage coordinator w1')
  assert.notEqual(result.status, 0)
  assert.match(result.stderr, /approve a provider for private triage/i)
  f.write(approval, '["openai"]')
  result = f.setup()
  assert.equal(result.status, 0, result.stderr)
  result = f.setup('', '--triage coordinator w1', { DELEGATE_AGENTS: '[]' })
  assert.notEqual(result.status, 0)
  assert.match(result.stderr, /cannot delegate/)
  assert.ok(!existsSync(join(f.home, job)))
  assert.ok(!existsSync(join(f.home, 'systemctl')))
  result = f.setup('', '--triage coordinator w1')
  assert.equal(result.status, 0, result.stderr)
  assert.match(f.read('calls'), /^mcp --caller-instance coordinator$/m)
  assert.match(f.read('.local/share/keycloak-ai-environment/herdr/coordinator-herdr'), /--machine "coordinator"/)
  assert.match(f.read(job), /agent: pi/)
  assert.match(f.read(job), /openai\/gpt-6-luna/)
  assert.match(f.read(job), /workspace_id: w1/)
  assert.match(f.read(job), /disabled: true/)
  assert.match(f.read('systemctl'), /enable --now keycloak-ai-triage.service/)
  result = f.setup('\n\n-', '--configure')
  assert.equal(result.status, 0, result.stderr)
  assert.match(f.read('automations-calls'), /pause keycloak-private-triage/)
})

test('configures IBM Bob using the host ISX account and explicit routing metadata', t => {
  const f = laptop(t)
  const result = f.setup('ibm-bob\nfixture-instance\nfixture-team\npublic\n-')
  assert.equal(result.status, 0, result.stderr)
  const minimal = f.read(f.dir + '/images/tpl-pi-minimal.yaml')
  assert.match(minimal, /pi-ibm-bob/)
  assert.match(minimal, /"provider": "ibm-bob"/)
  assert.match(minimal, /"model": "premium"/)
  const tool = f.read(f.dir + '/tools/pi-ibm-bob.yaml')
  assert.match(tool, /value: "fixture-instance"/)
  assert.match(tool, /value: "fixture-team"/)
  assert.match(tool, /value: bob-placeholder/)
})

test('uses managed yq and refreshes triage while preserving job settings', t => {
  const f = laptop(t)
  const managed = '.local/share/keycloak-ai-environment'
  const yq = f.run('command -v yq').stdout.trim()
  mkdirSync(join(f.home, managed), { recursive: true })
  f.write(managed + '/yq', `#!/bin/bash\nexec ${JSON.stringify(yq)} "$@"\n`)
  f.stub('yq', 'echo incompatible yq >&2; exit 1')
  let result = f.setup('both\npublic\nrestricted')
  assert.equal(result.status, 0, result.stderr)
  result = f.setup('', '--check')
  assert.equal(result.status, 0, result.stderr)
  f.write(approval, '["openai"]')
  result = f.setup('', '--triage coordinator w1')
  assert.equal(result.status, 0, result.stderr)
  const previous = f.read(job)
  assert.match(previous, /openai\/gpt-6-luna/)
  f.write(job, previous.replace('0 9 * * 1-5', '15 10 * * 1-5') +
    '  - name: my-job\n    cron: 0 12 * * 1-5\n    disabled: false\n')
  f.write(approval, '["anthropic"]')
  result = f.setup()
  assert.equal(result.status, 0, result.stderr)
  assert.match(f.read('automations-calls'), /pause keycloak-private-triage/)
  result = f.setup('', '--triage coordinator w1')
  assert.equal(result.status, 0, result.stderr)
  const refreshed = f.read(job)
  assert.match(refreshed, /anthropic\/claude-haiku-5-5/)
  assert.doesNotMatch(refreshed, /openai\/gpt-6-luna/)
  assert.match(refreshed, /cron: 15 10 \* \* 1-5/)
  assert.match(refreshed, /disabled: true/)
  assert.match(refreshed, /name: my-job\n    cron: 0 12 \* \* 1-5\n    disabled: false/)
  f.write(job, refreshed.replace('disabled: true', 'disabled: false'))
  result = f.setup('', '--triage coordinator w1')
  assert.equal(result.status, 0, result.stderr)
  assert.doesNotMatch(f.read(job), /disabled: true/)
})

test('upgrades the old triage service and keeps the daemon on standby', t => {
  const f = laptop(t)
  let result = f.setup('openai\npublic\nrestricted')
  assert.equal(result.status, 0, result.stderr)
  f.write(approval, '["openai"]')
  result = f.setup('', '--triage coordinator w1')
  assert.equal(result.status, 0, result.stderr)
  const unit = '.config/systemd/user/keycloak-ai-triage.service'
  const service = f.read(unit)
  assert.match(service, / daemon --standby\nRestart=always\nRestartSec=10\n/)
  assert.doesNotMatch(f.read('systemctl'), / restart /)
  f.write(unit, service.replace(' --standby', '').replace('Restart=always\nRestartSec=10', 'Restart=on-failure'))
  result = f.setup('', '--triage coordinator w1')
  assert.equal(result.status, 0, result.stderr)
  assert.equal(f.read(unit), service)
  assert.match(f.read('systemctl'), /restart keycloak-ai-triage.service/)
})

test('rejects invalid scenario cron and repairs an invalid saved cron', t => {
  const f = laptop(t)
  let result = f.setup('openai\npublic\nrestricted')
  assert.equal(result.status, 0, result.stderr)
  f.write(approval, '["openai"]')
  const scenario = config + '/herdr/scenarios/keycloak-private-triage.yaml'
  const valid = f.read(scenario)
  f.write(scenario, valid.replace(/^(schedule:).*$/m, '$1 broken'))
  result = f.setup('', '--triage coordinator w1')
  assert.notEqual(result.status, 0)
  assert.match(result.stderr, /invalid cron/)
  assert.ok(!existsSync(join(f.home, job)))
  f.write(scenario, valid)
  result = f.setup('', '--triage coordinator w1')
  assert.equal(result.status, 0, result.stderr)
  f.write(job, f.read(job).replace(/^(    cron:).*$/m, '$1 broken').replace('disabled: true', 'disabled: false'))
  result = f.setup('', '--triage coordinator w1')
  assert.equal(result.status, 0, result.stderr)
  assert.match(f.read(job), /cron: "?0 9 \* \* 1-5"?/)
  assert.match(f.read(job), /disabled: false/)
})

test('rejects a copied schedule until it is staggered', t => {
  const f = laptop(t)
  let result = f.setup('openai\npublic\nrestricted')
  assert.equal(result.status, 0, result.stderr)
  f.write(approval, '["openai"]')
  const scenario = config + '/herdr/scenarios/keycloak-private-triage.yaml'
  const copy = config + '/herdr/scenarios/other-report.yaml'
  const extension = f.read(scenario).replace('name: keycloak-private-triage', 'name: other-report')
  f.write(copy, extension)
  result = f.setup('', '--triage coordinator w1')
  assert.notEqual(result.status, 0)
  assert.match(result.stderr, /Stagger the overlapping schedules for keycloak-private-triage, other-report/)
  assert.ok(!existsSync(join(f.home, job)))
  f.write(copy, extension.replace('0 9 * * 1-5', '0 10 * * 1-5'))
  result = f.setup('', '--triage coordinator w1')
  assert.equal(result.status, 0, result.stderr)
  assert.match(f.read(job), /name: other-report\n    cron: 0 10 \* \* 1-5/)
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
