import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { chmodSync, cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'

function fixture(t) {
  const dir = mkdtempSync(join(tmpdir(), 'orca-team-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const root = join(dir, 'checkout with spaces')
  const bin = join(dir, 'bin')
  mkdirSync(bin)
  mkdirSync(join(root, 'scripts'), { recursive: true })
  for (const name of ['start-orca.sh', 'setup-orca.sh', 'install-bundled-tools.sh']) {
    cpSync(new URL('../scripts/' + name, import.meta.url), join(root, 'scripts', name))
  }
  const log = join(dir, 'commands.jsonl')
  const dataDir = join(dir, 'data')
  const env = { ...process.env, HOME: dir, KEYCLOAK_TEAM_BIN: bin, XDG_DATA_HOME: dataDir, PATH: bin + ':' + process.env.PATH }
  // Keep these contract tests local, including on machines which have Orca installed.
  function command(name, source) {
    const path = join(bin, name)
    writeFileSync(path, source)
    chmodSync(path, 0o755)
  }
  command('uname', '#!/bin/sh\necho Linux\n')
  command('opencode2', '#!/bin/sh\necho "opencode v2.5.1"\n')
  command('orca-ide', `#!${process.execPath}
require('node:fs').appendFileSync(${JSON.stringify(log)}, JSON.stringify(process.argv.slice(2)) + '\\n')
if (process.argv[2] === 'worktree') process.exit(Number(process.env.WORKTREE_CODE || '0'))
`)
  writeFileSync(join(root, 'scripts', 'demands.mjs'), 'process.stdout.write(process.env.DEMAND_PROMPT || "")')
  function run(script, overrides = {}) {
    return spawnSync('bash', [join(root, 'scripts', script)], { env: { ...env, ...overrides }, encoding: 'utf8' })
  }
  return {
    root, run, command, bin, home: dir, shortcut: join(dataDir, 'applications', 'keycloak-ai-environment.desktop'),
    commands: () => readFileSync(log, 'utf8').trim().split('\n').map((line) => JSON.parse(line)),
  }
}

test('empty demand list opens Orca without starting an agent', (t) => {
  const { run, commands } = fixture(t)
  const result = run('start-orca.sh')
  assert.equal(result.status, 0, result.stderr)
  assert.deepEqual(commands(), [['open', '--json']])
})

test('the release launcher reads demands with the bundled Node', (t) => {
  const { root, run, command, commands } = fixture(t)
  command('uname', '#!/bin/sh\ncase "$1" in -s) echo Linux;; -m) echo aarch64;; esac\n')
  command('node', '#!/bin/sh\nexit 42\n')
  const runtime = join(root, 'vendor/linux-arm64/runtime')
  mkdirSync(runtime, { recursive: true })
  symlinkSync(process.execPath, join(runtime, 'node'))
  const result = run('start-orca.sh', { DEMAND_PROMPT: 'Inspect the release.' })
  assert.equal(result.status, 0, result.stderr)
  assert.equal(commands().at(-1)[0], 'agent')
})

test('an extracted release opens as a folder and the coordinator receives one unmodified prompt', (t) => {
  const { root, run, commands } = fixture(t)
  const prompt = 'Review task "one".\nThen inspect task two.'
  const result = run('start-orca.sh', { DEMAND_PROMPT: prompt, WORKTREE_CODE: '1' })
  assert.equal(result.status, 0, result.stderr)
  assert.deepEqual(commands(), [
    ['open', '--json'],
    ['worktree', 'show', '--worktree', 'path:' + root, '--json'],
    ['repo', 'add', '--path', root, '--kind', 'folder', '--json'],
    ['agent', 'launch', '--agent', 'opencode2', '--worktree', 'path:' + root, '--focus', '--prompt', prompt],
  ])
})

test('a developer checkout opens as a Git project', (t) => {
  const { root, run, commands } = fixture(t)
  const init = spawnSync('git', ['init', '--quiet', root], { encoding: 'utf8' })
  assert.equal(init.status, 0, init.stderr)
  const result = run('start-orca.sh', { DEMAND_PROMPT: 'Report the revision.', WORKTREE_CODE: '1' })
  assert.equal(result.status, 0, result.stderr)
  assert.deepEqual(commands()[2], ['repo', 'add', '--path', root, '--kind', 'git', '--json'])
})

test('shortcut installation is repeatable and preserves existing customizations', (t) => {
  const { root, run, shortcut } = fixture(t)
  for (let i = 0; i < 2; i++) {
    const result = run('setup-orca.sh')
    assert.equal(result.status, 0, result.stderr)
  }
  assert.ok(existsSync(shortcut))
  assert.ok(readFileSync(shortcut, 'utf8').includes('"' + root + '/scripts/start-orca.sh"'))
  writeFileSync(shortcut, 'my launcher')
  assert.notEqual(run('setup-orca.sh').status, 0)
  assert.equal(readFileSync(shortcut, 'utf8'), 'my launcher')
})

test('an enabled demand reports when OpenCode 2 is unavailable', (t) => {
  const { run, command, commands } = fixture(t)
  command('opencode2', '#!/bin/sh\nexit 127\n')
  const result = run('start-orca.sh', { DEMAND_PROMPT: 'Inspect tests.' })
  assert.notEqual(result.status, 0)
  assert.match(result.stderr, /OpenCode 2.*setup\.sh/)
  assert.deepEqual(commands(), [['open', '--json']])
})

test('a user-installed macOS bundle can open Orca without CLI registration', (t) => {
  const { run, command, commands, home, bin } = fixture(t)
  command('uname', '#!/bin/sh\necho Darwin\n')
  const bundledBin = join(home, 'Applications/Orca.app/Contents/Resources/bin')
  mkdirSync(bundledBin, { recursive: true })
  cpSync(join(bin, 'orca-ide'), join(bundledBin, 'orca'))
  const result = run('start-orca.sh')
  assert.equal(result.status, 0, result.stderr)
  assert.deepEqual(commands(), [['open', '--json']])
})
