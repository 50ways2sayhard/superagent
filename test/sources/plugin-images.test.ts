// Tests for plugin image ingestion security/limits, Main Session eval multimodal output,
// and Plan Session image forwarding (`createPlanSession` / `forwardToPlan` / `start_draft`).
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, mkdirSync, symlinkSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { orchestratorExtension } from '../../src/adapters/sessions/main/tools.ts'
import { planCardInput } from '../../src/adapters/sessions/plan/plan-pi.ts'
import { MAX_IMAGE_BYTES, resolvePluginEventImages } from '../../src/hub/shared/images.ts'
import { sessionEngine } from '../../src/hub/session/engine.ts'
import type { Ctx } from '../../src/hub/engine/context.ts'
import type { PlanCardEvent } from '../../src/hub/store/plan-state.ts'
import { listDueEffects } from '../../src/hub/repos/effects.ts'
import { insertTriggerRow } from '../../src/hub/repos/triggers.ts'
import { readConversation } from '../../src/hub/store/conversation.ts'
import { openStore } from '../../src/hub/store/db.ts'
import { ExplicitAcceptSession } from '../../src/hub/session/main-session.ts'
import { tempDir } from '../support/tmp.ts'

const PNG_1PX_BASE64 =
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='

test('resolvePluginEventImages enforces pluginDataDir confinement, symlink safety, size cap, and magic bytes', () => {
  const root = tempDir('sa-plugin-images-sec-')
  const pluginDataDir = join(root, 'plugin-data', 'lark-cli')
  const inboxItemDir = join(pluginDataDir, 'inbox-media', 'item-1')
  const attachmentsDir = join(root, 'attachments')
  const outsideDir = join(root, 'outside')
  mkdirSync(inboxItemDir, { recursive: true })
  mkdirSync(outsideDir, { recursive: true })

  const validFile = join(inboxItemDir, 'ok.png')
  writeFileSync(validFile, Buffer.from(PNG_1PX_BASE64, 'base64'))

  const outsideFile = join(outsideDir, 'secret.png')
  writeFileSync(outsideFile, Buffer.from(PNG_1PX_BASE64, 'base64'))

  const escapingSymlink = join(pluginDataDir, 'inbox-media', 'link.png')
  symlinkSync(outsideFile, escapingSymlink)

  const hugeFile = join(pluginDataDir, 'inbox-media', 'huge.png')
  const hugeBuf = Buffer.alloc(MAX_IMAGE_BYTES + 1)
  Buffer.from(PNG_1PX_BASE64, 'base64').copy(hugeBuf)
  writeFileSync(hugeFile, hugeBuf)

  const fakeFile = join(pluginDataDir, 'inbox-media', 'fake.png')
  writeFileSync(fakeFile, Buffer.from('not really a png', 'utf8'))

  const skipped: Array<Record<string, unknown>> = []
  const resolved = resolvePluginEventImages(
    [
      { path: join(pluginDataDir, '..', '..', 'outside', 'secret.png'), mimeType: 'image/png' },
      { path: escapingSymlink, mimeType: 'image/png' },
      { path: hugeFile, mimeType: 'image/png' },
      { path: fakeFile, mimeType: 'image/png' },
      { path: validFile, mimeType: 'image/png' },
      { data: PNG_1PX_BASE64, mimeType: 'image/png' },
    ],
    {
      pluginDataDir,
      attachmentsDir,
      requestId: 'lark:lark-cli:om_sec_1',
      log: (entry) => skipped.push(entry),
    },
  )

  assert.equal(skipped.length, 4)
  assert.equal(resolved.length, 2)
  assert.equal(resolved[0].data, PNG_1PX_BASE64)
  assert.equal(resolved[0].mimeType, 'image/png')
  assert.ok(resolved[0].path && existsSync(resolved[0].path))
  assert.equal(resolved[1].data, PNG_1PX_BASE64)
  assert.ok(resolved[1].path && existsSync(resolved[1].path))
  assert.equal(existsSync(validFile), false)
})

test('orchestratorExtension eval tool returns multimodal image blocks while keeping EvalContext JSON byte-free', async () => {
  const triggerId = 'lark:lark-cli:om_eval_img'
  const fakeEngine = {
    evalContext: (id: string) => ({
      triggerId: id,
      threadId: 'th-1',
      strength: 'explicit' as const,
      actor: 'alice',
      text: '看看图',
      imageCount: 1,
      dataClass: 'public',
      thread: [],
      tickets: [],
      policyVersion: 'v1',
    }),
    evalImages: () => [{ data: PNG_1PX_BASE64, mimeType: 'image/png' }],
    route: () => ({ applied: [], deduped: [], rejected: [] }),
    reportContext: () => ({ error: 'unused' }),
    deliver: () => ({ delivered: false }),
    reply: () => ({ sent: false }),
    decisionFor: () => undefined,
  }
  const ext = orchestratorExtension(fakeEngine as never) as unknown as {
    tools: Array<{
      name: string
      execute: (args: { triggerId: string }) => Promise<{ output: Array<Record<string, unknown>> }>
    }>
  }
  const evalTool = ext.tools.find((t) => t.name === 'eval')
  assert.ok(evalTool)
  const res = await evalTool.execute({ triggerId })
  assert.equal(res.output.length, 2)
  assert.equal(res.output[0].type, 'text')
  assert.equal(String(res.output[0].text).includes(PNG_1PX_BASE64), false)
  assert.match(String(res.output[0].text), /"imageCount": 1/)
  assert.deepEqual(res.output[1], {
    type: 'image',
    data: PNG_1PX_BASE64,
    mimeType: 'image/png',
  })
})

test('createPlanSession and forwardToPlan preserve trigger images on Plan conversation and PlanCardEvent', async () => {
  const dir = tempDir('sa-plan-images-')
  const imgFile = join(dir, 'plan.png')
  writeFileSync(imgFile, Buffer.from(PNG_1PX_BASE64, 'base64'))
  const imgBytes = Buffer.from(PNG_1PX_BASE64, 'base64').length
  const db = openStore(join(dir, 'hub.db'))
  const nowMs = 1_700_000_000_000

  const c = {
    db,
    now: () => nowMs,
    policyVersion: 'v1',
    timing: { evalWaitMs: 30_000 },
    rules: [],
    roles: [],
    projects: [],
    settings: {},
    allowlist: ['alice'],
    mainSession: new ExplicitAcceptSession(),
    sources: new Map(),
    planSessions: {
      send: async () => {},
      close: async () => {},
    },
    log: () => {},
  } as unknown as Ctx

  insertTriggerRow(db, {
    id: 'lark:lark-cli:om_plan_start',
    threadId: 'lark:lark-cli:oc_1:om_plan_start',
    disposition: 'queued',
    reason: null,
    receivedAt: nowMs,
    trigger: {
      id: 'lark:lark-cli:om_plan_start',
      source: 'lark',
      kind: 'message',
      threadId: 'lark:lark-cli:oc_1:om_plan_start',
      threadUrl: 'feishu://chat/oc_1/om_plan_start',
      guidance: 'test',
      inPlace: true,
      actor: { login: 'alice', human: true },
      addressed: 'direct',
      text: '按图起草计划',
      channel: {
        source: 'lark',
        integrationId: 'lark-cli',
        pluginAddress: { chatId: 'oc_1', messageId: 'om_plan_start' },
      },
      meta: {
        images: [{ data: PNG_1PX_BASE64, mimeType: 'image/png', bytes: imgBytes, path: imgFile }],
      },
    },
  })
  insertTriggerRow(db, {
    id: 'lark:lark-cli:om_plan_fwd',
    threadId: 'lark:lark-cli:oc_1:om_plan_fwd',
    disposition: 'queued',
    reason: null,
    receivedAt: nowMs + 1,
    trigger: {
      id: 'lark:lark-cli:om_plan_fwd',
      source: 'lark',
      kind: 'message',
      threadId: 'lark:lark-cli:oc_1:om_plan_fwd',
      threadUrl: 'feishu://chat/oc_1/om_plan_fwd',
      guidance: 'test',
      inPlace: true,
      actor: { login: 'alice', human: true },
      addressed: 'direct',
      text: '补充一张截图',
      channel: {
        source: 'lark',
        integrationId: 'lark-cli',
        pluginAddress: { chatId: 'oc_1', messageId: 'om_plan_fwd' },
      },
      meta: {
        images: [{ data: PNG_1PX_BASE64, mimeType: 'image/png', bytes: imgBytes, path: imgFile }],
      },
    },
  })

  const engine = sessionEngine(c)
  const created = engine.createPlanSession!({
    triggerId: 'lark:lark-cli:om_plan_start',
    title: '图稿计划',
  })
  assert.equal(created.ok, true)
  if (!created.ok) return

  const forwarded = engine.forwardToPlan!({
    triggerId: 'lark:lark-cli:om_plan_fwd',
    planRef: created.planId,
    humanIntent: 'message',
  })
  assert.equal(forwarded.ok, true)

  const conv = readConversation(db, 0).filter((m) => m.to === `plan:${created.planId}`)
  assert.equal(conv.length, 2)
  assert.equal(conv[0].images?.[0].data, PNG_1PX_BASE64)
  assert.equal(conv[1].images?.[0].data, PNG_1PX_BASE64)

  const effects = listDueEffects(db, nowMs + 10_000, ['plan_card'])
  const cards = effects.map((e) => JSON.parse(e.payload) as PlanCardEvent)
  const startCard = cards.find((x) => x.kind === 'start_draft')
  const msgCard = cards.find((x) => x.kind === 'human_message')
  assert.ok(startCard && startCard.kind === 'start_draft')
  assert.equal(startCard.images?.[0].path, imgFile)
  assert.ok(msgCard && msgCard.kind === 'human_message')
  assert.equal(msgCard.images?.[0].path, imgFile)

  const startParts = planCardInput(startCard)
  assert.ok(Array.isArray(startParts))
  assert.deepEqual(startParts[1], { type: 'image', data: PNG_1PX_BASE64, mimeType: 'image/png' })
})
