import assert from 'node:assert/strict'
import { execFileSync, spawn } from 'node:child_process'
import { once } from 'node:events'
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { createInterface } from 'node:readline'
import test from 'node:test'
import { fileURLToPath, pathToFileURL } from 'node:url'

const tool = fileURLToPath(new URL('../config/pi-coordinator.yaml', import.meta.url))
const driver = `
  const { createInterface } = await import('node:readline')
  const { default: coordinator } = await import(process.env.COORDINATOR_EXTENSION)
  const handlers = new Map()
  await coordinator({
    registerFlag() {},
    getFlag() { return process.env.AUTOMATED === '1' },
    on(name, handler) { handlers.set(name, handler) }
  })
  await handlers.get('session_start')()
  console.log('ready')
  const context = { ui: { notify: message => console.log(message) } }
  for await (const event of createInterface({ input: process.stdin })) {
    const result = await handlers.get(event)(null, context)
    console.log(result?.action || event)
  }
  await handlers.get('session_shutdown')()
`

test('coordinator excludes concurrent runs and releases on settle or process death', { timeout: 12000 }, async t => {
  const home = mkdtempSync(join(tmpdir(), 'Pi coordinator '))
  const extension = join(home, 'coordinator.mjs')
  const sessions = []
  t.after(async () => {
    for (const session of sessions) session.child.stdin.end()
    await Promise.all(sessions.map(session => session.exit))
    rmSync(home, { recursive: true, force: true })
  })
  writeFileSync(extension, execFileSync('yq', ['-r', '.files[0].content', tool]))

  function start(automated) {
    const child = spawn(process.execPath, ['--input-type=module', '-e', driver], {
      env: { ...process.env, HOME: home, COORDINATOR_EXTENSION: pathToFileURL(extension).href,
        AUTOMATED: automated ? '1' : '0' },
      stdio: ['pipe', 'pipe', 'pipe']
    })
    const lines = createInterface({ input: child.stdout })[Symbol.asyncIterator]()
    let stderr = ''
    child.stderr.on('data', chunk => { stderr += chunk })
    const session = {
      child,
      exit: once(child, 'close'),
      next: async () => (await lines.next()).value,
      stderr: () => stderr,
      async event(name) {
        child.stdin.write(name + '\n')
        return this.next()
      }
    }
    sessions.push(session)
    return session
  }

  const scheduled = start(true)
  assert.equal(await scheduled.next(), 'ready', scheduled.stderr())
  const blocked = start(true)
  assert.equal((await blocked.exit)[0], 75)
  assert.match(blocked.stderr(), /already has an active Pi run/)
  assert.equal(await scheduled.event('input'), 'input')
  assert.equal(await scheduled.event('agent_settled'), 'agent_settled')

  const human = start(false)
  assert.equal(await human.next(), 'ready', human.stderr())
  assert.equal(await human.event('input'), 'input')
  const blockedByHuman = start(true)
  assert.equal((await blockedByHuman.exit)[0], 75)
  human.child.kill('SIGKILL')
  assert.equal((await human.exit)[1], 'SIGKILL')
  execFileSync('flock', ['--wait', '2', join(home, '.local/state/keycloak-ai-environment/coordinator.lock'), 'true'])

  const next = start(true)
  assert.equal(await next.next(), 'ready', next.stderr())
})
