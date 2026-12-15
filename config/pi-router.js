import { existsSync, readFileSync } from 'node:fs'

const auto = { provider: 'keycloak', id: 'auto', name: 'Auto' }
const privateEntry = 'keycloak.private-context'
const privateRepository = /\bkeycloak-(?:poc-)?private\b/i
const thinking = ['off', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max']
const dispatchMethods = ['stream', 'streamSimple', 'fetchDeferred', 'cancelDeferred', 'generateImages', 'classify']

function textOf(content) {
  if (typeof content === 'string') return content
  if (Array.isArray(content)) return content.map(part => part.text || '').join('\n')
  return ''
}

function mentionsPrivate(messages) {
  return messages.some(message => message.private === true ||
    privateRepository.test(textOf(message.content) + ' ' + (message.toolName || '')))
}

function taskRole(messages, previousRole) {
  const users = messages.filter(message => message.role === 'user')
  const prompt = textOf(users.at(-1)?.content).trim()
  if (/\b(architect(?:ure)?|code review|review (?:the |this )?(?:code|pr|design)|design proposal)\b/i.test(prompt)) {
    return 'architecture'
  }
  if (/\b(debug|root cause|regression|race condition|deadlock|complex|investigate)\b/i.test(prompt)) {
    return 'complex'
  }
  if (/\b(implement|refactor|write|build|develop|change|add|fix)\b/i.test(prompt)) return 'development'
  if (/^(and |also |continue\b|what about\b|yes\b|go ahead\b)/i.test(prompt)) return previousRole || 'general'
  if (prompt.length < 250 && /\b(explain|summari[sz]e|what|why|when|how|quick)\b/i.test(prompt)) return 'report'
  return 'general'
}

function effortAvailable(model, effort) {
  if (!thinking.includes(effort)) return false
  if (effort === 'off') return model.thinkingLevelMap?.off !== null
  if (!model.reasoning || model.thinkingLevelMap?.[effort] === null) return false
  return (effort !== 'xhigh' && effort !== 'max') || model.thinkingLevelMap?.[effort] !== undefined
}

function modelKey(model) {
  return model.provider + '/' + model.id
}

export function createRoutingExtension({
  readPolicy = () => JSON.parse(readFileSync('/etc/keycloak-ai/pi-policy.json', 'utf8')),
  privateInstance = () => existsSync('/etc/keycloak-ai/pi-private'),
  readPrivateProviders = () => JSON.parse(readFileSync('/mnt/keycloak-ai-policy/providers.json', 'utf8')),
  cli = process.argv.slice(2)
} = {}) {
  return function configure(pi) {
    const installed = new Map()
    let inRun = false
    let activeDispatch
    let activeSelection
    let deferredSelection
    let restoringSelection = false
    const flags = cli.slice(0, cli.includes('--') ? cli.indexOf('--') : cli.length)
    const explicit = flags.some(arg => /^--(?:model|provider|thinking)(?:=|$)/.test(arg))
    const thinkingFlag = flags.findLastIndex(arg => /^--thinking(?:=|$)/.test(arg))
    let requestedThinking = thinkingFlag < 0 ? undefined :
      flags[thinkingFlag].split('=')[1] ?? flags[thinkingFlag + 1]

    function scope(ctx, messages = []) {
      const manager = ctx.sessionManager
      const marked = manager.getEntries().some(entry => entry.type === 'custom' && entry.customType === privateEntry)
      const restricted = marked || privateInstance() || privateRepository.test(ctx.cwd) || mentionsPrivate(messages)
      if (restricted && !marked) manager.appendCustomEntry(privateEntry, true)
      const policy = readPolicy()
      if (!restricted) return policy
      let approved
      try { approved = readPrivateProviders() } catch { approved = [] }
      return { ...policy, providers: policy.providers.filter(provider => Array.isArray(approved) && approved.includes(provider)),
        restricted: true }
    }

    function checkProvider(policy, provider) {
      if (!policy.providers.includes(provider)) {
        throw new Error(policy.restricted
          ? 'Private context blocked. Approve the selected provider on the ISX host or select an approved provider.'
          : 'The selected provider is outside this sandbox configuration.')
      }
    }

    function secureDispatch(provider, method, ctx) {
      return function (model, context, options) {
        const policy = scope(ctx, context?.messages)
        checkProvider(policy, provider.id)
        const selected = modelKey(model)
        const effort = options?.reasoning || 'off'
        if (inRun && method === 'streamSimple' && model.type !== 'image' && model.type !== 'classifier') {
          if (requestedThinking && activeSelection?.model?.api !== 'pi-virtual' &&
              !effortAvailable(model, requestedThinking)) {
            throw new Error('The selected model does not support the requested thinking level.')
          }
          if (activeDispatch && (activeDispatch.selected !== selected || activeDispatch.effort !== effort)) {
            throw new Error('Model or thinking changed during a tool sequence. Send a new prompt to apply the change.')
          }
          activeDispatch = { selected, effort, provider: model.provider, id: model.id }
        }
        const onPayload = options?.onPayload
        const fetch = options?.fetch ?? globalThis.fetch
        return provider[method](model, context, {
          ...options,
          ...(policy.restricted ? { maxRetries: 0 } : {}),
          async fetch(...args) {
            checkProvider(scope(ctx, context?.messages), provider.id)
            return fetch(...args)
          },
          async onPayload(payload, ...args) {
            const replacement = await onPayload?.(payload, ...args)
            checkProvider(scope(ctx, context?.messages), provider.id)
            return replacement
          }
        })
      }
    }

    function guardProviders(ctx) {
      const registry = ctx.modelRegistry
      const models = ['chat', 'image', 'classifier'].flatMap(type => registry.getModelsOfType(type))
      for (const id of new Set(models.map(model => model.provider))) {
        if (id === auto.provider || (installed.has(id) && installed.get(id) === registry.getRegisteredNativeProvider(id))) {
          continue
        }
        const provider = registry.getProvider(id)
        if (!provider) continue
        const guarded = { ...provider }
        for (const method of dispatchMethods) {
          if (provider[method]) guarded[method] = secureDispatch(provider, method, ctx)
        }
        pi.registerProvider(guarded)
        installed.set(id, guarded)
      }
    }

    function route(request, ctx) {
      const policy = scope(ctx, request.messages)
      const registry = ctx.modelRegistry
      const available = registry.getAvailable()
      const find = (provider, id) => available.find(model => model.provider === provider && model.id === id &&
        model.api !== 'pi-virtual')
      const pending = inRun ? activeDispatch : undefined
      const sticky = !!pending || request.reason !== 'user'
      if (sticky) {
        const previous = request.reason === 'retry' ? request.failed : request.previous
        const provider = pending?.provider ?? request.state?.provider ?? previous?.model.provider
        if (provider) {
          checkProvider(policy, provider)
          const model = find(provider, pending?.id ?? request.state?.id ?? previous.model.id)
          const effort = pending?.effort ?? request.state?.effort ?? previous.thinkingLevel ?? 'off'
          if (!model || !effortAvailable(model, effort)) {
            throw new Error('The current model or thinking level is unavailable. Start a new request to change models.')
          }
          if (ctx.hasUI) ctx.ui.setStatus('keycloak-auto', 'Auto: ' + modelKey(model) + ' (' + effort + ')')
          return { model, thinkingLevel: effort }
        }
        if (request.reason === 'retry' || request.reason === 'continuation') {
          throw new Error('This request has no saved Auto route. Start a new request to select a model.')
        }
      }

      const role = taskRole(request.messages, request.state?.role)
      const contextSize = request.messages.reduce((size, message) => size + textOf(message.content).length, 0)
      const fits = model => model && (!(model.contextWindow > 0) || contextSize <= model.contextWindow * 2)
      const prior = request.state
      if (role === prior?.role && policy.providers.includes(prior.provider)) {
        const model = find(prior.provider, prior.id)
        if (fits(model) && effortAvailable(model, prior.effort)) {
          if (ctx.hasUI) ctx.ui.setStatus('keycloak-auto', 'Auto: ' + modelKey(model) + ' (' + prior.effort + ')')
          return { model, thinkingLevel: prior.effort }
        }
      }
      for (const candidateRole of new Set([role, 'general', 'report', 'complex', 'architecture', 'development'])) {
        for (const provider of policy.providers) {
          const profile = policy.models[provider]?.[candidateRole]
          if (!profile) continue
          const model = find(provider, profile.model)
          const effort = profile.effort || 'off'
          if (!fits(model) || !effortAvailable(model, effort)) continue
          if (ctx.hasUI) ctx.ui.setStatus('keycloak-auto', 'Auto: ' + modelKey(model) + ' (' + effort + ')')
          return { model, thinkingLevel: effort, state: { provider, id: model.id, effort, role } }
        }
      }
      throw new Error(policy.restricted
        ? 'No approved provider has a usable model for private context. Check the private allowlist and model map.'
        : 'No configured Auto model and thinking level fits. Check your model map and provider accounts.')
    }

    pi.registerVirtualModel({ ...auto, route })
    pi.on('session_start', async (event, ctx) => {
      guardProviders(ctx)
      scope(ctx)
      const existing = ctx.sessionManager.getEntries().some(entry => entry.type === 'message')
      if (ctx.mode !== 'interactive' || explicit || existing || ['resume', 'fork', 'reload'].includes(event.reason)) return
      await pi.setModel(ctx.modelRegistry.find(auto.provider, auto.id))
    })
    pi.on('agent_start', (_event, ctx) => {
      if (!inRun) {
        inRun = true
        activeSelection = { model: ctx.model, effort: ctx.thinkingLevel }
      }
      guardProviders(ctx)
    })
    pi.on('agent_settled', async () => {
      inRun = false
      activeDispatch = undefined
      activeSelection = undefined
      const pending = deferredSelection
      deferredSelection = undefined
      if (pending) {
        await pi.setModel(pending.model)
        pi.setThinkingLevel(pending.effort)
      }
    })
    pi.on('tool_result', (event, ctx) => {
      const input = event.input || {}
      scope(ctx, [{ content: event.content, toolName: event.toolName,
        private: event.details?.private === true || event.structuredContent?.private === true ||
          Object.values(input).some(value => typeof value === 'string' && privateRepository.test(value)) }])
    })
    pi.on('model_select', async (event, ctx) => {
      if (restoringSelection) return
      requestedThinking = undefined
      const current = activeSelection
      if (inRun && current?.model && modelKey(event.model) !== modelKey(current.model)) {
        deferredSelection = { model: event.model, effort: ctx.thinkingLevel }
        restoringSelection = true
        try {
          await pi.setModel(current.model)
          pi.setThinkingLevel(current.effort)
        } finally {
          restoringSelection = false
        }
        if (ctx.hasUI) ctx.ui.notify('Model change queued for the next request.', 'info')
        return
      }
      if (ctx.hasUI && modelKey(event.model) !== modelKey(auto)) ctx.ui.setStatus('keycloak-auto', undefined)
    })
    pi.on('thinking_level_select', (event, ctx) => {
      if (restoringSelection || !activeSelection?.model || !ctx.model ||
          modelKey(ctx.model) !== modelKey(activeSelection.model)) return
      deferredSelection = { model: deferredSelection?.model || ctx.model, effort: event.level }
      restoringSelection = true
      try {
        pi.setThinkingLevel(activeSelection.effort)
      } finally {
        restoringSelection = false
      }
    })
    pi.on('cache_warming_decision', (_event, ctx) => {
      if (scope(ctx).restricted) return { action: 'stop' }
    })
    pi.registerCommand('private', {
      description: 'Mark this session as using private Keycloak context',
      handler(_args, ctx) {
        const policy = scope(ctx, [{ private: true }])
        ctx.ui.notify(policy.providers.length ? 'Private provider policy is active.' :
          'Private context is blocked until an eligible provider is approved.', 'info')
      }
    })
  }
}

export default createRoutingExtension()
