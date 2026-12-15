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
  const { home, read, write, stub, run } = fixture(t)
  stub('uname', 'if [[ $1 == -s ]]; then echo Linux; else echo x86_64; fi')
  stub('id', 'echo incus-admin')
  stub('curl', 'exit 55')
  stub('isx-orca-recipe', 'exit 1')
  stub('isx', `
    dir="$HOME/.config/incus-spawn"
    echo "$*" >> "$HOME/calls"
    case "$1 \${2:-}" in
      'init ') mkdir -p "$dir/images"; touch "$dir/.init-complete";;
      'account list') if [[ -f "$dir/added" ]]; then export ADDED=1; fi
        jq -n '[{namespace:"openai",default:true,problem:env.INCOMPLETE},
        {namespace:"claude",default:true},{namespace:"bob",default:true},
        {namespace:"github",account:(env.ONLY_GITHUB // "public"),default:true},
        (if env.ONLY_GITHUB and env.ADDED == null then empty else {namespace:"github",account:"restricted"} end)]';;
      'account add') if [[ $3 == github ]]; then touch "$dir/added"; else test "$3" = openai; fi;;
      'tools validate') test -s "$3";;
      'templates validate') jq -n '{valid:true,findings:if env.CHATGPT then [{field:"tools",message:"API key required"}] else [] end}';;
      'templates new') cp "$5" "$dir/images/$3.yaml";;
      'templates list') jq -n --arg built "$(cat "$HOME/built")" --args '$ARGS.positional |
        map(split("/")[-1] | rtrimstr(".yaml") | {name:.,built:($built=="yes"),
          definition_changed:(.==env.STALE),parent_rebuilt:false,version_outdated:false})' "$dir/images/"*.yaml;;
      'build '*) if [[ -z \${DECLINE:-} ]]; then echo yes > "$HOME/built"; fi;;
      'mcp setup') if [[ -z \${DENY:-} ]]; then
        yq '{"templates": .coordinator.control-over}' "$dir/images/tpl-keycloak-orca.yaml" > "$dir/mcp.yaml"; fi;;
      'validate '*) cat > "$HOME/proposed";;
      'list '*) echo '[{"owner":"orca","owner_id":"orca-1234","parent":"tpl-keycloak-orca","mcp_client":true}]';;
      *) exit 24;;
    esac`)
  stub('orca-ide', `
    case "$1 $2" in
      'repo list') echo '{"result":{"repos":[]}}';;
      'repo add') test -s "$4/orca.yaml"; git -C "$4" config remote.origin.url >> "$HOME/projects";;
      'vm recipe') echo '{"ok":true}';;
      'environment list') echo '{"result":{"environments":[
        {"id":"wrong","orcadDeployment":{"sshTargetId":"runtime-ssh-other-1234"}},
        {"id":"pair","orcadDeployment":{"sshTargetId":"runtime-ssh-orca-1234"}}]}}';;
      *) [[ "$*" == *" --environment pair "* ]]
         case "$1 $2" in
           'worktree list') jq -n '{result:{truncated:(env.TRUNCATED!=null),worktrees:[{id:"linked",isMainWorktree:false}]}}';;
           'automations list') jq -n --slurpfile jobs "$HOME/jobs" '{result:{automations:$jobs}}';;
           'automations create')
             [[ $* == *"--workspace id:linked --provider opencode --trigger "* && $* == *" --disabled "* ]]
             name=$4; while [[ $1 != --prompt ]]; do shift; done
             jq -cn --arg name "$name" --arg prompt "$2" '{name:$name,id:"job",agentId:"opencode",
               prompt:$prompt,workspaceMode:"existing",workspaceId:"linked"}' >> "$HOME/jobs"
             echo '{"result":{"automation":{"id":"job"}}}';;
           'automations edit') [[ $* == *" --disabled "* ]]; echo "$*" >> "$HOME/paused";;
           *) exit 43;;
         esac;;
    esac`)
  for (const file of ['jobs', 'built']) write(file, '')
  function setup(input = '', { configure, ...extra } = {}, error) {
    const result = run('exec bash setup.sh' + (configure ? ' --configure' : ''), input + '\n', extra)
    if (error) {
      assert.notEqual(result.status, 0)
      assert.match(result.stderr, error)
    } else assert.equal(result.status, 0, result.stderr)
    return result.stdout
  }
  return { read, write, setup, exists: path => existsSync(join(home, path)) }
}

test('retry a mistyped ISX name and enable private access later without replacing another template', t => {
  const f = laptop(t)
  const options = { ONLY_GITHUB: 'default' }
  const first = f.setup('both\nunknown-login\n\n\ny\n', options)
  assert.match(first, /workspace → OpenCode, GitHub and Java, Keycloak coordinator/)
  assert.match(first, /Run on.*Agent.*OpenCode/)
  assert.match(f.read(images + '/tpl-opencode.yaml'), /github: default/)
  assert.ok(!f.exists(images + '/tpl-keycloak-private-opencode.yaml'))
  const existing = images + '/tpl-keycloak-private.yaml'
  f.write(existing, 'name: tpl-keycloak-private\nparent: tpl-keycloak\n')
  f.setup('\n\n+\nrestricted\n', { ...options, configure: true })
  assert.match(f.setup('', options), /keycloak-private → Keycloak private/)
  assert.match(f.read(images + '/tpl-opencode.yaml'), /providers: anthropic[^]*github: default/)
  assert.match(f.read(images + '/tpl-keycloak-private-opencode.yaml'), /github: restricted/)
  assert.match(f.read(existing), /parent: tpl-keycloak\n/)
  assert.match(f.read(images + '/tpl-worker-private.yaml'), /parent: tpl-keycloak-private-opencode/)
  assert.match(f.read('projects'), /keycloak-private\.git/)
  assert.equal(JSON.parse(f.read('jobs')).name, 'Keycloak private triage')
})

test('only usable accounts and current images reach Orca', t => {
  const f = laptop(t)
  const input = 'both\npublic\n\ny\n'
  f.setup(input, { INCOMPLETE: 'incomplete' }, /openai/)
  assert.match(f.read('calls'), /account add openai/)
  f.setup(input, { CHATGPT: '1' }, /API key required/)
  f.setup('ibm-bob\npublic\npublic\n', {}, /separate private account/)
  assert.ok(!f.exists(config + '/settings.yaml'))
  f.setup(input, { DECLINE: '1' }, /tpl-opencode/)
  f.write('built', 'yes')
  f.setup('', { STALE: 'tpl-worker-keycloak', DECLINE: '1' }, /tpl-worker-keycloak/)
  assert.ok(!f.exists('projects'))
  f.setup('y\n')
  const base = f.read(images + '/tpl-opencode.yaml')
  assert.match(base, /provider: openai[^]*effort: medium[^]*providers: anthropic[^]*idea-backend/)
  assert.doesNotMatch(base, /skills:|repos:|coordinator:|restricted|bob/)
  assert.match(f.read(images + '/tpl-keycloak-orca.yaml'), /gpt-6-luna/)
  assert.match(f.read('proposed'), /destroy: true/)
  assert.doesNotMatch(f.read('projects'), /private/)
  assert.equal(f.read('jobs'), '')
  f.write(images + '/tpl-worker-keycloak.yaml', '# edited')
  f.setup('', {}, /Local changes/)
  assert.equal(f.read(images + '/tpl-worker-keycloak.yaml'), '# edited')
})

test('private triage requires approval and a paired worktree and is registered once', t => {
  const f = laptop(t)
  f.setup('ibm-bob\n\npublic\nrestricted\n', { DENY: '1' }, /isx mcp setup/)
  f.setup('y\n', { TRUNCATED: '1' }, /linked worktree/)
  assert.equal(f.read('jobs'), '')
  assert.match(f.setup(), /automations run job --environment pair/)
  f.setup()
  const job = JSON.parse(f.read('jobs'))
  assert.equal(job.name, 'Keycloak private triage')
  assert.match(job.prompt, /tpl-worker-private.*ibm-bob\/premium/)
  assert.match(job.prompt, /Report only[^]*bash \/usr\/local\/bin\/keycloak-private-triage/)
  assert.match(f.read(images + '/tpl-worker-private.yaml'), /keycloak-private-triage/)
  assert.match(f.read(images + '/tpl-keycloak-private-opencode.yaml'), /github: restricted/)
  assert.match(f.read(images + '/tpl-opencode.yaml'), /opencode-ibm-bob/)
  assert.equal(f.read('calls').match(/^build /gm).length, 1)
  f.write('jobs', JSON.stringify({ ...job, prompt: 'edited' }))
  f.setup('', {}, /configuration differs/)
  f.write('jobs', JSON.stringify({ ...job, enabled: true }))
  const publicOnly = { ONLY_GITHUB: 'public' }
  f.setup('anthropic\n\n-\n', { ...publicOnly, configure: true })
  assert.match(f.read('paused'), /edit job --disabled/)
  assert.doesNotMatch(f.setup('', publicOnly), /keycloak-private →/)
})

test('custom workers default to review and draft publication needs a repository', t => {
  const f = laptop(t)
  f.setup('anthropic\npublic\n\ny\n')
  f.write(config + '/workers/tpl-worker-java.yaml', 'name: tpl-worker-java\nparent: tpl-java-opencode\n')
  const file = config + '/scenarios/task.yaml'
  const spec = 'name: Build\nworker: tpl-worker-java\ntask: Check the build.\n'
  f.write(file, spec)
  f.setup()
  assert.match(JSON.parse(f.read('jobs')).prompt, /tpl-worker-java[^]*Human review/)
  f.write(file, spec + 'mode: draft-pr\n')
  f.setup('', {}, /repository/)
  f.write(file, spec + 'mode: draft-pr\nrepository: org/project\n')
  f.setup()
  assert.match(f.read('paused'), /Draft PR authorized only for org\/project/)
})

test('a bad download never reaches the install path', t => {
  const f = fixture(t)
  f.stub('curl', 'while [[ $1 != -o ]]; do shift; done; echo corrupt > "$2"')
  const result = f.run(`
    repo=$PWD
    have() { command -v "$1" >/dev/null; }
    fail() { echo "$*" >&2; exit 1; }
    source scripts/install-host-tools.sh
    install_asset shared/isx-orca-recipe "$HOME/recipe"`)
  assert.notEqual(result.status, 0)
  assert.match(result.stderr, /checksum mismatch/)
  assert.ok(!existsSync(join(f.home, 'recipe')))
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
