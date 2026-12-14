import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'

const root = fileURLToPath(new URL('../', import.meta.url))
const worker = 'tpl-keycloak-opencode'
const coordinator = 'tpl-keycloak-orca'

// Always shadow installed programs, including when isx is already on the host.
function laptop(t) {
  const home = mkdtempSync(join(tmpdir(), 'Keycloak setup '))
  t.after(() => rmSync(home, { recursive: true, force: true }))
  const bin = join(home, '.local/bin')
  const images = join(home, '.config/incus-spawn/images')
  const project = join(home, '.local/share/keycloak-ai-environment/keycloak')
  mkdirSync(bin, { recursive: true })
  mkdirSync(project, { recursive: true })
  const env = { HOME: home, PATH: bin + ':/usr/bin:/bin', GIT_CONFIG_NOSYSTEM: '1' }
  function run(input = '', extra = {}) {
    // Answer the pairing retry prompt if discovery fails.
    return spawnSync('bash', ['setup.sh'], { cwd: root, env: { ...env, ...extra }, input: input + '\n', encoding: 'utf8' })
  }
  function stub(name, body) {
    writeFileSync(join(bin, name), '#!/bin/sh\nset -eu\n' + body + '\n', { mode: 0o755 })
  }
  function git(...args) {
    assert.equal(spawnSync('git', args, { cwd: project, env }).status, 0)
  }
  git('init', '-q')
  git('remote', 'add', 'origin', 'https://github.com/keycloak/keycloak.git')
  stub('uname', 'case "$1" in -s) echo Linux;; -m) echo x86_64;; esac')
  stub('id', 'echo incus-admin')
  stub('curl', 'exit 55')
  stub('isx-orca-recipe', 'exit 0')
  stub('isx', `
config="$HOME/.config/incus-spawn"
echo "$*" >> "$HOME/calls"
case "$1 \${2:-}" in
  'init ') mkdir -p "$config/images"; touch "$config/.init-complete";;
  'account list') jq -n '[
      {namespace:"openai",default:(env.INCOMPLETE == null),problem:env.INCOMPLETE,description:null},
      {namespace:"github",default:true,problem:null}]' |
     if [ -f "$config/claude" ]; then jq '. + [{namespace:"claude",default:true,problem:null}]'; else cat; fi;;
  'account add') case "$3" in claude) touch "$config/claude";; openai) :;; *) exit 25;; esac;;
  'init --plan')
    if [ -e "$config/approved" ]; then echo '[{"step":"mcp","state":"optional","changes":["Approve which of tpl-opencode agents may create instances from"]}]'
    else echo '[{"step":"mcp","state":"optional","changes":["Approve which of tpl-opencode and tpl-keycloak-opencode agents may create instances from"]}]'; fi;;
  'templates validate')
    if [ -n "\${CHATGPT:-}" ] && grep -q 'provider: openai' "$3"; then
      echo '{"valid":true,"findings":[{"field":"tools","severity":"warning","message":"OpenAI API key required. ChatGPT sign-in only serves Codex."}]}'
    else echo '{"valid":true,"findings":[]}'; fi;;
  'templates new') cp "$5" "$config/images/$3.yaml";;
  'templates list')
    built=false
    if [ -e "$HOME/built" ]; then built=true; fi
    jq -n --argjson built "$built" --arg stale "$(cat "$HOME/stale")" --args '
      $ARGS.positional | map(split("/")[-1] | rtrimstr(".yaml") |
      {name:., built:$built, definition_changed:(. == $stale), version_outdated:false, parent_rebuilt:false})' "$config/images/"*.yaml;;
  'build '*) if [ -z "\${DECLINE_BUILD:-}" ]; then touch "$HOME/built"; : > "$HOME/stale"; fi;;
  'mcp setup') if [ -z "\${DECLINE:-}" ]; then touch "$config/approved"; fi;;
  'validate '*) cat > "$HOME/proposed";;
  'list '*) echo '[{"owner":"orca","owner_id":"orca-abcd1234","parent":"tpl-keycloak-orca","mcp_client":true}]';;
  *) exit 24;;
esac`)
  stub('orca-ide', `
case "$1 $2" in
  'repo list') echo '{"result":{"repos":[]}}';;
  'repo add') exit 0;;
  'vm recipe') echo '{"ok":true}';;
  'environment list') echo '{"result":{"environments":[
    {"id":"other","name":"Keycloak VM abcd1234","orcadDeployment":{"sshTargetId":"runtime-ssh-other-abcd1234"}},
    {"id":"pair","name":"My coordinator","orcadDeployment":{"sshTargetId":"runtime-ssh-orca-abcd1234"}}
  ]}}';;
  *) case " $* " in *' --environment pair '*) ;; *) exit 42;; esac
     case "$1 $2" in
       'worktree list') jq -n --argjson truncated "$TRUNCATED" '{result:{truncated:$truncated,worktrees:[{id:"main",isMainWorktree:true},{id:"linked",isMainWorktree:false}]}}';;
       'automations list') jq -n --slurpfile saved "$HOME/saved" '{result:{automations:$saved}}';;
       'automations create')
          printf '%s\\n' "$@" >> "$HOME/created"
          while [ "$1" != --prompt ]; do shift; done
          jq -n --arg prompt "$2" '{id:"job",workspaceId:"linked",name:"Keycloak worker smoke test",workspaceMode:"existing",agentId:"opencode",prompt:$prompt}' >> "$HOME/saved"
          echo '{"result":{"automation":{"id":"job"}}}';;
       *) exit 43;;
     esac;;
esac`)
  env.TRUNCATED = 'false'
  writeFileSync(join(home, 'saved'), '')
  writeFileSync(join(home, 'stale'), '')
  return { home, run, images, read: path => readFileSync(join(home, path), 'utf8') }
}

test('install, connect and rerun without rebuilding or duplicating the paused job', t => {
  const f = laptop(t)
  const first = f.run('both\ny\n')
  assert.equal(first.status, 0, first.stderr)
  assert.match(first.stdout, /orca-ide automations run job --environment pair/)
  const plain = readFileSync(join(f.images, 'tpl-opencode.yaml'), 'utf8')
  assert.match(plain, /provider: openai, providers: anthropic/)
  assert.doesNotMatch(plain, /skills:|repos:|coordinator:/)
  assert.match(f.read('proposed'), /drivers: .*orca: .*destroy: true/)
  const args = f.read('created')
  assert.match(args, /--workspace\nid:linked\n--provider\nopencode\n--trigger\n0 9 \* \* 1-5/)
  assert.match(args, /--disabled/)
  assert.match(args, /destroy_instance/)
  assert.doesNotMatch(args, /private-triage/)
  const again = f.run()
  assert.equal(again.status, 0, again.stderr)
  assert.equal(f.read('created'), args)
  assert.deepEqual(f.read('calls').split('\n').filter(line => line.startsWith('build ')),
    [`build tpl-opencode tpl-opencode-orca ${worker} ${coordinator}`])
  writeFileSync(join(f.home, 'stale'), 'tpl-opencode-orca')
  assert.equal(f.run().status, 0)
  assert.match(f.read('calls'), /build tpl-opencode-orca tpl-keycloak-opencode tpl-keycloak-orca/)
  const edited = { ...JSON.parse(f.read('saved')), enabled: true, prompt: 'My custom task' }
  writeFileSync(join(f.home, 'saved'), JSON.stringify(edited))
  assert.match(f.run().stderr, /configuration differs/)
  assert.deepEqual(JSON.parse(f.read('saved')), edited)
})

test('a skipped account repair or a ChatGPT default cannot lock in the provider', t => {
  const f = laptop(t)
  const provider = join(f.home, '.local/state/keycloak-ai-environment/provider')
  const incomplete = f.run('openai\ny\n', { INCOMPLETE: 'incomplete' })
  assert.notEqual(incomplete.status, 0)
  assert.match(f.read('calls'), /account add openai/)
  assert.match(incomplete.stderr, /openai/)
  assert.equal(existsSync(provider), false)
  const incompatible = f.run('both\ny\n', { CHATGPT: 'yes' })
  assert.notEqual(incompatible.status, 0)
  assert.match(incompatible.stderr, /OpenAI API key/)
  assert.equal(existsSync(provider), false)
  assert.doesNotMatch(f.read('calls'), /templates new|build |account default/)
  const retry = f.run('anthropic\ny\n', { CHATGPT: 'yes' })
  assert.equal(retry.status, 0, retry.stderr)
  assert.equal(readFileSync(provider, 'utf8').trim(), 'anthropic')
})

test('a declined build blocks registration until all required templates are current', t => {
  const f = laptop(t)
  const missing = f.run('openai\ny\n', { DECLINE_BUILD: 'yes' })
  assert.notEqual(missing.status, 0)
  assert.match(missing.stderr, /tpl-opencode/)
  writeFileSync(join(f.home, 'built'), '')
  writeFileSync(join(f.home, 'stale'), worker)
  const stale = f.run('y\n', { DECLINE_BUILD: 'yes' })
  assert.notEqual(stale.status, 0)
  assert.match(stale.stderr, /tpl-keycloak-opencode/)
  assert.doesNotMatch(f.read('calls'), /mcp setup/)
  assert.equal(existsSync(join(f.home, 'created')), false)
  const retry = f.run('y\n')
  assert.equal(retry.status, 0, retry.stderr)
  assert.match(retry.stdout, /Created a paused/)
})

test('incomplete workspace discovery stops registration and setup resumes safely', t => {
  const f = laptop(t)
  assert.match(f.run('anthropic\n', { DECLINE: 'yes' }).stderr, /isx mcp setup/)
  const failed = f.run('y\n', { TRUNCATED: 'true' })
  assert.notEqual(failed.status, 0)
  assert.match(failed.stderr, /linked worktree/)
  assert.equal(existsSync(join(f.home, 'created')), false)
  const retry = f.run()
  assert.equal(retry.status, 0, retry.stderr)
  assert.match(readFileSync(join(f.images, 'tpl-opencode.yaml'), 'utf8'), /provider: anthropic/)
  const path = join(f.images, worker + '.yaml')
  writeFileSync(path, '# modified\n')
  assert.match(f.run().stderr, /Local changes/)
  assert.equal(readFileSync(path, 'utf8'), '# modified\n')
})

test('rejects corrupted host downloads before installing them', t => {
  const f = laptop(t)
  const result = spawnSync('bash', ['-ec', `
    repo=$PWD
    have() { command -v "$1" >/dev/null; }
    fail() { echo "$*" >&2; exit 1; }
    curl() { while [[ $1 != -o ]]; do shift; done; echo corrupt > "$2"; }
    source scripts/install-host-tools.sh
    install_asset shared/isx-orca-recipe "$HOME/recipe"
  `], { cwd: root, encoding: 'utf8', env: { HOME: f.home, PATH: '/usr/bin:/bin' } })
  assert.match(result.stderr, /checksum mismatch/)
  assert.notEqual(result.status, 0)
  assert.equal(existsSync(join(f.home, 'recipe')), false)
})
