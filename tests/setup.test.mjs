import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { spawnSync } from 'node:child_process'
import { chmodSync, chownSync, cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'

const worker = 'tpl-keycloak-opencode'
const coordinator = 'tpl-keycloak-orca'
const names = ['tpl-keycloak-base', worker, coordinator]
const shell = '#!/bin/sh\n'
const recipe = shell + 'exit 0\n'

function laptop(t) {
  const root = mkdtempSync(join(tmpdir(), 'keycloak-setup-test-'))
  t.after(() => rmSync(root, { recursive: true, force: true }))
  const home = join(root, 'home')
  const bin = join(root, 'bin')
  const repo = join(root, 'release')
  const log = join(root, 'calls')
  for (const dir of [bin, home, repo]) mkdirSync(dir)
  for (const path of ['setup.sh', 'scripts', 'templates', 'examples', 'prompts']) {
    cpSync(new URL('../' + path, import.meta.url), join(repo, path), { recursive: true })
  }
  const report = join(repo, 'scripts/keycloak-private-triage.sh')
  writeFileSync(report, '#!/bin/bash\necho fixture\n')
  function stub(name, body) {
    writeFileSync(join(bin, name), body, { mode: 0o755 })
  }
  stub('uname', shell + 'case "$1" in -s) echo Linux;; -m) echo x86_64;; esac\n')
  stub('id', shell + 'echo incus-admin\n')
  stub('orca-ide', shell + 'exit 0\n')
  stub('curl', shell + 'echo "Unexpected network download" >&2; exit 1\n')
  stub('git', shell + `
if [ "$1" = clone ]; then
  for dest do :; done
  /usr/bin/git init -q "$dest"
  /usr/bin/git -C "$dest" remote add origin https://github.com/keycloak/keycloak.git
else exec /usr/bin/git "$@"; fi
`)
  stub('isx', `#!${process.execPath}
const fs = require('node:fs');
const args = process.argv.slice(2), [cmd, sub, ...rest] = args;
const config = process.env.HOME + '/.config/incus-spawn', images = config + '/images';
const log = msg => fs.appendFileSync(process.env.CALLS, msg + '\\n');
if (cmd === 'init') {
  fs.mkdirSync(images, {recursive:true}); fs.writeFileSync(config + '/.init-complete', '8');
} else if (cmd === 'templates' && sub === 'new') {
  fs.copyFileSync(rest[2], images + '/' + rest[0] + '.yaml'); log('import ' + rest[0]);
} else if (cmd === 'templates' && sub === 'list') {
  console.log(JSON.stringify(fs.readdirSync(images).filter(f => f.endsWith('.yaml')).map(f => ({
    name:f.slice(0,-5), built:fs.existsSync(images + '/' + f + '.built'),
  }))));
} else if (cmd === 'build') {
  for (const n of args.slice(1)) fs.writeFileSync(images + '/' + n + '.yaml.built', '');
  log(args.join(' '));
} else if (cmd === 'mcp' && sub === 'setup') {
  fs.writeFileSync(config + '/mcp.yaml', process.env.APPROVAL || ''); log('approval');
} else if (cmd === 'mcp' && !sub) {
  require('node:readline').createInterface({input:process.stdin}).on('line', line => {
    const msg = JSON.parse(line);
    if (msg.method === 'initialize') console.log(JSON.stringify({id:msg.id,result:{serverInfo:{name:'isx'}}}));
    if (msg.method === 'tools/call') {
      const approved = fs.readFileSync(config + '/mcp.yaml','utf8').split(',');
      console.log(JSON.stringify({id:msg.id,result:{structuredContent:{templates:approved.map(template => ({template,built:true}))}}}));
    }
  });
} else process.exit(33);
`)
  writeFileSync(log, '')
  const manifest = join(repo, 'scripts/bundle-assets.tsv')
  const digest = createHash('sha256').update(recipe).digest('hex')
  writeFileSync(manifest, digest + '\thttps://example.invalid/recipe\tshared/isx-orca-recipe\n')
  const recipePath = join(home, '.local/bin/isx-orca-recipe')
  mkdirSync(join(home, '.local/bin'), { recursive: true })
  writeFileSync(recipePath, recipe, { mode: 0o755 })
  const asUser = process.getuid() === 0 ? {uid:65534, gid:65534} : {}
  if (asUser.uid) for (const path of [root, home, join(home,'.local'), join(home,'.local/bin'), log]) chownSync(path, asUser.uid, asUser.gid)
  function run(args = [], approval = worker) {
    return spawnSync('bash', ['setup.sh', ...args], { cwd:repo, encoding:'utf8', ...asUser,
      timeout: 30_000, env:{...process.env, HOME:home, XDG_DATA_HOME:join(home,'.local/share'), CALLS:log, APPROVAL:approval, PATH:bin + ':' + process.env.PATH} })
  }
  return {run, home, repo, bin, stub, report, recipePath, manifest, calls:() => readFileSync(log,'utf8').trim().split('\n').filter(Boolean),
    images:join(home,'.config/incus-spawn/images'), project:join(home,'.local/share/keycloak-ai-environment/keycloak')}
}

test('sets up a coordinator that can delegate the private triage smoke test with only sandbox OpenCode', t => {
  const f = laptop(t)
  const result = f.run()
  assert.equal(result.status, 0, result.stderr)
  assert.deepEqual(f.calls(), [...names.map(n => 'import ' + n), 'build ' + names.join(' '), 'approval'])
  const workerConfig = readFileSync(join(f.images, worker + '.yaml'), 'utf8')
  assert.match(workerConfig, /provider: openai\s+model: gpt-6-luna\s+small-model: gpt-6-luna\s+effort: none/)
  const source = workerConfig.match(/source: (.+keycloak-private-triage\.sh)/)
  assert.ok(source, 'worker build includes the helper as a host resource')
  assert.equal(readFileSync(source[1].replace(/^~/, f.home),'utf8'),readFileSync(f.report,'utf8'))
  assert.match(workerConfig, /path: \/home\/agentuser\/\.local\/bin\/keycloak-private-triage/)
  const coord = readFileSync(join(f.images, coordinator + '.yaml'), 'utf8')
  assert.match(coord, /parent: tpl-keycloak-opencode/)
  assert.match(coord, /control-over: \[tpl-keycloak-opencode\]/)
  assert.match(readFileSync(join(f.project,'orca.yaml'),'utf8'), /create --from tpl-keycloak-orca/)
  assert.equal(existsSync(join(f.home, '.local/bin/opencode')), false)
  const again = f.run()
  assert.equal(again.status, 0, again.stderr)
  assert.equal(f.calls().filter(c => c === 'approval').length, 1)
  assert.equal(f.calls().filter(c => c.startsWith('build')).length, 1)
})

test('refuses missing worker approval and preserves locally edited templates', t => {
  const f = laptop(t)
  assert.match(f.run([], '').stderr, /approve|approval/i)
  const retry = f.run()
  assert.equal(retry.status, 0, retry.stderr)
  const custom = join(f.images, worker + '.yaml')
  writeFileSync(custom, '# user edits\n')
  assert.match(f.run().stderr, /local changes/)
  assert.equal(readFileSync(custom,'utf8'), '# user edits\n')
})

test('helper revisions rebuild the worker and its coordinator and preserve custom project recipes', t => {
  const f = laptop(t)
  const first = f.run()
  assert.equal(first.status, 0, first.stderr)
  writeFileSync(f.report, '#!/bin/bash\necho updated\n')
  const next = f.run()
  assert.equal(next.status, 0, next.stderr)
  assert.ok(f.calls().includes('build ' + worker + ' ' + coordinator))
  const recipeFile = join(f.project, 'orca.yaml')
  writeFileSync(recipeFile, '# my recipe\n')
  assert.notEqual(f.run().status, 0)
  assert.equal(readFileSync(recipeFile,'utf8'), '# my recipe\n')
})

test('rejects a downloaded host executable with a mismatching checksum', t => {
  const f = laptop(t)
  rmSync(f.recipePath)
  f.stub('curl', shell + 'while [ "$1" != -o ]; do shift; done; echo corrupt > "$2"\n')
  const result = f.run()
  assert.notEqual(result.status, 0)
  assert.match(result.stderr, /checksum|sha256|digest/i)
  assert.equal(existsSync(f.recipePath), false)
})

test('checking the release can run offline without creating host files', t => {
  const f = laptop(t)
  const result = f.run(['--check'])
  assert.equal(result.status, 0, result.stderr)
  assert.deepEqual(f.calls(), [])
  assert.equal(existsSync(f.images), false)
})

function onlineAssets(f, entries) {
  const downloads = join(f.repo, 'fixtures')
  mkdirSync(downloads)
  const rows = []
  for (const [releasePath, body] of Object.entries(entries)) {
    const asset = releasePath.replaceAll('/', '-')
    writeFileSync(join(downloads, asset), body)
    const hash = createHash('sha256').update(body).digest('hex')
    rows.push([hash, 'https://example.invalid/' + asset, releasePath].join('\t'))
  }
  writeFileSync(f.manifest, rows.join('\n') + '\n')
  f.stub('curl', shell + `for arg do
    case "$arg" in https://example.invalid/*) asset=$(basename "$arg");; esac
  done
  while [ "$1" != -o ]; do shift; done
  cp "$PWD/fixtures/$asset" "$2"\n`)
}

test('downloads verified Linux isx helpers, desktop and recipe into the user account', t => {
  const f = laptop(t)
  const isx = readFileSync(join(f.bin,'isx'),'utf8')
  rmSync(join(f.bin,'isx')); rmSync(join(f.bin,'orca-ide')); rmSync(f.recipePath)
  onlineAssets(f, {'linux-x64/isx':isx, 'linux-x64/isx-proxy':recipe,
    'linux-x64/git-remote-isx':recipe, 'linux-x64/Orca.AppImage':recipe,'shared/isx-orca-recipe':recipe})
  const result = f.run()
  assert.equal(result.status, 0, result.stderr)
  for (const name of ['isx','isx-proxy','git-remote-isx','isx-orca-recipe'])
    assert.ok(existsSync(join(f.home,'.local/bin',name)), name)
  assert.ok(existsSync(join(f.home,'.local/share/keycloak-ai-environment/Orca.AppImage')))
  assert.equal(existsSync(join(f.home,'.local/bin/opencode2')), false)
})

test('downloads the Apple Silicon VM helper and copies the signed app from its disk image', t => {
  const f = laptop(t)
  const isx = readFileSync(join(f.bin,'isx'),'utf8')
  rmSync(join(f.bin,'isx')); rmSync(f.recipePath)
  f.stub('uname', shell + 'case "$1" in -s) echo Darwin;; -m) echo arm64;; esac\n')
  f.stub('sw_vers', shell + 'echo 15.5.0\n')
  f.stub('hdiutil', shell + `
if [ "$1" = attach ]; then
  while [ "$1" != -mountpoint ]; do shift; done
  mkdir "$2/Orca.app"; echo signed-app > "$2/Orca.app/contents"
else echo detach >> "$CALLS"; fi\n`)
  f.stub('ditto', shell + 'cp -R "$1" "$2"\n')
  onlineAssets(f, {'macos-arm64/isx':isx, 'macos-arm64/isx-proxy':recipe,'macos-arm64/isx-vm':recipe,
    'macos-arm64/git-remote-isx':recipe, 'macos-arm64/Orca.dmg':recipe,'shared/isx-orca-recipe':recipe})
  const result = f.run()
  assert.equal(result.status, 0, result.stderr)
  assert.ok(existsSync(join(f.home,'.local/bin/isx-vm')))
  if (!existsSync('/Applications/Orca.app')) {
    assert.equal(readFileSync(join(f.home,'Applications/Orca.app/contents'),'utf8'), 'signed-app\n')
    assert.ok(f.calls().includes('detach'))
  }
})

test('the offline check catches a missing automation prompt', t => {
  const f = laptop(t)
  rmSync(join(f.repo, 'prompts/coordinator.txt'))
  const result = f.run(['--check'])
  assert.notEqual(result.status, 0)
  assert.match(result.stderr, /coordinator\.txt/)
})

test('Orca can invoke the installed recipe with the limited PATH of a desktop shortcut', t => {
  const f = laptop(t)
  const setup = f.run()
  assert.equal(setup.status, 0, setup.stderr)
  const contents = readFileSync(join(f.project, 'orca.yaml'), 'utf8')
  const lifecycle = [...contents.matchAll(/^    (?:create|suspend|resume|destroy): (.+)$/gm)]
  assert.equal(lifecycle.length, 4)
  for (const [, command] of lifecycle) {
    const result = spawnSync('/bin/sh', ['-c', command], {encoding:'utf8', env:{HOME:f.home, PATH:'/usr/bin:/bin'}})
    assert.equal(result.status, 0, result.stderr)
  }
})

test('a developer SSH URL rewrite for GitHub also works with the dedicated Keycloak checkout', t => {
  const f = laptop(t)
  writeFileSync(join(f.home,'.gitconfig'), '[url "git@github.com:"]\n\tinsteadOf = https://github.com/\n')
  const result = f.run()
  assert.equal(result.status, 0, result.stderr)
})
