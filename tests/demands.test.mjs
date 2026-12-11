import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const cli = fileURLToPath(new URL('../scripts/demands.mjs', import.meta.url));
const demand = {
  id: 'review',
  template: 'tpl-keycloak-opencode',
  model: 'openai/example',
  instruction: 'Review the current revision.',
};

function run(t, mode, demands) {
  const directory = mkdtempSync(join(tmpdir(), 'kce-demands-'));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  const config = join(directory, 'demands.json');
  writeFileSync(config, JSON.stringify(demands));
  return spawnSync(process.execPath, [cli, mode, config], { encoding: 'utf8' });
}

function calls(t, demands) {
  const result = run(t, '--prompt', demands);
  assert.equal(result.status, 0, result.stderr);
  return JSON.parse(result.stdout.trimEnd().split('\n\n').at(-1));
}

test('distinct demands create independent OpenCode calls and disabled entries stay idle', t => {
  const second = { ...demand, id: 'investigate', model: 'anthropic/example', cwd: '~/app' };
  const requests = calls(t, [demand, { ...demand, id: 'paused', enabled: false }, second]);
  assert.deepEqual(requests.map(({ template, agent, model, instruction }) =>
    [template, agent, model, instruction]), [
    [demand.template, 'opencode', demand.model, demand.instruction],
    [second.template, 'opencode', second.model, second.instruction],
  ]);
  assert.equal(requests[1].cwd, second.cwd);
  assert.notEqual(requests[0].idempotency_key, requests[1].idempotency_key);
  assert.match(requests[0].idempotency_key, /^[a-zA-Z0-9._:-]{1,64}$/);
  const paused = run(t, '--prompt', [{ ...demand, enabled: false }]);
  assert.equal(paused.status, 0, paused.stderr);
  assert.equal(paused.stdout, '');
});

test('reopening a demand reuses its key and a new revision or instruction changes it', t => {
  const [first] = calls(t, [demand]);
  const [again] = calls(t, [{ ...demand, enabled: true, revision: 1 }]);
  assert.equal(first.idempotency_key, again.idempotency_key);
  for (const change of [{ revision: 2 }, { instruction: 'Review a second change.' }]) {
    const [updated] = calls(t, [{ ...demand, ...change }]);
    assert.notEqual(first.idempotency_key, updated.idempotency_key);
  }
});

test('an invalid or ambiguous configuration fails before producing any launch request', t => {
  for (const demands of [
    [demand, demand],
    [demand, { ...demand, id: 'bad', model: 'no-provider' }],
    [{ ...demand, enabld: false }],
  ]) {
    const result = run(t, '--prompt', demands);
    assert.equal(result.status, 1);
    assert.equal(result.stdout, '');
    assert.ok(result.stderr.trim());
  }
});

test('the committed example passes the offline check from outside the checkout', () => {
  const result = spawnSync(process.execPath, [cli, '--check'], { cwd: tmpdir(), encoding: 'utf8' });
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, /enabled/);
});
