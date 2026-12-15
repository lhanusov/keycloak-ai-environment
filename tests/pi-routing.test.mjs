import assert from 'node:assert/strict'
import test from 'node:test'
import { createRoutingExtension } from '../config/pi-router.js'

const report = { provider: 'openai', id: 'luna', reasoning: true, contextWindow: 100000 }
const general = { provider: 'openai', id: 'sol', reasoning: true, contextWindow: 100000 }
const review = { provider: 'openai', id: 'astra', reasoning: true, contextWindow: 100000 }
const other = { provider: 'anthropic', id: 'sonnet', reasoning: true, contextWindow: 500000 }

function fixture({ cli = [], isPrivate = false, entries = [], mode = 'interactive' } = {}) {
  const models = [report, general, review, other]
  const handlers = new Map()
  const providers = new Map()
  const registered = new Map()
  const sent = []
  let approved = []
  let selected = general
  let selectedEffort = 'medium'
  let virtual
  for (const id of ['openai', 'anthropic']) {
    providers.set(id, { id, streamSimple(model, context, options) {
      sent.push({ model, context, options })
    } })
  }
  const map = {
    providers: ['openai', 'anthropic'],
    models: {
      openai: {
        report: { model: 'luna', effort: 'low' },
        general: { model: 'sol', effort: 'medium' },
        development: { model: 'sol', effort: 'medium' },
        complex: { model: 'sol', effort: 'high' },
        architecture: { model: 'astra', effort: 'high' }
      },
      anthropic: { general: { model: 'sonnet', effort: 'medium' } }
    }
  }
  const ctx = {
    mode,
    cwd: '/home/agentuser/sandbox',
    modelRegistry: {
      getAvailable: () => models,
      find: (provider, id) => [virtual, ...models].find(model => model.provider === provider && model.id === id),
      getModelsOfType: type => type === 'chat' ? models : [],
      getRegisteredNativeProvider: id => registered.get(id),
      getProvider: id => registered.get(id) ?? providers.get(id)
    },
    sessionManager: {
      getEntries: () => entries,
      appendCustomEntry: (customType, data) => entries.push({ type: 'custom', customType, data })
    },
    get model() { return selected },
    get thinkingLevel() { return selectedEffort }
  }
  const install = createRoutingExtension({
    cli,
    readPolicy: () => map,
    readPrivateProviders: () => approved,
    privateInstance: () => isPrivate
  })
  install({
    registerVirtualModel: spec => { virtual = spec },
    registerProvider: spec => registered.set(spec.id, spec),
    setModel: async model => { selected = model },
    setThinkingLevel: effort => { selectedEffort = effort },
    registerCommand() {},
    on: (name, handler) => handlers.set(name, handler)
  })
  return {
    ctx, entries, models, sent,
    approve(value) { approved = value },
    event: (name, event) => handlers.get(name)(event, ctx),
    select(model, effort) {
      selected = model
      selectedEffort = effort
      return handlers.get('model_select')({ model }, ctx)
    },
    route(prompt, rest = {}) {
      return virtual.route({ reason: 'user', messages: [{ role: 'user', content: prompt }], ...rest }, ctx)
    },
    send: (model, messages = [], reasoning = 'medium', fetch = () => true) =>
      registered.get(model.provider).streamSimple(model, { messages }, { reasoning, fetch })
  }
}

test('Auto selects available model roles, keeps related requests and reacts to context size', async () => {
  const f = fixture()
  await f.event('session_start', { reason: 'startup' })
  assert.equal(f.ctx.model.id, 'auto')
  const quick = f.route('What is this?')
  assert.deepEqual([quick.model, quick.thinkingLevel], [report, 'low'])
  const complex = f.route('Debug a race condition', { state: quick.state })
  assert.deepEqual([complex.model, complex.thinkingLevel], [general, 'high'])
  const related = f.route('What about the second one?', { state: complex.state })
  assert.deepEqual([related.model, related.thinkingLevel], [general, 'high'])
  const architecture = f.route('Review the code', { state: complex.state })
  assert.deepEqual([architecture.model, architecture.thinkingLevel], [review, 'high'])
  assert.equal(f.route('x'.repeat(210000)).model, other)
  f.models.splice(f.models.indexOf(general), 1)
  const secondary = f.route('Apply the narrow regression fix')
  assert.equal(secondary.model, other)
  f.models.push(general)
  assert.equal(f.route('Also handle the next case', { state: secondary.state }).model, other)
})

test('Auto pins continuations and retries and refuses a vanished route', async () => {
  const f = fixture()
  await f.event('session_start', { reason: 'startup' })
  const { state } = f.route('Debug the regression')
  f.event('agent_start', {})
  f.send(general, [], 'high')
  for (const reason of ['continuation', 'retry', 'user', 'direct']) {
    const followUp = f.route('Review the code', { reason, state })
    assert.deepEqual([followUp.model, followUp.thinkingLevel], [general, 'high'])
  }
  assert.throws(() => f.send(review, [], 'high'), /Model or thinking changed/)
  f.models.splice(f.models.indexOf(general), 1)
  assert.throws(() => f.route('Still debugging', { reason: 'retry', state }), /current model.+unavailable/i)
  assert.equal(f.sent.length, 1)
})

test('fresh Auto selection honors explicit models, noninteractive runs and resumed preferences', async () => {
  for (const f of [
    fixture({ cli: ['--model=openai/sol', '--thinking', 'high'] }),
    fixture({ mode: 'print' }),
    fixture({ entries: [{ type: 'message', message: { role: 'user', content: 'Keep my model' } }] })
  ]) {
    await f.event('session_start', { reason: 'startup' })
    assert.equal(f.ctx.model, general)
    f.send(general, [], 'high')
    assert.equal(f.sent[0].options.reasoning, 'high')
  }
})

test('manual model changes are deferred through tool calls and Pi retries', async () => {
  const f = fixture({ mode: 'print' })
  await f.event('session_start', { reason: 'startup' })
  f.event('agent_start', {})
  f.send(general)
  await f.select(review, 'high')
  assert.equal(f.ctx.model, general)
  assert.equal(f.ctx.thinkingLevel, 'medium')
  f.event('agent_start', {})
  f.send(general)
  await f.event('agent_settled', {})
  assert.equal(f.ctx.model, review)
  assert.equal(f.ctx.thinkingLevel, 'high')
})

test('an unsupported explicit CLI thinking level is rejected before dispatch', async () => {
  const f = fixture({ cli: ['--model', 'openai/sol', '--thinking', 'max'], mode: 'print' })
  await f.event('session_start', { reason: 'startup' })
  f.event('agent_start', {})
  assert.throws(() => f.send(general, [], 'high'), /does not support the requested thinking level/)
  assert.equal(f.sent.length, 0)
})

test('private approvals are checked for Auto, manual requests, summaries and retries', async () => {
  const f = fixture({ isPrivate: true })
  await f.event('session_start', { reason: 'startup' })
  assert.throws(() => f.route('hello'), /No approved provider/)
  assert.throws(() => f.send(general), /Private context blocked/)
  f.approve(['openai'])
  const { state } = f.route('Debug this')
  f.send(general)
  assert.equal(f.sent[0].options.maxRetries, 0)
  assert.equal(await f.sent[0].options.fetch('synthetic'), true)
  f.approve(['anthropic'])
  await assert.rejects(f.sent[0].options.onPayload({}), /Private context blocked/)
  await assert.rejects(f.sent[0].options.fetch('synthetic retry'), /Private context blocked/)
  assert.throws(() => f.route('retry', { reason: 'retry', state }), /Private context blocked/)
  assert.throws(() => f.route('summarize', { reason: 'direct', previous: { model: general } }), /Private context blocked/)
  assert.throws(() => f.send(general), /Private context blocked/)
  assert.equal(f.sent.length, 1)
})

test('a tool result marks the session private across a resume and leaves separate sessions public', async () => {
  const f = fixture()
  f.approve(['anthropic'])
  await f.event('session_start', { reason: 'startup' })
  f.send(general)
  f.event('tool_result', { toolName: 'fetch', details: { private: true }, content: 'Fixture' })
  assert.throws(() => f.send(general), /Private context blocked/)
  const resumed = fixture({ entries: f.entries })
  await resumed.event('session_start', { reason: 'resume' })
  assert.throws(() => resumed.send(general), /Private context blocked/)
  assert.equal(resumed.sent.length, 0)
  const unrelated = fixture()
  await unrelated.event('session_start', { reason: 'startup' })
  unrelated.send(general)
  assert.equal(unrelated.sent.length, 1)
})
