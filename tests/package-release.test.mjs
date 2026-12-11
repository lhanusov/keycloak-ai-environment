import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmdirSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'

const builder = fileURLToPath(new URL('../scripts/package-release.sh', import.meta.url))
const runtimeFiles = [
  'README.md', 'CHANGELOG.md', 'templates/tpl-keycloak-base.yaml',
  'templates/tpl-keycloak-opencode.yaml', 'examples/orca/orca.yaml',
  'examples/orca/tpl-keycloak-orca.yaml', 'scripts/bundle-assets.tsv',
  'scripts/setup-orca.sh', 'scripts/install-host-tools.sh', 'scripts/keycloak-private-triage.sh',
  'prompts/coordinator.txt', 'prompts/initial-skeleton.txt',
]

test('the installer carries one reproducible release, preserves edits, and runs setup without a checkout', t => {
  const temp = mkdtempSync(join(tmpdir(), 'keycloak-release-'))
  t.after(() => rmSync(temp, { recursive: true, force: true }))
  const repo = join(temp, 'source')
  const data = join(temp, 'local data')
  mkdirSync(repo)
  const env = { ...process.env, XDG_DATA_HOME: data }
  function run(cmd, args, options = {}) {
    const result = spawnSync(cmd, args, { cwd: repo, env, ...options })
    assert.equal(result.status, 0, result.stderr?.toString() || result.error?.message)
    return result.stdout
  }
  run('git', ['init', '--quiet', '--template='])
  for (const path of [...runtimeFiles, 'tests/dev-only', 'vendor/platform-binary']) {
    mkdirSync(join(repo, dirname(path)), { recursive: true })
    writeFileSync(join(repo, path), path + '\n')
  }
  copyFileSync(builder, join(repo, 'scripts/package-release.sh'))
  writeFileSync(join(repo, 'setup.sh'),
    '#!/bin/sh\nIFS= read -r reply\nprintf "%s\\n" "$1" "$reply" "$(dirname "$0")"\n', { mode: 0o755 })
  run('git', ['add', '.'])
  const tree = run('git', ['write-tree']).toString().trim()
  const commit = run('git', ['-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid',
    'commit-tree', tree, '-m', 'Release fixture']).toString().trim()
  writeFileSync(join(repo, 'prompts/coordinator.txt'), 'working tree-only edit\n')

  const packageArgs = ['scripts/package-release.sh', commit]
  const installer = run('bash', packageArgs)
  assert.equal(installer.subarray(0, 19).toString(), '#!/usr/bin/env bash')
  assert.deepEqual(run('bash', packageArgs), installer)
  const download = join(temp, 'install.sh')
  writeFileSync(download, installer)
  const install = () => run('bash', [download, '--check'], { cwd: temp, input: 'interactive input\n' })
  const release = join(data, 'keycloak-ai-environment', 'releases', commit)
  // Another process creates an empty directory after the installer's first existence check.
  const bin = join(temp, 'bin')
  mkdirSync(bin)
  const unzip = run('sh', ['-c', 'command -v unzip']).toString().trim()
  writeFileSync(join(bin, 'unzip'),
    '#!/bin/sh\n"$REAL_UNZIP" "$@" && mkdir "$OCCUPIED_RELEASE"\n', { mode: 0o755 })
  const collision = spawnSync('bash', [download], {
    cwd: temp, env: { ...env, PATH: bin + ':' + env.PATH, REAL_UNZIP: unzip, OCCUPIED_RELEASE: release },
  })
  assert.notEqual(collision.status, 0)
  assert.deepEqual(readdirSync(release), [])
  rmdirSync(release)

  assert.match(install().toString(), /--check\ninteractive input\n/)
  for (const path of runtimeFiles) assert.equal(readFileSync(join(release, path), 'utf8'), path + '\n')
  for (const path of ['tests', 'vendor', '.git', 'scripts/package-release.sh']) {
    assert.equal(existsSync(join(release, path)), false)
  }
  writeFileSync(join(release, 'prompts/coordinator.txt'), 'custom task\n')
  install()
  assert.equal(readFileSync(join(release, 'prompts/coordinator.txt'), 'utf8'), 'custom task\n')

  run('git', ['update-index', '--force-remove', 'prompts/coordinator.txt'])
  const incomplete = run('git', ['-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid',
    'commit-tree', run('git', ['write-tree']).toString().trim(), '-m', 'Incomplete fixture']).toString().trim()
  const refused = spawnSync('bash', ['scripts/package-release.sh', incomplete], { cwd: repo, env })
  assert.notEqual(refused.status, 0)
  assert.match(refused.stderr.toString(), /prompts\/coordinator\.txt/)
})
