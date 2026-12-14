import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'

const root = fileURLToPath(new URL('../', import.meta.url))
const worker = 'tpl-worker-keycloak'
const coordinator = 'tpl-keycloak-orca'

// Always shadow installed programs, including when isx is already on the host.
function laptop(t) {
  const home = mkdtempSync(join(tmpdir(), 'Keycloak setup '))
  t.after(() => rmSync(home, { recursive: true, force: true }))
  const bin = join(home, '.local/bin')
  const images = join(home, '.config/incus-spawn/images')
  const config = join(home, '.config/keycloak-ai-environment')
  mkdirSync(bin, { recursive: true })
  const env = { HOME: home, PATH: bin + ':/usr/bin:/bin', GIT_CONFIG_NOSYSTEM: '1' }
  function run(input = '', extra = {}) {
    // Answer the pairing retry prompt if discovery fails.
    return spawnSync('bash', ['setup.sh'], { cwd: root, env: { ...env, ...extra }, input: input + '\n', timeout: 15000, encoding: 'utf8' })
  }
  function stub(name, body) {
    writeFileSync(join(bin, name), '#!/bin/sh\nset -eu\n' + body + '\n', { mode: 0o755 })
  }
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
      {namespace:"github",account:"public",default:true,problem:null},
      {namespace:"github",account:"restricted",default:false,problem:null},
      {namespace:"bob",default:true,problem:null}]' |
     if [ -f "$config/claude" ]; then jq '. + [{namespace:"claude",default:true,problem:null}]'; else cat; fi;;
  'account add') case "$3" in claude) touch "$config/claude";; openai) :;; *) exit 25;; esac;;
  'tools validate') test -s "$3";;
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
  'mcp setup') if [ -z "\${DECLINE:-}" ]; then
    yq '{"templates": .coordinator.control-over}' "$config/images/tpl-keycloak-orca.yaml" > "$config/mcp.yaml"
  fi;;
  'validate '*) cat > "$HOME/proposed";;
  'list '*) echo '[{"owner":"orca","owner_id":"orca-abcd1234","parent":"tpl-keycloak-orca","mcp_client":true}]';;
  *) exit 24;;
esac`)
  stub('orca-ide', `
case "$1 $2" in
  'repo list') echo '{"result":{"repos":[]}}';;
  'repo add')
    test -s "$4/orca.yaml"
    git -C "$4" config --get remote.origin.url >> "$HOME/projects";;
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
          name=$4
          id=job-$(wc -l < "$HOME/saved" | tr -d ' ')
          while [ "$1" != --prompt ]; do shift; done
          jq -cn --arg id "$id" --arg name "$name" --arg prompt "$2" '{id:$id,workspaceId:"linked",name:$name,workspaceMode:"existing",agentId:"opencode",prompt:$prompt}' >> "$HOME/saved"
          jq -n --arg id "$id" '{result:{automation:{id:$id}}}';;
       'automations edit')
          test "$4" = --disabled || test "$6" = --disabled
          jq -c --arg id "$3" --arg flag "$4" --arg prompt "$5" '
            if .id!=$id then . else .enabled=false | if $flag=="--prompt" then .prompt=$prompt else . end end
          ' "$HOME/saved" > "$HOME/updated"
          mv "$HOME/updated" "$HOME/saved";;
       *) exit 43;;
     esac;;
esac`)
  env.TRUNCATED = 'false'
  writeFileSync(join(home, 'saved'), '')
  writeFileSync(join(home, 'stale'), '')
  return { home, run, images, config, read: path => readFileSync(join(home, path), 'utf8') }
}

test('install, connect and rerun without rebuilding or duplicating the paused job', t => {
  const f = laptop(t)
  const first = f.run('both\npublic\n\ny\n')
  assert.equal(first.status, 0, first.stderr)
  assert.match(first.stdout, /orca-ide automations run job-1 --environment pair/)
  const plain = readFileSync(join(f.images, 'tpl-opencode.yaml'), 'utf8')
  assert.match(plain, /provider: openai/)
  assert.match(plain, /providers: anthropic/)
  assert.match(plain, /model: gpt-6\.2-sol/)
  assert.match(plain, /effort: medium/)
  assert.match(plain, /idea-backend/)
  assert.match(plain, /github: public/)
  assert.doesNotMatch(plain, /bob/)
  assert.match(readFileSync(join(f.images, 'tpl-java-opencode.yaml'), 'utf8'), /effort: high/)
  assert.match(readFileSync(join(f.images, coordinator + '.yaml'), 'utf8'), /gpt-6-luna/)
  assert.deepEqual(f.read('projects').trim().split('\n'), [
    'https://github.com/lhanusov/keycloak-ai-environment.git', 'https://github.com/keycloak/keycloak.git'
  ])
  assert.doesNotMatch(f.read('.local/share/keycloak-ai-environment/workspace/orca.yaml'), /keycloak-dev|keycloak-private/)
  assert.match(f.read('.local/share/keycloak-ai-environment/keycloak/orca.yaml'), /keycloak-dev/)
  assert.equal(existsSync(join(f.images, 'tpl-worker-private.yaml')), false)
  assert.doesNotMatch(plain, /skills:|repos:|coordinator:/)
  assert.match(f.read('proposed'), /drivers: .*orca: .*destroy: true/)
  const args = f.read('created')
  assert.match(args, /--workspace\nid:linked\n--provider\nopencode\n--trigger\n0 9 \* \* 1-5/)
  assert.match(args, /--disabled/)
  assert.match(args, /destroy_instance/)
  assert.match(args, /Human review/)
  assert.match(args, /Report only/)
  assert.doesNotMatch(args, /Draft PR authorized/)
  assert.doesNotMatch(args, /private-triage/)
  const again = f.run()
  assert.equal(again.status, 0, again.stderr)
  assert.equal(f.read('created'), args)
  assert.deepEqual(f.read('calls').split('\n').filter(line => line.startsWith('build ')),
    [`build tpl-opencode tpl-opencode-orca tpl-java-opencode tpl-java-orca tpl-keycloak-opencode ${worker} ${coordinator}`])
  writeFileSync(join(f.home, 'stale'), 'tpl-opencode-orca')
  assert.equal(f.run().status, 0)
  assert.match(f.read('calls'), /build tpl-opencode-orca tpl-keycloak-orca/)
  const edited = { ...JSON.parse(f.read('saved').split('\n')[0]), enabled: true, prompt: 'My custom task' }
  writeFileSync(join(f.home, 'saved'), JSON.stringify(edited))
  assert.match(f.run().stderr, /configuration differs/)
  assert.deepEqual(JSON.parse(f.read('saved')), edited)
})

test('a skipped account repair or a ChatGPT default cannot lock in the provider', t => {
  const f = laptop(t)
  const provider = join(f.config, 'settings.yaml')
  const incomplete = f.run('openai\npublic\n\ny\n', { INCOMPLETE: 'incomplete' })
  assert.notEqual(incomplete.status, 0)
  assert.match(f.read('calls'), /account add openai/)
  assert.match(incomplete.stderr, /openai/)
  assert.equal(existsSync(provider), false)
  const incompatible = f.run('both\npublic\n\ny\n', { CHATGPT: 'yes' })
  assert.notEqual(incompatible.status, 0)
  assert.match(incompatible.stderr, /OpenAI API key/)
  assert.equal(existsSync(provider), false)
  assert.doesNotMatch(f.read('calls'), /templates new|build |account default/)
  const retry = f.run('anthropic\npublic\n\ny\n', { CHATGPT: 'yes' })
  assert.equal(retry.status, 0, retry.stderr)
  assert.match(readFileSync(provider, 'utf8'), /provider: anthropic/)
})

test('a declined build blocks registration until all required templates are current', t => {
  const f = laptop(t)
  const missing = f.run('openai\npublic\n\ny\n', { DECLINE_BUILD: 'yes' })
  assert.notEqual(missing.status, 0)
  assert.match(missing.stderr, /tpl-opencode/)
  writeFileSync(join(f.home, 'built'), '')
  writeFileSync(join(f.home, 'stale'), worker)
  const stale = f.run('y\n', { DECLINE_BUILD: 'yes' })
  assert.notEqual(stale.status, 0)
  assert.match(stale.stderr, /tpl-worker-keycloak/)
  assert.doesNotMatch(f.read('calls'), /mcp setup/)
  assert.equal(existsSync(join(f.home, 'created')), false)
  const retry = f.run('y\n')
  assert.equal(retry.status, 0, retry.stderr)
  assert.match(retry.stdout, /Created a paused/)
})

test('incomplete workspace discovery stops registration and setup resumes safely', t => {
  const f = laptop(t)
  assert.match(f.run('anthropic\npublic\n\n', { DECLINE: 'yes' }).stderr, /isx mcp setup/)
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

test('Bob works as the OpenCode provider and private access requires a different account', t => {
  const f = laptop(t)
  assert.match(f.run('ibm-bob\npublic\npublic\n').stderr, /separate private account/)
  assert.equal(existsSync(join(f.config, 'settings.yaml')), false)
  const result = f.run('ibm-bob\npublic\nrestricted\ny\n')
  assert.equal(result.status, 0, result.stderr)
  const base = readFileSync(join(f.images, 'tpl-opencode.yaml'), 'utf8')
  assert.match(base, /provider: ibm-bob/)
  assert.match(base, /model: premium/)
  assert.match(base, /- opencode-ibm-bob/)
  assert.match(base, /default-action: opencode/)
  assert.doesNotMatch(base, /restricted|effort:|auto-approve/)
  assert.match(f.read('.config/incus-spawn/tools/opencode-ibm-bob.yaml'), /opencode-ibm-bob-0\.6\.0\.tgz/)
  assert.match(f.read('created'), /"model":"ibm-bob\/premium"/)
  const priv = readFileSync(join(f.images, 'tpl-keycloak-private.yaml'), 'utf8')
  assert.match(priv, /github: restricted/)
  assert.match(priv, /keycloak-private\.git/)
  assert.match(readFileSync(join(f.images, 'tpl-worker-private.yaml'), 'utf8'), /parent: tpl-keycloak-private/)
  assert.match(f.read('projects'), /github\.com\/keycloak\/keycloak-private\.git/)
  assert.match(f.read('.local/share/keycloak-ai-environment/keycloak-private/orca.yaml'), /keycloak-private/)
  assert.doesNotMatch(f.read('.local/share/keycloak-ai-environment/workspace/orca.yaml'), /keycloak-private/)
  assert.match(readFileSync(join(f.images, coordinator + '.yaml'), 'utf8'), /tpl-worker-private/)
})

test('custom workers and scenarios default to review and require explicit draft publication', t => {
  const f = laptop(t)
  const first = f.run('openai\npublic\n\ny\n')
  assert.equal(first.status, 0, first.stderr)
  const scenario = join(f.config, 'scenarios/example.yaml')
  const spec = 'name: Example\nworker: tpl-worker-java\n'
  writeFileSync(join(f.config, 'workers/tpl-worker-java.yaml'), 'name: tpl-worker-java\nparent: tpl-java-opencode\n')
  writeFileSync(join(f.config, 'scenarios/example.md'), 'Check a build.')
  writeFileSync(scenario, spec)
  const second = f.run()
  assert.equal(second.status, 0, second.stderr)
  const job = (name = 'Example') => f.read('saved').trim().split('\n').map(JSON.parse).find(j => j.name === name)
  assert.match(job().prompt, /Human review/)
  assert.match(job().prompt, /"template":"tpl-worker-java"/)
  writeFileSync(scenario, spec + 'mode: draft-pr\n')
  assert.notEqual(f.run().status, 0)
  assert.match(job().prompt, /Human review/)
  writeFileSync(scenario, spec + 'mode: draft-pr\nrepository: example/project\n')
  const edited = f.run()
  assert.equal(edited.status, 0, edited.stderr)
  assert.match(job().prompt, /Draft PR authorized only for example\/project/)
  assert.equal(job().enabled, false)
  assert.equal(f.read('saved').trim().split('\n').length, 3)
  const enabled = f.read('saved').trim().split('\n').map(JSON.parse).map(j => JSON.stringify({ ...j, enabled: true }))
  writeFileSync(join(f.home, 'saved'), enabled.join('\n') + '\n')
  rmSync(scenario)
  rmSync(join(f.config, 'scenarios/keycloak-smoke.yaml'))
  const removed = f.run()
  assert.equal(removed.status, 0, removed.stderr)
  assert.equal(job().enabled, false)
  assert.equal(job('Keycloak worker smoke test').enabled, false)
  assert.equal(job('Keycloak build instructions').enabled, true)
})
