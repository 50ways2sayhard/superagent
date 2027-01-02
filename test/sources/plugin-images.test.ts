// Tests for plugin image ingestion security/limits, Main Session eval multimodal output,
// and Plan Session image forwarding (`createPlanSession` / `forwardToPlan` / `start_draft`).
import { test } from 'node:test'
import assert from 'node:assert/strict'
import {
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { join } from 'node:path'
import { orchestratorExtension } from '../../src/adapters/sessions/main/tools.ts'
import { planCardInput } from '../../src/adapters/sessions/plan/plan-pi.ts'
import { PluginDriverManager } from '../../src/adapters/sources/plugin/driver.ts'
import {
  MAX_IMAGE_BYTES,
  parseImagesInput,
  resolvePluginEventImages,
  saveImageAttachments,
} from '../../src/hub/shared/images.ts'
import { sessionEngine } from '../../src/hub/session/engine.ts'
import type { Ctx } from '../../src/hub/engine/context.ts'
import type { PlanCardEvent } from '../../src/hub/store/plan-state.ts'
import { listDueEffects } from '../../src/hub/repos/effects.ts'
import { insertTriggerRow } from '../../src/hub/repos/triggers.ts'
import { readConversationPage } from '../../src/hub/store/conversation.ts'
import { openStore } from '../../src/hub/store/db.ts'
import { ExplicitAcceptSession } from '../../src/hub/session/main-session.ts'
import { tempDir } from '../support/tmp.ts'

const PNG_1PX_BASE64 =
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='

test('resolvePluginEventImages enforces pluginDataDir confinement, symlink safety, size cap, and magic bytes', async () => {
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
  const resolved = await resolvePluginEventImages(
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
    evalImages: async () => [{ data: PNG_1PX_BASE64, mimeType: 'image/png' }],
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

  const conv = readConversationPage(db, { after: 0 }).items.filter(
    (m) => m.to === `plan:${created.planId}`,
  )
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

  const startParts = await planCardInput(startCard)
  assert.ok(Array.isArray(startParts))
  assert.deepEqual(startParts[1], { type: 'image', data: PNG_1PX_BASE64, mimeType: 'image/png' })
})

test('saveImageAttachments reuses decoded buffers from parseImagesInput without a second base64 decode', async () => {
  const dir = tempDir('sa-img-buf-reuse-')
  const parsed = parseImagesInput([
    { data: PNG_1PX_BASE64, mimeType: 'image/png' },
    { data: PNG_1PX_BASE64, mimeType: 'image/png' },
  ])
  const origFrom = Buffer.from
  let base64DecodeCalls = 0
  Buffer.from = ((...args: unknown[]) => {
    if (args[1] === 'base64') base64DecodeCalls += 1
    return (origFrom as (...a: unknown[]) => Buffer)(...args)
  }) as typeof Buffer.from
  try {
    const saved = await saveImageAttachments(parsed, dir, 'req-1')
    assert.equal(
      base64DecodeCalls,
      0,
      'saveImageAttachments must reuse buffers from parseImagesInput',
    )
    assert.equal(saved.length, 2)
    for (const img of saved) {
      assert.equal(img.data, PNG_1PX_BASE64)
      assert.equal(img.mimeType, 'image/png')
      assert.ok(img.path && existsSync(img.path))
      assert.equal(readFileSync(img.path).toString('base64'), PNG_1PX_BASE64)
    }
  } finally {
    Buffer.from = origFrom
  }
})

test('resolvePluginEventImages copies non-inbox plugin files without deleting them and cleans inbox-media', async () => {
  const root = tempDir('sa-plugin-images-copy-')
  const pluginDataDir = join(root, 'plugin-data', 'demo')
  const cachedDir = join(pluginDataDir, 'cache')
  const inboxItemDir = join(pluginDataDir, 'inbox-media', 'batch-1')
  const attachmentsDir = join(root, 'attachments')
  mkdirSync(cachedDir, { recursive: true })
  mkdirSync(inboxItemDir, { recursive: true })

  const cachedFile = join(cachedDir, 'avatar.png')
  const stagedFile = join(inboxItemDir, 'shot.png')
  writeFileSync(cachedFile, Buffer.from(PNG_1PX_BASE64, 'base64'))
  writeFileSync(stagedFile, Buffer.from(PNG_1PX_BASE64, 'base64'))

  const resolved = await resolvePluginEventImages(
    [
      { path: cachedFile, mimeType: 'image/png' },
      { path: stagedFile, mimeType: 'image/png' },
    ],
    {
      pluginDataDir,
      attachmentsDir,
      requestId: 'demo_req_1',
    },
  )

  assert.equal(resolved.length, 2)
  assert.ok(resolved[0].path && existsSync(resolved[0].path))
  assert.ok(resolved[1].path && existsSync(resolved[1].path))
  assert.equal(existsSync(cachedFile), true, 'non-inbox plugin file must remain intact')
  assert.equal(existsSync(stagedFile), false, 'inbox-media staging file must be moved/cleaned')
  assert.equal(existsSync(inboxItemDir), false, 'inbox-media item dir must be cleaned')
})

test('sessionEngine evalImages reads on-disk attachments asynchronously and skips missing files', async () => {
  const dir = tempDir('sa-eval-images-async-')
  const imgFile = join(dir, 'eval.png')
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
    log: () => {},
  } as unknown as Ctx

  insertTriggerRow(db, {
    id: 'gui:instruct:eval_disk',
    threadId: 'gui:eval_disk',
    disposition: 'queued',
    reason: null,
    receivedAt: nowMs,
    trigger: {
      id: 'gui:instruct:eval_disk',
      source: 'gui',
      kind: 'message',
      threadId: 'gui:eval_disk',
      threadUrl: 'gui://eval_disk',
      guidance: 'test',
      inPlace: true,
      actor: { login: 'alice', human: true },
      addressed: 'direct',
      text: 'check images',
      channel: { source: 'gui' },
      meta: {
        images: [
          { data: '', mimeType: 'image/png', bytes: imgBytes, path: imgFile },
          { data: '', mimeType: 'image/png', bytes: 8, path: join(dir, 'missing.png') },
          { data: PNG_1PX_BASE64, mimeType: 'image/png', bytes: imgBytes },
        ],
      },
    },
  })

  const engine = sessionEngine(c)
  const imgs = await engine.evalImages!('gui:instruct:eval_disk')
  assert.deepEqual(imgs, [
    { data: PNG_1PX_BASE64, mimeType: 'image/png' },
    { data: PNG_1PX_BASE64, mimeType: 'image/png' },
  ])
})

test('PluginDriverManager serializes async onChannelEvent delivery per plugin', async () => {
  const order: string[] = []
  let releaseFirst!: () => void
  const firstStarted = new Promise<void>((resolve) => {
    releaseFirst = resolve
  })
  let finishFirst!: () => void
  const firstGate = new Promise<void>((resolve) => {
    finishFirst = resolve
  })
  let bothDone!: () => void
  const allDone = new Promise<void>((resolve) => {
    bothDone = resolve
  })

  const mgr = new PluginDriverManager({
    publicUrl: 'http://127.0.0.1:0',
    onChannelEvent: async (_cfg, _meta, ev) => {
      order.push(`start:${ev.eventId}`)
      if (ev.eventId === 'ev-1') {
        releaseFirst()
        await firstGate
      }
      order.push(`end:${ev.eventId}`)
      if (ev.eventId === 'ev-2') bothDone()
    },
  })

  const fakeEntry = {
    cfg: { id: 'p1', kind: 'plugin', name: 'P1', enabled: true, settings: {} },
    pluginMeta: { sourceName: 'demo' },
    guard: {
      checkChannelEvent: () => 'allow',
      shouldEmitRateLimitLog: () => ({ emit: false, suppressed: 0 }),
    },
    channelQueue: Promise.resolve(),
  }

  const dispatch = (
    mgr as unknown as {
      dispatchChannelEvent: (
        entry: unknown,
        ev: { eventId: string; kind: string; threadId: string; actor: { login: string } },
      ) => void
    }
  ).dispatchChannelEvent.bind(mgr)

  dispatch(fakeEntry, { eventId: 'ev-1', kind: 'message', threadId: 't1', actor: { login: 'a' } })
  dispatch(fakeEntry, { eventId: 'ev-2', kind: 'message', threadId: 't1', actor: { login: 'a' } })

  await firstStarted
  // Give the event loop a turn to prove ev-2 does not start before ev-1 finishes.
  await new Promise((r) => setTimeout(r, 20))
  assert.deepEqual(order, ['start:ev-1'])

  finishFirst()
  await allDone
  assert.deepEqual(order, ['start:ev-1', 'end:ev-1', 'start:ev-2', 'end:ev-2'])
})

test('parseImagesInput rejects invalid base64 including url-safe chars, bad padding, and non-ASCII', () => {
  for (const bad of ['abc!', 'ab-c', 'ab_c', 'a=bc', 'ab=c', 'a===', '====', 'ab c', 'AAA\u012b']) {
    assert.throws(
      () => parseImagesInput([{ data: bad, mimeType: 'image/png' }]),
      /image 1: data is not valid base64/,
    )
  }
})

test('parseImagesInput rejects oversized base64 before decoding', () => {
  const oversized = 'A'.repeat(Math.ceil((MAX_IMAGE_BYTES + 3) / 3) * 4)
  const origFrom = Buffer.from
  let base64DecodeCalls = 0
  Buffer.from = ((...args: unknown[]) => {
    if (args[1] === 'base64') base64DecodeCalls += 1
    return (origFrom as (...a: unknown[]) => Buffer)(...args)
  }) as typeof Buffer.from
  try {
    assert.throws(
      () => parseImagesInput([{ data: oversized, mimeType: 'image/png' }]),
      /image 1: too large \(max 4 MiB\)/,
    )
    assert.equal(base64DecodeCalls, 0, 'oversized base64 must exit before Buffer.from(..., base64)')
  } finally {
    Buffer.from = origFrom
  }
})

test('resolvePluginEventImages isolates per-image write failure, cleans staging, and rejects "."/".." requestId', async () => {
  const root = tempDir('sa-plugin-images-iso-')
  const pluginDataDir = join(root, 'plugin-data', 'demo')
  const inboxItemDir = join(pluginDataDir, 'inbox-media', 'batch-err')
  const attachmentsDir = join(root, 'attachments')
  mkdirSync(inboxItemDir, { recursive: true })

  const stagedFile = join(inboxItemDir, 'shot.png')
  writeFileSync(stagedFile, Buffer.from(PNG_1PX_BASE64, 'base64'))

  // Pre-create a directory at the first output path so writeFile fails with EISDIR on image 0 only.
  const collisionDir = join(attachmentsDir, 'iso-req', 'iso-req-0.png')
  mkdirSync(collisionDir, { recursive: true })

  const skipped: Array<Record<string, unknown>> = []
  const resolved = await resolvePluginEventImages(
    [
      { path: stagedFile, mimeType: 'image/png' },
      { data: PNG_1PX_BASE64, mimeType: 'image/png' },
    ],
    {
      pluginDataDir,
      attachmentsDir,
      requestId: 'iso-req',
      log: (entry) => skipped.push(entry),
    },
  )

  assert.equal(resolved.length, 1, 'sibling image must succeed when one image write fails')
  assert.ok(resolved[0].path && existsSync(resolved[0].path))
  assert.equal(skipped.length, 1)
  assert.equal(skipped[0].kind, 'plugin.image_skipped')
  assert.equal(skipped[0].index, 0)
  assert.equal(existsSync(stagedFile), false, 'inbox-media staging file must be cleaned on failure')
  assert.equal(existsSync(inboxItemDir), false, 'inbox-media dir must be cleaned on failure')

  for (const badId of ['.', '..', ' .. ', '_.._']) {
    const out = await resolvePluginEventImages([{ data: PNG_1PX_BASE64, mimeType: 'image/png' }], {
      attachmentsDir,
      requestId: badId,
    })
    assert.equal(out.length, 1)
    assert.ok(
      out[0].path && out[0].path.startsWith(attachmentsDir + '/'),
      `requestId ${JSON.stringify(badId)} must not escape attachmentsDir (got ${out[0].path})`,
    )
    assert.equal(existsSync(out[0].path), true)
  }
  const rootEntries = readdirSync(root).filter((name) => name.endsWith('.png'))
  assert.deepEqual(rootEntries, [], 'no PNG files may be written outside attachmentsDir')
})

test('saveImageAttachments enforces rootDir confinement and rejects dot-segment baseName', async () => {
  const root = tempDir('sa-save-img-confine-')
  const attachmentsDir = join(root, 'attachments')
  const parsed = parseImagesInput([{ data: PNG_1PX_BASE64, mimeType: 'image/png' }])

  for (const escapedDir of [
    attachmentsDir,
    join(attachmentsDir, '.'),
    join(attachmentsDir, '..'),
    join(attachmentsDir, '..', 'outside'),
  ]) {
    await assert.rejects(
      saveImageAttachments(parsed, escapedDir, 'req-1', attachmentsDir),
      /escapes attachments root/,
      `expected ${escapedDir} to be rejected`,
    )
  }

  assert.equal(
    readdirSync(root).filter((name) => name.endsWith('.png')).length,
    0,
    'rejected writes must not create files in parent directory',
  )
  assert.equal(existsSync(join(root, 'outside')), false)

  // Dot-segment baseName falls back to a UUID filename inside a valid subdirectory.
  for (const badBase of ['.', '..']) {
    const validDir = join(attachmentsDir, `safe-${badBase.length}`)
    const saved = await saveImageAttachments(parsed, validDir, badBase, attachmentsDir)
    assert.equal(saved.length, 1)
    assert.ok(saved[0].path && saved[0].path.startsWith(validDir + '/'))
    assert.equal(existsSync(join(validDir, `${badBase}-0.png`)), false)
    assert.equal(existsSync(saved[0].path), true)
  }

  // Legitimate dot-containing requestId subdirectory and baseName remain valid.
  const dottedDir = join(attachmentsDir, 'req.v1')
  const savedDotted = await saveImageAttachments(parsed, dottedDir, 'req.v1', attachmentsDir)
  assert.equal(savedDotted.length, 1)
  assert.equal(savedDotted[0].path, join(dottedDir, 'req.v1-0.png'))
  assert.equal(existsSync(savedDotted[0].path), true)
})

test('PluginDriverManager close() drains in-flight onChannelEvent and skips queued events', async () => {
  const order: string[] = []
  let markFirstStarted!: () => void
  const firstStarted = new Promise<void>((resolve) => {
    markFirstStarted = resolve
  })
  let releaseFirst!: () => void
  const firstGate = new Promise<void>((resolve) => {
    releaseFirst = resolve
  })

  const mgr = new PluginDriverManager({
    publicUrl: 'http://127.0.0.1:0',
    onChannelEvent: async (_cfg, _meta, ev) => {
      order.push(`start:${ev.eventId}`)
      if (ev.eventId === 'ev-1') {
        markFirstStarted()
        await firstGate
      }
      order.push(`end:${ev.eventId}`)
    },
  })

  const fakeEntry = {
    cfg: { id: 'p1', kind: 'plugin', name: 'P1', enabled: true, settings: {} },
    pluginMeta: { sourceName: 'demo' },
    guard: {
      checkChannelEvent: () => 'allow',
      shouldEmitRateLimitLog: () => ({ emit: false, suppressed: 0 }),
    },
    stopping: false,
    circuitOpen: false,
    channelQueue: Promise.resolve(),
  }
  ;(mgr as unknown as { entries: Map<string, unknown> }).entries.set('p1', fakeEntry)

  const dispatch = (
    mgr as unknown as {
      dispatchChannelEvent: (
        entry: unknown,
        ev: { eventId: string; kind: string; threadId: string; actor: { login: string } },
      ) => void
    }
  ).dispatchChannelEvent.bind(mgr)

  dispatch(fakeEntry, { eventId: 'ev-1', kind: 'message', threadId: 't1', actor: { login: 'a' } })
  dispatch(fakeEntry, { eventId: 'ev-2', kind: 'message', threadId: 't1', actor: { login: 'a' } })

  await firstStarted
  let closeResolved = false
  const closePromise = mgr.close().then(() => {
    closeResolved = true
  })

  await new Promise((r) => setTimeout(r, 20))
  assert.equal(closeResolved, false, 'close() must wait for in-flight channelQueue handler')

  releaseFirst()
  await closePromise
  assert.equal(closeResolved, true)
  assert.deepEqual(order, ['start:ev-1', 'end:ev-1'])
})

test('PluginDriverManager handleWebhook skips awaiting channelQueue when channelEvents is empty', async () => {
  const mgr = new PluginDriverManager({ publicUrl: 'http://127.0.0.1:0' })
  let releaseQueue!: () => void
  const blockedQueue = new Promise<void>((resolve) => {
    releaseQueue = resolve
  })

  const cfg = { id: 'p1', kind: 'plugin' as const, name: 'P1', enabled: true, settings: {} }
  const fakeEntry = {
    cfg,
    settings: { timeoutMs: 1000 },
    initialized: true,
    circuitOpen: false,
    stopping: false,
    capabilities: { webhookTransform: true },
    client: {
      request: async () => ({ status: 200, body: { ok: true }, channelEvents: [] }),
    },
    channelQueue: blockedQueue,
  }
  ;(mgr as unknown as { entries: Map<string, unknown> }).entries.set('p1', fakeEntry)

  try {
    const res = await mgr.handleWebhook(cfg, {
      method: 'POST',
      headers: {},
      rawBody: Buffer.from('{}'),
    })
    assert.equal(res.status, 200)
    assert.deepEqual(res.body, { ok: true })
  } finally {
    releaseQueue()
  }
})
