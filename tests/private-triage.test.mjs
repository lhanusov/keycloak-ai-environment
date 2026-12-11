import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const script = fileURLToPath(new URL('../scripts/keycloak-private-triage.sh', import.meta.url));
const repo = 'https://github.com/keycloak/keycloak-private';
const query = 'is%3Aopen++label%3Ateam%2Fcore-protocols+is%3Aissue+label%3Astatus%2Ftriage+';
const group = (title, rows) => `<div><div class="header">${title}</div><div><table>
  <tr><th>Team</th><th>Triage Overdue</th><th>Triage</th></tr>${rows}</table></div></div>`;
const row = (team, count, url) => `<tr><td><a>${team}</a></td><td><a href="wrong">7</a></td>
  <td><a href="${url}">${count}</a></td></tr>`;
const publicTable = group('CVEs per team - Public', row('core-protocols', 0, 'wrong'));
const dashboard = (q = query) => publicTable + group('CVEs per team - Private',
  row('core-iam', 5, 'wrong') + row('core-protocols', 4, `${repo}/issues?q=${q}`));

function run(t, html, pages, ghStatus = 0) {
  const dir = mkdtempSync(join(tmpdir(), 'kce-triage-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  writeFileSync(join(dir, 'dashboard'), html);
  writeFileSync(join(dir, 'pages'), pages.map(page => JSON.stringify(page)).join('\n'));
  writeFileSync(join(dir, 'curl'), '#!/bin/sh\ncase "$*" in *https://www.keycloak.org/dashboard/bugs) cat "$FIXTURE/dashboard";; *) exit 2;; esac\n', { mode: 0o755 });
  writeFileSync(join(dir, 'gh'), `#!/bin/bash
set -eu
args=" $* "
for arg in ' api ' ' --method GET ' ' --paginate ' ' repos/keycloak/keycloak-private/issues ' ' state=open ' ' labels=status/triage,team/core-protocols '; do
  [[ $args == *"$arg"* ]] || exit 2
done
cat "$FIXTURE/pages"
exit "$GH_STATUS"
`, {mode: 0o755});
  return spawnSync('bash', [script], { encoding: 'utf8',
    env: { ...process.env, PATH: dir + ':' + process.env.PATH, FIXTURE: dir, GH_STATUS: String(ghStatus) } });
}

test('selects the named private triage cell and checks every issue page for empty assignees', t => {
  const pages = [
    [{ number: 42, assignees: [], html_url: repo + '/issues/42', body: 'private text' },
     { number: 41, assignees: [{login: 'dev'}] }],
    [{ number: 40, assignees: [], pull_request: {} },
     { number: 39, assignees: [], html_url: repo + '/issues/39' }],
  ];
  const result = run(t, dashboard(), pages);
  assert.equal(result.status, 0, result.stderr);
  assert.deepEqual(JSON.parse(result.stdout), {
    dashboard_triage: 4, live_triage: 3, unassigned: [
      {number: 42, url: repo + '/issues/42'}, {number: 39, url: repo + '/issues/39'},
    ],
  });
});

test('a verified empty private queue is a successful result', t => {
  const result = run(t, dashboard(), [[]]);
  assert.equal(result.status, 0, result.stderr);
  assert.deepEqual(JSON.parse(result.stdout), {dashboard_triage: 4, live_triage: 0, unassigned: []});
});

test('missing or changed private selection cannot turn into an empty successful result', t => {
  for (const html of [publicTable, dashboard(query + 'label%3Akind%2Fcve')]) {
    const result = run(t, html, [[]]);
    assert.notEqual(result.status, 0);
    assert.equal(result.stdout, '');
    assert.match(result.stderr, /Triage/);
  }
});

test('a denied private query or a failed later page gives no partial report', t => {
  const result = run(t, dashboard(), [[{number: 42, assignees: []}]], 1);
  assert.notEqual(result.status, 0);
  assert.equal(result.stdout, '');
  assert.match(result.stderr, /GitHub/);
});
