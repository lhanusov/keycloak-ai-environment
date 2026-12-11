import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';

const fields = new Set(['id', 'enabled', 'revision', 'template', 'model', 'cwd', 'instruction']);

function delegateCalls(config) {
  if (!Array.isArray(config)) throw new Error('Expected an array of demands.');
  const seen = new Set();
  const calls = [];
  for (const [index, demand] of config.entries()) {
    const label = `Demand ${index + 1}`;
    if (demand === null || typeof demand !== 'object' || Array.isArray(demand)) {
      throw new Error(`${label} must be an object.`);
    }
    for (const key of Object.keys(demand)) {
      if (!fields.has(key)) throw new Error(`${label} has an unknown field: ${key}`);
    }
    for (const key of ['id', 'template', 'model', 'instruction']) {
      if (typeof demand[key] !== 'string' || !demand[key].trim()) {
        throw new Error(`${label} needs a nonempty ${key}.`);
      }
    }
    const { id, enabled = true, revision = 1, template, model, cwd, instruction } = demand;
    if (seen.has(id)) throw new Error(`Duplicate demand ID: ${id}`);
    seen.add(id);
    if (typeof enabled !== 'boolean') throw new Error(`${id}: enabled must be true or false.`);
    if (!Number.isSafeInteger(revision) || revision < 1) {
      throw new Error(`${id}: revision must be a positive integer.`);
    }
    if (!/^[^\s/]+\/[^\s/][^\s]*$/.test(model)) {
      throw new Error(`${id}: model must be a provider/model ID.`);
    }
    if (cwd !== undefined && (typeof cwd !== 'string' || !cwd.trim())) {
      throw new Error(`${id}: cwd must be a nonempty path.`);
    }
    if (!enabled) continue;

    const call = { template, agent: 'opencode', model, cwd, purpose: id, instruction };
    const digest = createHash('sha256').update(JSON.stringify([revision, call])).digest('hex');
    calls.push({ ...call, idempotency_key: `kce-${digest.slice(0, 40)}` });
  }
  return calls;
}

function coordinatorPrompt(calls) {
  return [
    'Coordinate the following developer tasks through the isx MCP server.',
    'Each JSON object below contains the arguments for one isx delegate call. Pass each object unchanged. Start independent demands in parallel within the limits from list_templates. If the concurrent task limit is reached, wait for a worker to finish before starting the next. Report any demand blocked by the instance limit.',
    'When isx replays an existing task, follow its original task ID and collect its result. Use the same idempotency key for any retry. Report other launch errors without substituting a different model, template, or key.',
    'Use wait_any or task_status to follow the workers, then task_result to collect each report. Return each demand ID, sandbox, task ID, and result or error. Leave the sandboxes and their changes available for review.',
    JSON.stringify(calls, null, 2),
  ].join('\n\n');
}

try {
  const [mode, configPath, ...extra] = process.argv.slice(2);
  if (!['--check', '--prompt'].includes(mode) || extra.length) {
    throw new Error('Usage: node scripts/demands.mjs (--check | --prompt) [demands.json]');
  }
  const path = configPath ?? new URL('../demands.json', import.meta.url);
  const config = JSON.parse(readFileSync(path, 'utf8'));
  const calls = delegateCalls(config);
  if (mode === '--check') console.log(`${config.length} demand(s) validated, ${calls.length} enabled.`);
  else if (calls.length) console.log(coordinatorPrompt(calls));
} catch (error) {
  console.error(error.message);
  process.exitCode = 1;
}
