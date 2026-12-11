import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { chmodSync, cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import test from 'node:test'

const prompt = 'Start one fresh worker.\nWait for the worker’s report.'
const workspaceId = 'kc::/home/agentuser/Keycloak worktree'
const environment = 'Coordinator VM'

function fixture(t) {
  const home = mkdtempSync(join(tmpdir(), 'orca-automation-'))
  t.after(() => rmSync(home, { recursive: true, force: true }))
  const root = join(home, 'environment with spaces')
  const script = join(root, 'scripts', 'setup-orca.sh')
  const bin = join(home, 'bin')
  const commandsFile = join(home, 'calls.jsonl')
  const savedFile = join(home, 'automations.json')
  mkdirSync(bin)
  mkdirSync(dirname(script), { recursive: true })
  mkdirSync(join(root, 'prompts'))
  cpSync(new URL('../scripts/setup-orca.sh', import.meta.url), script)
  writeFileSync(join(root, 'prompts/coordinator.txt'), prompt + '\n')
  writeFileSync(savedFile, '[]')
  function executable(name, source) {
    const path = join(bin, name)
    writeFileSync(path, source)
    chmodSync(path, 0o755)
  }
  executable('uname', '#!/bin/sh\necho Linux\n')
  executable('orca-ide', `#!${process.execPath}
const fs = require('node:fs')
const args = process.argv.slice(2)
const arg = name => args[args.indexOf('--' + name) + 1]
const command = args.slice(0, 2).join(' ')
const saved = JSON.parse(fs.readFileSync(process.env.SAVED))
fs.appendFileSync(process.env.CALLS, JSON.stringify(args) + '\\n')
let result
if (command === 'environment show') {
  result = { environment: { id: 'env-1', source: process.env.SOURCE || 'ephemeral-vm' } }
} else if (command === 'worktree show' && process.env.DISCONNECTED !== '1') {
  result = { worktree: { id: process.env.WORKSPACE_ID } }
} else if (command === 'automations list') {
  result = { automations: saved }
} else if (command === 'automations create') {
  const automation = { id: 'automation-1', workspaceMode: 'existing', workspaceId: process.env.WORKSPACE_ID, name: arg('name'),
    prompt: arg('prompt'), agentId: arg('provider'), enabled: !args.includes('--disabled') }
  saved.push(automation)
  fs.writeFileSync(process.env.SAVED, JSON.stringify(saved))
  result = { automation }
} else process.exit(2)
console.log(JSON.stringify({ ok: true, result }))
`)
  function run(args = [environment, 'branch:coordinator'], extraEnv = {}) {
    return spawnSync('bash', [script, ...args], {
      encoding: 'utf8',
      env: { ...process.env, HOME: home, XDG_STATE_HOME: join(home, 'state'), XDG_DATA_HOME: join(home, 'data'),
        PATH: bin + ':' + process.env.PATH, WORKSPACE_ID: workspaceId, SAVED: savedFile, CALLS: commandsFile, ...extraEnv }
    })
  }
  return {
    run, savedFile,
    commands: () => existsSync(commandsFile) ? readFileSync(commandsFile, 'utf8').trimEnd().split('\n').map(JSON.parse) : []
  }
}

test('registers a paused weekday OpenCode automation on the coordinator server', t => {
  const { run, commands } = fixture(t)
  const result = run([environment, 'branch:coordinator', 'Europe/Prague'])
  assert.equal(result.status, 0, result.stderr)
  const calls = commands()
  const create = calls.find(args => args.slice(0, 2).join(' ') === 'automations create')
  assert.ok(create, 'created an Orca automation')
  for (const [name, value] of Object.entries({ environment: 'env-1', provider: 'opencode', workspace: 'id:' + workspaceId,
    trigger: 'weekdays', time: '09:00', timezone: 'Europe/Prague', prompt })) {
    assert.equal(create[create.indexOf('--' + name) + 1], value, name)
  }
  assert.ok(create.includes('--disabled'))
  assert.equal(create.includes('--reuse-session'), false)
  assert.match(result.stdout, /automation-1/)
})

test('rerunning preserves the user’s enabled schedule without creating a duplicate', t => {
  const { run, commands, savedFile } = fixture(t)
  assert.equal(run().status, 0)
  const saved = JSON.parse(readFileSync(savedFile))
  saved[0].enabled = true
  writeFileSync(savedFile, JSON.stringify(saved))
  assert.equal(run().status, 0)
  assert.equal(commands().filter(args => args.slice(0, 2).join(' ') === 'automations create').length, 1)
  assert.deepEqual(JSON.parse(readFileSync(savedFile)), saved)
})

test('a conflicting saved prompt is preserved and reported', t => {
  const { run, savedFile } = fixture(t)
  assert.equal(run().status, 0)
  const saved = JSON.parse(readFileSync(savedFile))
  saved[0].prompt = 'my custom task'
  writeFileSync(savedFile, JSON.stringify(saved))
  const second = run()
  assert.notEqual(second.status, 0)
  assert.match(second.stderr, /already|existing/i)
  assert.deepEqual(JSON.parse(readFileSync(savedFile)), saved)
})

test('a non-recipe environment or unreachable workspace cannot receive the automation', t => {
  const { run, commands } = fixture(t)
  for (const overrides of [{ SOURCE: 'manual' }, { DISCONNECTED: '1' }]) {
    assert.notEqual(run(undefined, overrides).status, 0)
  }
  assert.equal(commands().some(args => args[0] === 'automations'), false)
})
