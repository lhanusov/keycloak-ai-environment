import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { chmodSync, chownSync, cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, renameSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'

const base = 'tpl-keycloak-base'
const standard = 'tpl-keycloak-opencode'
const bob = standard + '-bob'

function fixture(t) {
  const dir = mkdtempSync(join(tmpdir(), 'keycloak-setup-test-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const repo = join(dir, 'checkout')
  const bin = join(dir, 'bin')
  const log = join(dir, 'calls')
  mkdirSync(bin)
  mkdirSync(join(repo, 'scripts'), { recursive: true })
  for (const file of ['setup.sh', 'templates', 'scripts', 'demands.json']) {
    cpSync(new URL('../' + file, import.meta.url), join(repo, file), { recursive: true })
  }
  const home = join(dir, 'developer')
  mkdirSync(home)
  function executable(path, contents) {
    writeFileSync(path, contents)
    chmodSync(path, 0o755)
  }
  executable(join(repo, 'scripts/setup-orca.sh'), '#!/bin/sh\necho shortcut >> "$CALLS"\n')
  executable(join(bin, 'uname'), '#!/bin/sh\ncase "$1" in -s) echo Linux;; -m) echo x86_64;; esac\n')
  executable(join(bin, 'id'), '#!/bin/sh\necho incus-admin\n')
  executable(join(bin, 'curl'), '#!/bin/sh\necho "Unexpected network download" >&2; exit 1\n')
  executable(join(bin, 'orca-ide'), '#!/bin/sh\nexit 0\n')
  executable(join(bin, 'opencode2'), `#!${process.execPath}
const fs = require('node:fs');
const args = process.argv.slice(2);
if (args[0] === '--version') console.log('opencode v2.5.1');
else if (args[0] === 'debug') console.log(JSON.stringify([{ path: process.cwd() + '/opencode.json', info: JSON.parse(fs.readFileSync('opencode.json')) }]));
else if (args[0] === 'mcp' && args[1] === 'add') {
  fs.appendFileSync(process.env.CALLS, 'registered\\n');
  fs.writeFileSync('opencode.json', JSON.stringify({mcp: {servers: {isx: {type: 'local', command: args.slice(4)}}}}));
} else process.exit(1);
`)
  executable(join(bin, 'isx'), `#!${process.execPath}
const fs = require('node:fs');
const [command, sub, ...rest] = process.argv.slice(2);
const dir = process.env.HOME + '/.config/incus-spawn';
const policy = dir + '/mcp.yaml';
const images = dir + '/images';
const log = text => fs.appendFileSync(process.env.CALLS, text + '\\n');
if (command === 'init') {
  fs.mkdirSync(images, {recursive: true});
  fs.writeFileSync(dir + '/.init-complete', '8');
  log('init');
} else if (command === 'templates' && sub === 'new') {
  fs.copyFileSync(rest[2], images + '/' + rest[0] + '.yaml');
  log('import ' + rest[0]);
} else if (command === 'templates' && sub === 'list') {
  console.log(JSON.stringify(fs.readdirSync(images).filter(f => f.endsWith('.yaml')).map(f => ({
    name: f.slice(0, -5), built: fs.existsSync(images + '/' + f + '.built'),
  }))));
} else if (command === 'build') {
  for (const name of [sub, ...rest]) fs.writeFileSync(images + '/' + name + '.yaml.built', '');
  log('build ' + [sub, ...rest].join(' '));
} else if (command === 'mcp' && sub === 'config') {
  console.log(JSON.stringify({mcpServers: {isx: {command: process.argv[1], args: ['mcp']}}}));
} else if (command === 'mcp' && sub === 'setup') {
  log('approval');
  fs.writeFileSync(policy, process.env.APPROVED || '');
} else if (command === 'mcp' && !sub) {
  require('node:readline').createInterface({input: process.stdin}).on('line', line => {
    const {id} = JSON.parse(line);
    const templates = fs.readFileSync(policy, 'utf8').split(',').map(template => ({template, built:true}));
    if (id) console.log(JSON.stringify({id, result: id === 1 ? {serverInfo:{name:'isx'}} : {structuredContent:{templates}}}));
  });
} else process.exit(1);
`)
  writeFileSync(log, '')
  const identity = process.getuid() === 0 ? { uid: 65534, gid: 65534 } : {}
  if (identity.uid) for (const path of [dir, home, repo, log]) chownSync(path, identity.uid, identity.gid)
  function run(args, approval, overrides = {}) {
    return spawnSync('bash', ['setup.sh', ...args], {
      cwd: repo, encoding: 'utf8', ...identity,
      env: { ...process.env, HOME: home, CALLS: log, APPROVED: approval, PATH: bin + ':' + process.env.PATH, ...overrides },
    })
  }
  return { run, repo, bin, home, executable, images: join(home, '.config/incus-spawn/images'), calls: () => readFileSync(log, 'utf8').trim().split('\n') }
}

function bundle(t, platform = 'linux-x64') {
  const f = fixture(t)
  const vendor = join(f.repo, 'vendor', platform)
  mkdirSync(join(vendor, 'runtime'), { recursive: true })
  symlinkSync(process.execPath, join(vendor, 'runtime/node'))
  renameSync(join(f.bin, 'isx'), join(vendor, 'isx'))
  renameSync(join(f.bin, 'opencode2'), join(vendor, 'opencode'))
  renameSync(join(f.bin, 'orca-ide'), join(vendor, platform === 'macos-arm64' ? 'Orca.dmg' : 'Orca.AppImage'))
  for (const name of ['git-remote-isx', 'isx-proxy', ...(platform === 'macos-arm64' ? ['isx-vm'] : [])]) {
    f.executable(join(vendor, name), '#!/bin/sh\nexit 0\n')
  }
  // Expose system utilities, leaving the tools distributed in the bundle out of PATH.
  for (const name of ['bash', 'cat', 'chmod', 'cp', 'cut', 'dirname', 'grep', 'ln', 'mkdir', 'mktemp', 'mv', 'rm', 'rmdir', 'sed', 'sh', 'tr']) {
    const found = spawnSync('sh', ['-c', 'command -v "$1"', 'sh', name], { encoding: 'utf8' })
    assert.equal(found.status, 0, name)
    symlinkSync(found.stdout.trim(), join(f.bin, name))
  }
  return { ...f, vendor, run: (args, approval) => f.run(args, approval, { PATH: f.bin }) }
}

test('setup retries unfinished approval without rebuilding, registers once and preserves edited templates', t => {
  const { run, calls, images } = fixture(t)
  const args = ['--provider', 'both', '--with-bob']
  const incomplete = run(args, standard)
  assert.notEqual(incomplete.status, 0)
  assert.match(incomplete.stderr, /still need approval/)
  assert.deepEqual(calls(), ['init', 'import ' + base, 'import ' + standard, 'import ' + bob,
    'build ' + [base, standard, bob].join(' '), 'approval'])
  assert.match(readFileSync(join(images, standard + '.yaml'), 'utf8'), /providers: anthropic/)
  const retry = run(args, [standard, bob].join(','))
  assert.equal(retry.status, 0, retry.stderr)
  assert.deepEqual(calls().slice(-3), ['approval', 'registered', 'shortcut'])
  const before = calls()
  const repeated = run(args, '')
  assert.equal(repeated.status, 0, repeated.stderr)
  assert.deepEqual(calls(), [...before, 'shortcut'])
  writeFileSync(join(images, standard + '.yaml'), '# local edits\n')
  assert.match(run(args, '').stderr, /has local changes/)
  assert.equal(readFileSync(join(images, standard + '.yaml'), 'utf8'), '# local edits\n')
})

test('Bob-only setup builds the shared checkout and Bob worker without the standard model account', t => {
  const { run, images } = fixture(t)
  const result = run(['--provider', 'bob'], bob)
  assert.equal(result.status, 0, result.stderr)
  assert.deepEqual(readdirSync(images).filter(f => f.endsWith('.yaml')).sort(), [base, bob].map(n => n + '.yaml'))
})

test('a fresh Linux machine installs its bundled host tools with no host Node or network installer', t => {
  const { run, home } = bundle(t)
  const result = run([], standard)
  assert.equal(result.status, 0, result.stderr)
  for (const name of ['isx', 'isx-proxy', 'git-remote-isx', 'opencode', 'opencode2']) {
    assert.ok(existsSync(join(home, '.local/bin', name)), name)
  }
  assert.ok(existsSync(join(home, '.local/share/keycloak-ai-environment/Orca.AppImage')))
  const repeated = run([], standard)
  assert.equal(repeated.status, 0, repeated.stderr)
})

test('the release can check demands with its own Node before installing anything', t => {
  const { run, calls, home } = bundle(t)
  const result = run(['--check'], '')
  assert.equal(result.status, 0, result.stderr)
  assert.match(result.stdout, /2 demand\(s\) validated, 1 enabled/)
  assert.deepEqual(calls(), [''])
  assert.equal(existsSync(join(home, '.local/bin')), false)
})

test('a bundled setup preserves an existing OpenCode v1 executable', t => {
  const { run, home, bin, executable } = bundle(t)
  const legacy = '#!/bin/sh\necho 1.17.0\n'
  executable(join(bin, 'opencode'), legacy)
  const result = run([], standard)
  assert.equal(result.status, 0, result.stderr)
  assert.equal(readFileSync(join(bin, 'opencode'), 'utf8'), legacy)
  assert.equal(existsSync(join(home, '.local/bin/opencode')), false)
  assert.ok(existsSync(join(home, '.local/bin/opencode2')))
})

test('a missing bundled executable fails before any online installer can run', t => {
  const { run, vendor } = bundle(t)
  rmSync(join(vendor, 'isx'))
  const result = run([], standard)
  assert.notEqual(result.status, 0)
  assert.match(result.stderr, /Missing bundled executable: .*\/linux-x64\/isx/)
  assert.doesNotMatch(result.stderr, /Unexpected network download/)
})

test('a bundled install leaves a conflicting user tool link alone', t => {
  const { run, home } = bundle(t)
  const bin = join(home, '.local/bin')
  mkdirSync(bin, { recursive: true })
  const path = join(bin, 'isx-proxy')
  const original = join(home, 'my-proxy')
  writeFileSync(original, 'user-owned proxy')
  symlinkSync(original, path)
  const result = run([], standard)
  assert.notEqual(result.status, 0)
  assert.match(result.stderr, /Another file already occupies .*isx-proxy/)
  assert.equal(readFileSync(path, 'utf8'), 'user-owned proxy')
})

test('a macOS bundle installs the VM helper and copies the mounted Orca app', t => {
  const { run, home, bin, executable, calls } = bundle(t, 'macos-arm64')
  executable(join(bin, 'uname'), '#!/bin/sh\ncase "$1" in -s) echo Darwin;; -m) echo arm64;; esac\n')
  executable(join(bin, 'sw_vers'), '#!/bin/sh\necho 15.5.0\n')
  executable(join(bin, 'hdiutil'), `#!${process.execPath}
const fs = require('node:fs'), path = require('node:path');
const args = process.argv.slice(2);
if (args[0] === 'attach' && args.at(-1).endsWith('/Orca.dmg')) {
  const app = path.join(args[args.indexOf('-mountpoint') + 1], 'Orca.app');
  fs.mkdirSync(app); fs.writeFileSync(path.join(app, 'app-file'), 'original app');
} else if (args[0] === 'detach') {
  fs.rmSync(args[1], { recursive:true }); fs.appendFileSync(process.env.CALLS, 'detached\\n');
} else process.exit(1);
`)
  executable(join(bin, 'ditto'), '#!/bin/sh\ncp -R "$1" "$2"\n')
  const result = run([], standard)
  assert.equal(result.status, 0, result.stderr)
  assert.ok(existsSync(join(home, '.local/bin/isx-vm')))
  // A laptop with a system-installed app reuses it.
  if (!existsSync('/Applications/Orca.app')) {
    assert.equal(readFileSync(join(home, 'Applications/Orca.app/app-file'), 'utf8'), 'original app')
    assert.ok(calls().includes('detached'))
    assert.deepEqual(readdirSync(join(home, 'Applications')), ['Orca.app'])
  }
})
