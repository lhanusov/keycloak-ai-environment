// setup.sh runs this from the checkout that Orca opens. Only change this project's MCP entry.
import { execFileSync, spawn } from 'node:child_process'
import { once } from 'node:events'
import { existsSync } from 'node:fs'
import { homedir } from 'node:os'
import { resolve } from 'node:path'
import { createInterface } from 'node:readline'

const workers = process.argv.slice(2)
const { command, args } = JSON.parse(execFileSync('isx', ['mcp', 'config'])).mcpServers.isx

// A real list_templates call checks the current approval, including changes since a previous run.
async function approved() {
  const child = spawn(command, args, { stdio: ['pipe', 'pipe', 'inherit'] })
  const lines = createInterface({ input: child.stdout })
  const timer = setTimeout(() => child.kill(), 60_000)
  function send(message) {
    child.stdin.write(JSON.stringify({ jsonrpc: '2.0', ...message }) + '\n')
  }
  try {
    await once(child, 'spawn')
    send({ id: 1, method: 'initialize', params: {
      protocolVersion: '2025-03-26', capabilities: {}, clientInfo: { name: 'keycloak-ai-environment', version: '0.1.0' },
    } })
    for await (const line of lines) {
      const { id, result, error } = JSON.parse(line)
      if (error) throw Error(error.message)
      if (id === 1) {
        if (result.serverInfo?.name !== 'isx') throw Error('Expected the isx MCP server.')
        send({ method: 'notifications/initialized' })
        send({ id: 2, method: 'tools/call', params: { name: 'list_templates', arguments: {} } })
      }
      if (id === 2) {
        if (result.isError) throw Error(result.content?.[0]?.text || 'isx list_templates failed.')
        return workers.every(name => result.structuredContent.templates.some(row => row.template === name && row.built))
      }
    }
    throw Error('isx MCP closed before returning its list of templates.')
  } finally {
    clearTimeout(timer)
    child.stdin.end()
    lines.close()
  }
}

try {
  if (!existsSync(resolve(homedir(), '.config/incus-spawn/mcp.yaml')) || !await approved()) {
    console.log('In isx MCP setup, approve the worker templates: ' + workers.join(', '))
    execFileSync('isx', ['mcp', 'setup'], { stdio: 'inherit' })
    if (!await approved()) throw Error('Selected workers still need approval. Rerun setup when ready.')
  }

  const files = ['opencode.json', 'opencode.jsonc', '.opencode/opencode.json', '.opencode/opencode.jsonc']
  const file = files.find(path => existsSync(path))
  let existing
  if (file) {
    // OpenCode parses JSONC and redacts sensitive values in its debug output. Never print that output.
    const entries = JSON.parse(execFileSync('opencode2', ['debug', 'config', '--standalone'], { stdio: ['ignore', 'pipe', 'inherit'] }))
    const document = entries.find(entry => entry.path === resolve(file))
    if (!document) throw Error('OpenCode did not load ' + file + '. Check it with opencode2 debug config.')
    existing = document.info.mcp?.servers?.isx
  }
  if (existing) {
    if (existing.disabled || existing.type !== 'local' || JSON.stringify(existing.command) !== JSON.stringify([command, ...args])) {
      throw Error('Existing project MCP entry "isx" differs. Review the local command from "isx mcp config" in ' + file + ' and rerun setup.')
    }
  } else {
    // The native writer changes this one key and preserves unrelated settings, JSONC comments and formatting.
    execFileSync('opencode2', ['mcp', 'add', 'isx', '--', command, ...args], { stdio: 'inherit' })
  }
} catch (error) {
  console.error('setup: ' + error.message)
  process.exitCode = 1
}
