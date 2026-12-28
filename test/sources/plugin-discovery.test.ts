// Unit tests for local plugin manifest discovery (`<hubDir>/plugins/<id>/plugin.yaml`).
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdirSync, writeFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { join, resolve } from 'node:path'
import { discoverInstalledPlugins } from '../../src/adapters/sources/plugin/discovery.ts'
import { tempDir } from '../support/tmp.ts'

test('discoverInstalledPlugins returns empty list when directory is missing or omitted', () => {
  assert.deepEqual(discoverInstalledPlugins(undefined), [])
  assert.deepEqual(discoverInstalledPlugins(join(tempDir('sa-no-plugins-'), 'missing')), [])
})

test('discoverInstalledPlugins parses valid manifests, expands ./ and ~, parses configSchema, and skips malformed ones', () => {
  const root = tempDir('sa-plugins-')
  const goodDir = join(root, 'mail-bridge')
  const badDir = join(root, 'broken')
  const emptyDir = join(root, 'no-manifest')
  mkdirSync(goodDir, { recursive: true })
  mkdirSync(badDir, { recursive: true })
  mkdirSync(emptyDir, { recursive: true })

  writeFileSync(
    join(goodDir, 'plugin.yaml'),
    `
id: mail-bridge
name: Mail Bridge
version: 1.2.0
description: Forward GitLab emails as notices
sourceName: mailbridge
humanChannel: false
display:
  label: 邮件桥
  avatar: lucide:mail
  accentColor: "#FC6D26"
entry:
  command: ./bin/runner.mjs
  args:
    - --state
    - ~/mail-state
    - ./config.json
  env:
    LOG_LEVEL: info
capabilities:
  channel: false
  notices: true
  webhookTransform: false
  auth: true
configSchema:
  - key: imapHost
    label: IMAP Host
    type: string
    required: true
    placeholder: imap.example.com
  - key: imapPassword
    label: IMAP Password
    type: secret
    required: true
  - key: pollSec
    label: Poll Interval (s)
    type: number
    defaultValue: 30
    section: advanced
  - key: mode
    label: Mode
    type: enum
    options:
      - value: idle
        label: IDLE
      - value: poll
        label: Poll
`,
    'utf8',
  )

  writeFileSync(join(badDir, 'plugin.yaml'), 'id: [unclosed', 'utf8')

  const logs: Array<Record<string, unknown>> = []
  const found = discoverInstalledPlugins(root, (e) => logs.push(e))
  assert.equal(found.length, 1)
  const p = found[0]
  assert.equal(p.id, 'mail-bridge')
  assert.equal(p.name, 'Mail Bridge')
  assert.equal(p.version, '1.2.0')
  assert.equal(p.sourceName, 'mailbridge')
  assert.equal(p.humanChannel, false)
  assert.deepEqual(p.display, { label: '邮件桥', avatar: 'lucide:mail', accentColor: '#FC6D26' })
  assert.equal(p.entry.command, resolve(goodDir, './bin/runner.mjs'))
  assert.deepEqual(p.entry.args, [
    '--state',
    join(homedir(), 'mail-state'),
    resolve(goodDir, './config.json'),
  ])
  assert.deepEqual(p.entry.env, { LOG_LEVEL: 'info' })
  assert.deepEqual(p.capabilities, {
    channel: false,
    notices: true,
    webhookTransform: false,
    auth: true,
  })
  assert.equal(p.configSchema?.length, 4)
  assert.equal(p.configSchema?.[1].type, 'secret')
  assert.equal(p.configSchema?.[2].section, 'advanced')
  assert.equal(p.configSchema?.[3].options?.[0].label, 'IDLE')
  assert.equal(p.dir, goodDir)

  assert.equal(logs.length, 1)
  assert.equal(logs[0].kind, 'plugin.manifest_error')
  assert.equal(logs[0].dir, badDir)
})
