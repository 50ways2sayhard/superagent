// Parity and coexistence tests for the standalone `plugins/lark-cli/` (`sa-ext/v1`) plugin:
// - Unit parity for `resolveLarkHome`, `buildLarkEnv`, and `translateLarkRawEvent`
// - Real `plugins/lark-cli/index.mjs` subprocess against a fake `lark-cli`:
//   handshake, health/check, ready marker, inbound event, reply-in-thread,
//   fallback to `+messages-send`, and `auth_required` on 403 auth failure
// - Explicit rejection of removed built-in `lark_bot` and `webhook` kinds with migration hints
// - Live `serve()` E2E: external `lark-cli` plugin loads from `plugins.yaml` and replies cleanly
//   (`sourceName: 'lark'`) running simultaneously without shadowing or reply collision
import { test } from 'node:test'
import assert from 'node:assert/strict'
import {
  chmodSync,
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  realpathSync,
  symlinkSync,
  utimesSync,
  writeFileSync,
} from 'node:fs'
import { basename, join, resolve } from 'node:path'
import {
  buildLarkEnv,
  enrichLarkEventImages,
  extractLarkImageKeys,
  resolveLarkHome,
  translateLarkRawEvent,
  // @ts-expect-error standalone zero-dep ESM plugin module without generated .d.mts
} from '../../plugins/lark-cli/lark.mjs'

const PNG_1PX_BASE64 =
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='
import { PluginDriverManager } from '../../src/adapters/sources/plugin/driver.ts'
import { validateIntegrationConfig } from '../../src/config/integrations.ts'
import { serve } from '../../src/server/serve.ts'
import { tempDir } from '../support/tmp.ts'

const LARK_PLUGIN_ENTRY = resolve(import.meta.dirname, '../../plugins/lark-cli/index.mjs')

async function waitFor(
  fn: () => boolean | Promise<boolean>,
  timeoutMs = 5_000,
  label = 'condition',
): Promise<void> {
  const deadline = Date.now() + timeoutMs
  while (Date.now() < deadline) {
    if (await fn()) return
    await new Promise((r) => setTimeout(r, 30))
  }
  throw new Error(`timed out waiting for ${label}`)
}

function writeFakeLarkCli(
  dir: string,
  opts: {
    name: string
    replyLogFile: string
    eventFile: string
    failReplyMode?: 'none' | 'transient_then_fallback' | 'auth_403'
    downloadDelayMs?: number
  },
): string {
  const binPath = join(dir, opts.name)
  const flagFile = join(dir, `${opts.name}.reply-failed`)
  const script = `#!/usr/bin/env node
import { appendFileSync, existsSync, readFileSync, unlinkSync, writeFileSync } from 'node:fs'

const args = process.argv.slice(2)
const replyLogFile = ${JSON.stringify(opts.replyLogFile)}
const eventFile = ${JSON.stringify(opts.eventFile)}
const failReplyMode = ${JSON.stringify(opts.failReplyMode ?? 'none')}
const downloadDelayMs = ${JSON.stringify(opts.downloadDelayMs ?? 0)}
const flagFile = ${JSON.stringify(flagFile)}

if (args.includes('auth') && args.includes('status')) {
  process.stdout.write(JSON.stringify({
    appId: 'cli_fake_${opts.name}',
    brand: 'feishu',
    identities: {
      bot: { available: true },
      user: { userName: 'alice', openId: 'ou_alice' },
    },
  }) + '\\n')
  process.exit(0)
}

if (args.includes('event') && args.includes('consume')) {
  process.stderr.write('[event] ready event_key=im.message.receive_v1\\n')
  const timer = setInterval(() => {
    if (!existsSync(eventFile)) return
    const raw = readFileSync(eventFile, 'utf8')
    unlinkSync(eventFile)
    for (const line of raw.split('\\n')) {
      const trimmed = line.trim()
      if (trimmed) process.stdout.write(trimmed + '\\n')
    }
  }, 25)
  process.stdin.resume()
  process.stdin.on('end', () => {
    clearInterval(timer)
    process.exit(0)
  })
  process.on('SIGTERM', () => {
    clearInterval(timer)
    process.exit(0)
  })
} else if (args.includes('+messages-reply')) {
  if (failReplyMode === 'auth_403') {
    process.stderr.write('unauthorized: invalid bot token\\n')
    process.exit(1)
  }
  if (failReplyMode === 'transient_then_fallback' && !existsSync(flagFile)) {
    writeFileSync(flagFile, '1', 'utf8')
    process.stderr.write('message reply target unavailable\\n')
    process.exit(1)
  }
  appendFileSync(replyLogFile, JSON.stringify({ cmd: 'reply', args }) + '\\n', 'utf8')
  process.stdout.write(JSON.stringify({ ok: true, data: { message_id: 'om_fake_reply' } }) + '\\n')
  process.exit(0)
} else if (args.includes('+messages-resources-download')) {
  const keyIdx = args.indexOf('--file-key')
  const outIdx = args.indexOf('--output')
  const fileKey = keyIdx >= 0 ? args[keyIdx + 1] : ''
  const output = outIdx >= 0 ? args[outIdx + 1] : 'image'
  const finish = () => {
    if (fileKey.includes('fail')) {
      process.stderr.write('resource download failed: ' + fileKey + '\\n')
      process.exit(1)
    }
    writeFileSync(output + '.png', Buffer.from(${JSON.stringify(PNG_1PX_BASE64)}, 'base64'))
    process.stdout.write(JSON.stringify({ ok: true, data: { output: output + '.png' } }) + '\\n')
    process.exit(0)
  }
  if (downloadDelayMs > 0) {
    setTimeout(finish, downloadDelayMs)
  } else {
    finish()
  }
} else if (args.includes('+messages-send')) {
  appendFileSync(replyLogFile, JSON.stringify({ cmd: 'send', args }) + '\\n', 'utf8')
  process.stdout.write(JSON.stringify({ ok: true, data: { message_id: 'om_fake_send' } }) + '\\n')
  process.exit(0)
} else {
  process.stderr.write('unsupported fake lark-cli args: ' + args.join(' ') + '\\n')
  process.exit(1)
}
`
  writeFileSync(binPath, script, 'utf8')
  chmodSync(binPath, 0o755)
  return binPath
}

test('plugins/lark-cli/lark.mjs preserves resolveLarkHome, buildLarkEnv, and translateLarkRawEvent parity', () => {
  const root = tempDir('sa-lark-plugin-unit-')
  const realHome = join(root, 'real-home')
  const fakeHome = join(root, 'profile-home')
  mkdirSync(join(realHome, '.lark-cli'), { recursive: true })
  mkdirSync(fakeHome, { recursive: true })
  symlinkSync(join(realHome, '.lark-cli'), join(fakeHome, '.lark-cli'))

  assert.equal(resolveLarkHome({ HOME: fakeHome }), realpathSync(realHome))
  const env = buildLarkEnv({ HOME: fakeHome, PATH: '/usr/bin', HUB_SECRET: 'nope' })
  assert.equal(env.HOME, realpathSync(realHome))
  assert.equal(env.HUB_SECRET, undefined)

  // Bot self-message ignored
  assert.equal(
    translateLarkRawEvent(
      {
        message_id: 'om_0',
        chat_id: 'oc_1',
        sender_id: 'ou_bot',
        sender_type: 'bot',
        content: 'hi',
      },
      {},
    ),
    null,
  )

  // Group message without mention ignored under p2p_and_mention
  assert.equal(
    translateLarkRawEvent(
      {
        message_id: 'om_1',
        chat_id: 'oc_g',
        chat_type: 'group',
        sender_id: 'ou_a',
        sender_type: 'user',
        content: 'chatter',
      },
      { chatMode: 'p2p_and_mention' },
    ),
    null,
  )

  // Group message ignored under p2p_only
  assert.equal(
    translateLarkRawEvent(
      {
        message_id: 'om_2',
        chat_id: 'oc_g',
        chat_type: 'group',
        sender_id: 'ou_a',
        sender_type: 'user',
        content: '@SuperBot yo',
        mentions: [{ id: 'ou_bot', name: 'SuperBot' }],
      },
      { chatMode: 'p2p_only' },
    ),
    null,
  )

  // Group mention stripped & thread anchored
  const grp = translateLarkRawEvent(
    {
      message_id: 'om_3',
      chat_id: 'oc_g',
      chat_type: 'group',
      sender_id: 'ou_a',
      sender_type: 'user',
      content: '@_user_1 @SuperBot check status',
      mentions: [{ id: 'ou_bot', key: '@_user_1', name: 'SuperBot' }],
      root_id: 'om_root',
    },
    { chatMode: 'p2p_and_mention', botNames: ['SuperBot'], replyInThread: true },
  )
  assert.ok(grp)
  assert.equal(grp.addressed, 'mention')
  assert.equal(grp.text, 'check status')
  assert.equal(grp.threadId, 'oc_g:om_root')
  assert.equal(grp.replyAddress.replyInThread, true)

  // Interactive card prefixed with title
  const card = translateLarkRawEvent(
    {
      message_id: 'om_4',
      chat_id: 'oc_p',
      chat_type: 'p2p',
      sender_id: 'ou_a',
      sender_type: 'user',
      message_type: 'interactive',
      content: JSON.stringify({ header: { title: { content: 'Deploy Alert' } } }),
    },
    {},
  )
  assert.ok(card)
  assert.ok(card.text.startsWith('[Interactive Card: Deploy Alert]\n'))
})

test('lark-cli external plugin handles ready marker, inbound event, reply fallback, and auth_required', async (t) => {
  const dir = tempDir('sa-lark-plugin-drv-')
  const replyLogFile = join(dir, 'replies.jsonl')
  const eventFile = join(dir, 'events.jsonl')
  const fakeBin = writeFakeLarkCli(dir, {
    name: 'fake-lark-cli',
    replyLogFile,
    eventFile,
    failReplyMode: 'transient_then_fallback',
  })

  const received: Array<{
    sourceName: string
    eventId: string
    text?: string
    replyAddress: Record<string, unknown>
  }> = []
  const mgr = new PluginDriverManager({
    publicUrl: 'http://127.0.0.1:0',
    dataRoot: join(dir, 'data'),
    onChannelEvent: (_cfg, meta, ev) => {
      received.push({
        sourceName: meta.sourceName,
        eventId: ev.eventId,
        text: ev.text,
        replyAddress: ev.replyAddress,
      })
    },
  })
  t.after(() => mgr.close())

  const cfg = validateIntegrationConfig({
    id: 'lark-ext',
    kind: 'plugin',
    name: 'Lark Ext',
    enabled: true,
    settings: {
      command: process.execPath,
      args: [LARK_PLUGIN_ENTRY],
      config: { binary: fakeBin, chatMode: 'p2p_and_mention', replyInThread: true },
    },
  })
  await mgr.sync([cfg])

  await waitFor(() => mgr.getStatus('lark-ext').state === 'connected', 5_000, 'lark-ext connected')
  const status = mgr.getStatus('lark-ext')
  assert.equal(status.pluginMeta?.sourceName, 'lark')
  assert.equal(status.pluginMeta?.display?.label, 'Lark')
  assert.doesNotMatch(status.detail ?? '', /[\u4e00-\u9fff]/)

  const testRes = await mgr.testConnection(cfg)
  assert.equal(testRes.ok, true)
  assert.match(testRes.summary, /cli_fake_fake-lark-cli/)
  assert.doesNotMatch(testRes.summary, /[\u4e00-\u9fff]/)

  // auth/begin returns external_cli login command for GUI wizard
  const authBegin = await mgr.beginAuth('lark-ext')
  assert.equal(authBegin.ok, true)
  assert.equal(authBegin.mode, 'external_cli')
  assert.match(authBegin.loginCommand ?? '', /lark-cli auth login/)
  assert.doesNotMatch(authBegin.message ?? '', /[\u4e00-\u9fff]/)

  // Inbound message
  writeFileSync(
    eventFile,
    `${JSON.stringify({
      message_id: 'om_in_1',
      chat_id: 'oc_group_1',
      chat_type: 'group',
      sender_id: 'ou_alice',
      sender_type: 'user',
      content: '@Bot hi plugin',
      mentions: [{ id: 'ou_bot', name: 'Bot' }],
    })}\n`,
    'utf8',
  )
  await waitFor(() => received.length === 1, 5_000, 'inbound lark plugin message')
  assert.equal(received[0].text, 'hi plugin')

  // First reply fails in +messages-reply and falls back to +messages-send
  await mgr.sendChannelReply('lark-ext', received[0].replyAddress, 'fallback reply')
  const sent1 = JSON.parse(readFileSync(replyLogFile, 'utf8').trim().split('\n')[0]) as {
    cmd: string
    args: string[]
  }
  assert.equal(sent1.cmd, 'send')
  assert.ok(sent1.args.includes('--chat-id'))

  // Second reply succeeds directly via +messages-reply --reply-in-thread
  await mgr.sendChannelReply('lark-ext', received[0].replyAddress, 'direct thread reply')
  const sent2 = JSON.parse(readFileSync(replyLogFile, 'utf8').trim().split('\n')[1]) as {
    cmd: string
    args: string[]
  }
  assert.equal(sent2.cmd, 'reply')
  assert.ok(sent2.args.includes('--reply-in-thread'))

  // Auth failure transitions plugin status to auth_required with non-transient 403 error
  const authDir = tempDir('sa-lark-plugin-auth-')
  const authBin = writeFakeLarkCli(authDir, {
    name: 'fake-lark-auth',
    replyLogFile: join(authDir, 'replies.jsonl'),
    eventFile: join(authDir, 'events.jsonl'),
    failReplyMode: 'auth_403',
  })
  const authCfg = validateIntegrationConfig({
    id: 'lark-auth-fail',
    kind: 'plugin',
    name: 'Lark Auth Fail',
    enabled: true,
    settings: {
      command: process.execPath,
      args: [LARK_PLUGIN_ENTRY],
      config: { binary: authBin },
    },
  })
  await mgr.sync([cfg, authCfg])
  await waitFor(
    () => mgr.getStatus('lark-auth-fail').state === 'connected',
    5_000,
    'lark-auth-fail connected',
  )
  await assert.rejects(
    () => mgr.sendChannelReply('lark-auth-fail', { chatId: 'oc_1', messageId: 'om_1' }, 'nope'),
    (err: unknown) => {
      const e = err as { status?: number; transient?: boolean }
      return e.status === 403 && e.transient === false
    },
  )
  await waitFor(
    () => mgr.getStatus('lark-auth-fail').state === 'auth_required',
    3_000,
    'auth_required status',
  )
})

test('removed built-in lark_bot and webhook kinds fail explicitly with migration hints', () => {
  assert.throws(
    () =>
      validateIntegrationConfig({
        id: 'old-lark',
        kind: 'lark_bot',
        name: 'Old Lark',
        enabled: true,
        settings: { chatMode: 'p2p_and_mention' },
      }),
    /built-in kind "lark_bot" has been removed.*lark-cli.*plugins\.yaml/i,
  )
  assert.throws(
    () =>
      validateIntegrationConfig({
        id: 'old-wh',
        kind: 'webhook',
        name: 'Old WH',
        enabled: true,
        settings: { preset: 'gitlab', defaultTarget: { kind: 'watches_only' } },
      }),
    /built-in kind "webhook" has been removed.*plugins\.yaml/i,
  )
})

test('external lark-cli plugin runs standalone on live Hub and persists to plugins.yaml', async (t) => {
  const dir = tempDir('sa-lark-live-')
  const pluginReplies = join(dir, 'plugin-replies.jsonl')
  const pluginEvents = join(dir, 'plugin-events.jsonl')

  const pluginBin = writeFakeLarkCli(dir, {
    name: 'fake-lark-plugin',
    replyLogFile: pluginReplies,
    eventFile: pluginEvents,
  })

  const served = await serve(
    {
      port: 0,
      publicUrl: 'http://127.0.0.1:0',
      db: join(dir, 'hub.db'),
      admin: { login: 'admin' },
      allowlist: ['admin', 'alice'],
    },
    () => {},
  )
  t.after(() => served.close())

  const addr = served.server.address()
  assert.ok(addr && typeof addr === 'object')
  const baseUrl = `http://127.0.0.1:${addr.port}`
  const token = served.hub.users.add('admin-cli', { admin: true })

  const post = async (op: string, body: Record<string, unknown>) => {
    const res = await fetch(`${baseUrl}/api/v1/${op}`, {
      method: 'POST',
      headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
      body: JSON.stringify(body),
    })
    return { status: res.status, data: (await res.json()) as Record<string, any> }
  }
  const get = async (op: string) => {
    const res = await fetch(`${baseUrl}/api/v1/${op}`, {
      headers: { authorization: `Bearer ${token}` },
    })
    return { status: res.status, data: (await res.json()) as Record<string, any> }
  }

  assert.equal(
    (
      await post('integrations/save', {
        integration: {
          id: 'lark-plugin-ext',
          kind: 'plugin',
          name: 'External Lark Plugin',
          enabled: true,
          settings: {
            command: process.execPath,
            args: [LARK_PLUGIN_ENTRY],
            config: {
              binary: pluginBin,
              chatMode: 'p2p_and_mention',
            },
            policy: {
              allowedSenders: ['ou_alice'],
              actorLogin: 'alice',
            },
          },
        },
      })
    ).status,
    200,
  )
  assert.ok(existsSync(join(dir, 'plugins.yaml')))
  assert.equal(existsSync(join(dir, 'mcps.yaml')), false)

  await waitFor(
    async () => {
      const cur = await get('integrations')
      const list = cur.data.integrations as Array<{ id: string; status: { state: string } }>
      const p = list.find((i) => i.id === 'lark-plugin-ext')
      return p?.status.state === 'connected'
    },
    5_000,
    'lark-cli plugin connected',
  )

  writeFileSync(
    pluginEvents,
    `${JSON.stringify({
      message_id: 'om_plugin_1',
      chat_id: 'oc_plugin',
      chat_type: 'p2p',
      sender_id: 'ou_alice',
      sender_type: 'user',
      content: 'task for external plugin',
    })}\n`,
    'utf8',
  )

  await waitFor(
    () => existsSync(pluginReplies) && readFileSync(pluginReplies, 'utf8').trim().length > 0,
    6_000,
    'external plugin reply delivered',
  )

  const pReply = JSON.parse(readFileSync(pluginReplies, 'utf8').trim().split('\n')[0]) as {
    args: string[]
  }
  assert.ok(pReply.args.includes('om_plugin_1'))
})

test('lark-cli external plugin reports setup_required with remediation when binary is missing', async (t) => {
  const dir = tempDir('sa-lark-plugin-missing-')
  const missingBin = join(dir, 'definitely-missing-lark-cli')
  const mgr = new PluginDriverManager({
    publicUrl: 'http://127.0.0.1:0',
    dataRoot: join(dir, 'data'),
  })
  t.after(() => mgr.close())

  const cfg = validateIntegrationConfig({
    id: 'lark-missing',
    kind: 'plugin',
    name: 'Lark Missing',
    enabled: true,
    settings: {
      command: process.execPath,
      args: [LARK_PLUGIN_ENTRY],
      config: { binary: missingBin },
    },
  })
  await mgr.sync([cfg])

  await waitFor(
    () => mgr.getStatus('lark-missing').state === 'setup_required',
    5_000,
    'setup_required status',
  )
  const st = mgr.getStatus('lark-missing')
  assert.equal(st.state, 'setup_required')
  assert.deepEqual(st.remediation?.missing, ['lark-cli'])
  assert.match(st.remediation?.installCommand ?? '', /brew install/)
  assert.doesNotMatch(st.remediation?.summary ?? '', /[\u4e00-\u9fff]/)

  const testRes = await mgr.testConnection(cfg)
  assert.equal(testRes.ok, false)
  assert.equal(testRes.details?.state, 'setup_required')
  assert.doesNotMatch(testRes.summary, /[\u4e00-\u9fff]/)
  assert.match(
    (testRes.details?.remediation as { installCommand?: string } | undefined)?.installCommand ?? '',
    /brew install/,
  )
})

test('extractLarkImageKeys and enrichLarkEventImages handle post images, pure image messages, and failures', async () => {
  const dir = tempDir('sa-lark-images-unit-')
  const dataDir = join(dir, 'plugin-data')
  assert.deepEqual(
    extractLarkImageKeys(
      'hello\n![Image](img_v3_a)\n![Diagram](img_v3_b)\n![Dup](img_v3_a)',
      'post',
    ),
    ['img_v3_a', 'img_v3_b'],
  )
  assert.deepEqual(extractLarkImageKeys('{"image_key":"img_v3_json"}', 'image'), ['img_v3_json'])
  assert.deepEqual(extractLarkImageKeys('[image: img_v3_bracket]', 'image'), ['img_v3_bracket'])
  assert.deepEqual(extractLarkImageKeys('img_v3_bare', 'image'), ['img_v3_bare'])

  // Rich post with one downloadable image and one failing image
  const postRaw = {
    message_id: 'om_img_post',
    chat_id: 'oc_1',
    chat_type: 'p2p',
    sender_id: 'ou_alice',
    sender_type: 'user',
    message_type: 'post',
    content: '总结如下\n![Image](img_v3_ok)\n![Broken](img_v3_fail)',
  }
  const postTranslated = translateLarkRawEvent(postRaw, {})
  assert.ok(postTranslated)
  const postEnriched = await enrichLarkEventImages(
    postRaw,
    postTranslated,
    {},
    {
      dataDir,
      exec: async (_bin: string, args: string[], opts: { cwd?: string }) => {
        const key = args[args.indexOf('--file-key') + 1]
        if (key === 'img_v3_fail') throw new Error('download timeout')
        const outFile = join(opts.cwd!, 'image.png')
        writeFileSync(outFile, Buffer.from(PNG_1PX_BASE64, 'base64'))
        return { stdout: '', stderr: '', json: { ok: true, data: { output: 'image.png' } } }
      },
    },
  )
  assert.equal(postEnriched.event.images?.length, 1)
  assert.equal(postEnriched.event.images?.[0].mimeType, 'image/png')
  assert.ok(existsSync(postEnriched.event.images?.[0].path ?? ''))
  assert.equal(postEnriched.event.text.includes('![Image](img_v3_ok)'), false)
  assert.equal(postEnriched.event.text.includes('![Broken](img_v3_fail)'), false)
  assert.match(postEnriched.event.text, /\[飞书图片下载失败: img_v3_fail\]/)
  assert.equal(postEnriched.warnings.length, 1)

  // Pure image message with inline base64 fallback (no dataDir)
  const pureRaw = {
    message_id: 'om_img_only',
    chat_id: 'oc_1',
    chat_type: 'p2p',
    sender_id: 'ou_alice',
    sender_type: 'user',
    message_type: 'image',
    content: '![Image](img_v3_only)',
  }
  const pureTranslated = translateLarkRawEvent(pureRaw, {})
  assert.ok(pureTranslated)
  const pureEnriched = await enrichLarkEventImages(
    pureRaw,
    pureTranslated,
    {},
    {
      dataDir: '',
      exec: async (_bin: string, _args: string[], opts: { cwd?: string }) => {
        writeFileSync(join(opts.cwd!, 'image.png'), Buffer.from(PNG_1PX_BASE64, 'base64'))
        return { stdout: '', stderr: '', json: { ok: true, data: { output: 'image.png' } } }
      },
    },
  )
  assert.equal(pureEnriched.event.text, '')
  assert.equal(pureEnriched.event.images?.[0].data, PNG_1PX_BASE64)
  assert.equal(pureEnriched.event.images?.[0].mimeType, 'image/png')
})

test('external lark-cli plugin downloads inbound image into Hub attachments and strips broken markdown', async (t) => {
  const dir = tempDir('sa-lark-img-e2e-')
  const pluginReplies = join(dir, 'replies.jsonl')
  const pluginEvents = join(dir, 'events.jsonl')
  const pluginBin = writeFakeLarkCli(dir, {
    name: 'fake-lark-img',
    replyLogFile: pluginReplies,
    eventFile: pluginEvents,
  })

  const served = await serve(
    {
      port: 0,
      publicUrl: 'http://127.0.0.1:0',
      db: join(dir, 'hub.db'),
      admin: { login: 'admin' },
      allowlist: ['admin', 'alice'],
    },
    () => {},
  )
  t.after(() => served.close())

  const addr = served.server.address()
  assert.ok(addr && typeof addr === 'object')
  const baseUrl = `http://127.0.0.1:${addr.port}`
  const token = served.hub.users.add('admin-cli', { admin: true })

  const saveRes = await fetch(`${baseUrl}/api/v1/integrations/save`, {
    method: 'POST',
    headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
    body: JSON.stringify({
      integration: {
        id: 'lark-img-ext',
        kind: 'plugin',
        name: 'External Lark Image Plugin',
        enabled: true,
        settings: {
          command: process.execPath,
          args: [LARK_PLUGIN_ENTRY],
          config: { binary: pluginBin, chatMode: 'p2p_and_mention' },
          policy: { allowedSenders: ['ou_alice'], actorLogin: 'alice' },
        },
      },
    }),
  })
  assert.equal(saveRes.status, 200)

  await waitFor(
    async () => {
      const res = await fetch(`${baseUrl}/api/v1/integrations`, {
        headers: { authorization: `Bearer ${token}` },
      })
      const data = (await res.json()) as {
        integrations: Array<{ id: string; status: { state: string } }>
      }
      return data.integrations.find((i) => i.id === 'lark-img-ext')?.status.state === 'connected'
    },
    5_000,
    'lark-img-ext connected',
  )

  writeFileSync(
    pluginEvents,
    `${JSON.stringify({
      message_id: 'om_img_e2e_1',
      chat_id: 'oc_img',
      chat_type: 'p2p',
      sender_id: 'ou_alice',
      sender_type: 'user',
      message_type: 'post',
      content: '请看这张图\n![Image](img_v3_e2e_ok)',
    })}\n`,
    'utf8',
  )

  let personEntry: { text: string; images?: Array<{ data: string; mimeType: string }> } | undefined
  await waitFor(
    async () => {
      const res = await fetch(`${baseUrl}/api/v1/conversation`, {
        headers: { authorization: `Bearer ${token}` },
      })
      const data = (await res.json()) as {
        items?: Array<{
          speaker: string
          triggerId?: string
          text: string
          images?: Array<{ data: string; mimeType: string }>
        }>
      }
      const found = (data.items ?? []).find(
        (item) => item.triggerId === 'lark:lark-img-ext:om_img_e2e_1' && item.speaker === 'person',
      )
      if (found) {
        personEntry = found
        return true
      }
      return false
    },
    6_000,
    'conversation person entry with image',
  )

  assert.ok(personEntry)
  assert.equal(personEntry.text.includes('![Image](img_v3_e2e_ok)'), false)
  assert.match(personEntry.text, /请看这张图/)
  assert.equal(personEntry.images?.length, 1)
  assert.equal(personEntry.images?.[0].mimeType, 'image/png')
  assert.equal(personEntry.images?.[0].data, PNG_1PX_BASE64)

  const attachmentsDir = join(dir, 'attachments')
  assert.ok(existsSync(attachmentsDir))
  const savedSubdirs = readdirSync(attachmentsDir)
  assert.ok(savedSubdirs.length >= 1)
  const savedFiles = savedSubdirs.flatMap((d) => readdirSync(join(attachmentsDir, d)))
  assert.ok(savedFiles.some((f) => f.endsWith('.png')))

  const inboxDir = join(dir, 'plugin-data', 'lark-img-ext', 'inbox-media')
  if (existsSync(inboxDir)) {
    assert.deepEqual(readdirSync(inboxDir), [])
  }
})

test('delayed multi-image event in Chat A does not block plain-text event in Chat B while preserving Chat A order', async (t) => {
  const dir = tempDir('sa-lark-per-chat-queue-')
  const replyLogFile = join(dir, 'replies.jsonl')
  const eventFile = join(dir, 'events.jsonl')
  const fakeBin = writeFakeLarkCli(dir, {
    name: 'fake-lark-slow-img',
    replyLogFile,
    eventFile,
    downloadDelayMs: 250,
  })

  const received: Array<{
    eventId: string
    chatId: string
    text: string
    imageCount: number
    atMs: number
  }> = []
  const mgr = new PluginDriverManager({
    publicUrl: 'http://127.0.0.1:0',
    dataRoot: join(dir, 'data'),
    onChannelEvent: (_cfg, _meta, ev) => {
      received.push({
        eventId: ev.eventId,
        chatId: String(ev.replyAddress.chatId ?? ''),
        text: ev.text ?? '',
        imageCount: ev.images?.length ?? 0,
        atMs: Date.now(),
      })
    },
  })
  t.after(() => mgr.close())

  const cfg = validateIntegrationConfig({
    id: 'lark-hol',
    kind: 'plugin',
    name: 'Lark HOL',
    enabled: true,
    settings: {
      command: process.execPath,
      args: [LARK_PLUGIN_ENTRY],
      config: { binary: fakeBin, chatMode: 'p2p_and_mention' },
    },
  })
  await mgr.sync([cfg])
  await waitFor(() => mgr.getStatus('lark-hol').state === 'connected', 5_000, 'lark-hol connected')

  const chatAMultiImg = {
    message_id: 'om_a_1',
    chat_id: 'oc_chat_a',
    chat_type: 'p2p',
    sender_id: 'ou_alice',
    sender_type: 'user',
    message_type: 'post',
    content: [
      'Chat A images',
      '![1](img_v3_a1)',
      '![2](img_v3_a2)',
      '![3](img_v3_a3)',
      '![4](img_v3_a4)',
      '![5](img_v3_a5)',
      '![6](img_v3_a6)',
    ].join('\n'),
  }
  const chatBPlainText = {
    message_id: 'om_b_1',
    chat_id: 'oc_chat_b',
    chat_type: 'p2p',
    sender_id: 'ou_bob',
    sender_type: 'user',
    content: 'urgent question from chat B',
  }
  const chatAFollowUp = {
    message_id: 'om_a_2',
    chat_id: 'oc_chat_a',
    chat_type: 'p2p',
    sender_id: 'ou_alice',
    sender_type: 'user',
    content: 'follow-up in chat A',
  }

  writeFileSync(
    eventFile,
    `${JSON.stringify(chatAMultiImg)}\n${JSON.stringify(chatBPlainText)}\n${JSON.stringify(chatAFollowUp)}\n`,
    'utf8',
  )

  await waitFor(() => received.length === 3, 6_000, 'all 3 inbound events delivered')

  assert.deepEqual(
    received.map((r) => r.eventId),
    ['om_b_1', 'om_a_1', 'om_a_2'],
  )
  assert.equal(received[0].text, 'urgent question from chat B')
  assert.equal(received[1].imageCount, 6)
  assert.equal(received[2].text, 'follow-up in chat A')
})

test('enrichLarkEventImages preserves deterministic order under out-of-order parallel downloads and enforces concurrency bounds', async () => {
  const dir = tempDir('sa-lark-parallel-order-')
  const dataDir = join(dir, 'plugin-data')
  const keys = ['img_v3_1', 'img_v3_2', 'img_v3_3', 'img_v3_4', 'img_v3_5', 'img_v3_6']
  const delays: Record<string, number> = {
    img_v3_1: 120,
    img_v3_2: 20,
    img_v3_3: 90,
    img_v3_4: 15,
    img_v3_5: 60,
    img_v3_6: 10,
  }
  const failKeys = new Set(['img_v3_2', 'img_v3_5'])

  let inFlight = 0
  let maxInFlight = 0

  const raw = {
    message_id: 'om_parallel_1',
    chat_id: 'oc_parallel',
    chat_type: 'p2p',
    sender_id: 'ou_alice',
    sender_type: 'user',
    message_type: 'post',
    content: keys.map((k, idx) => `item ${idx + 1}: ![img](${k})`).join('\n'),
  }
  const translated = translateLarkRawEvent(raw, {})
  assert.ok(translated)

  const enriched = await enrichLarkEventImages(
    raw,
    translated,
    {},
    {
      dataDir,
      exec: async (_bin: string, args: string[], opts: { cwd?: string }) => {
        const key = args[args.indexOf('--file-key') + 1]
        inFlight += 1
        if (inFlight > maxInFlight) maxInFlight = inFlight
        try {
          await new Promise((r) => setTimeout(r, delays[key] ?? 10))
          if (failKeys.has(key)) throw new Error(`boom-${key}`)
          const fileName = `${key}.png`
          writeFileSync(join(opts.cwd!, fileName), Buffer.from(PNG_1PX_BASE64, 'base64'))
          return { stdout: '', stderr: '', json: { ok: true, data: { output: fileName } } }
        } finally {
          inFlight -= 1
        }
      },
    },
  )

  assert.equal(maxInFlight, 3)
  assert.deepEqual(
    enriched.event.images?.map((img: { path: string }) => basename(img.path)),
    ['img_v3_1.png', 'img_v3_3.png', 'img_v3_4.png', 'img_v3_6.png'],
  )
  assert.deepEqual(enriched.warnings, [
    'failed to download lark image img_v3_2: boom-img_v3_2',
    'failed to download lark image img_v3_5: boom-img_v3_5',
  ])
  assert.equal(
    enriched.event.text,
    [
      'item 1: ',
      'item 2: [飞书图片下载失败: img_v3_2]',
      'item 3: ',
      'item 4: ',
      'item 5: [飞书图片下载失败: img_v3_5]',
      'item 6:',
    ].join('\n'),
  )

  // Verify global concurrency cap (default 6) across 3 concurrent chats (9 total workers)
  let globalInFlight = 0
  let maxGlobalInFlight = 0
  const makeChatCall = (chatIdx: number) => {
    const chatRaw = {
      message_id: `om_global_${chatIdx}`,
      chat_id: `oc_global_${chatIdx}`,
      chat_type: 'p2p',
      sender_id: 'ou_alice',
      sender_type: 'user',
      message_type: 'post',
      content: keys.map((k) => `![img](${k}_${chatIdx})`).join('\n'),
    }
    const chatTranslated = translateLarkRawEvent(chatRaw, {})
    assert.ok(chatTranslated)
    return enrichLarkEventImages(
      chatRaw,
      chatTranslated,
      {},
      {
        dataDir,
        exec: async (_bin: string, _args: string[], opts: { cwd?: string }) => {
          globalInFlight += 1
          if (globalInFlight > maxGlobalInFlight) maxGlobalInFlight = globalInFlight
          try {
            await new Promise((r) => setTimeout(r, 40))
            writeFileSync(join(opts.cwd!, 'image.png'), Buffer.from(PNG_1PX_BASE64, 'base64'))
            return { stdout: '', stderr: '', json: { ok: true, data: { output: 'image.png' } } }
          } finally {
            globalInFlight -= 1
          }
        },
      },
    )
  }

  await Promise.all([makeChatCall(1), makeChatCall(2), makeChatCall(3)])
  assert.ok(maxGlobalInFlight <= 6, `expected global concurrency <= 6, got ${maxGlobalInFlight}`)
  assert.ok(
    maxGlobalInFlight >= 4,
    `expected cross-chat parallelism >= 4, got ${maxGlobalInFlight}`,
  )
})

test('enrichLarkEventImages throttles expired media pruning to once per 60s and cleans up on abort', async () => {
  const dir = tempDir('sa-lark-prune-abort-')
  const dataDir = join(dir, 'plugin-data')
  const inboxMedia = join(dataDir, 'inbox-media')
  mkdirSync(inboxMedia, { recursive: true })

  const createExpiredDir = (name: string, nowMs: number) => {
    const full = join(inboxMedia, name)
    mkdirSync(full, { recursive: true })
    const oldDate = new Date(nowMs - 30 * 60_000)
    utimesSync(full, oldDate, oldDate)
    return full
  }

  const fastExec = async (_bin: string, _args: string[], opts: { cwd?: string }) => {
    writeFileSync(join(opts.cwd!, 'image.png'), Buffer.from(PNG_1PX_BASE64, 'base64'))
    return { stdout: '', stderr: '', json: { ok: true, data: { output: 'image.png' } } }
  }

  const raw = {
    message_id: 'om_prune_1',
    chat_id: 'oc_prune',
    chat_type: 'p2p',
    sender_id: 'ou_alice',
    sender_type: 'user',
    message_type: 'image',
    content: '![Image](img_v3_prune)',
  }
  const translated = translateLarkRawEvent(raw, {})
  assert.ok(translated)

  let fakeNow = 1_700_000_000_000
  const expired1 = createExpiredDir('expired-1', fakeNow)
  await enrichLarkEventImages(raw, translated, {}, { dataDir, exec: fastExec, now: () => fakeNow })
  assert.equal(existsSync(expired1), false)

  // Within 60s window: pruning is throttled
  fakeNow += 30_000
  const expired2 = createExpiredDir('expired-2', fakeNow)
  await enrichLarkEventImages(raw, translated, {}, { dataDir, exec: fastExec, now: () => fakeNow })
  assert.equal(existsSync(expired2), true)

  // Past 60s window: pruning runs again
  fakeNow += 31_000
  await enrichLarkEventImages(raw, translated, {}, { dataDir, exec: fastExec, now: () => fakeNow })
  assert.equal(existsSync(expired2), false)

  // Abort cleanup removes staging directories for both completed and in-flight downloads
  const abortDataDir = join(dir, 'abort-data')
  const abortInbox = join(abortDataDir, 'inbox-media')
  const controller = new AbortController()
  const abortRaw = {
    message_id: 'om_abort_1',
    chat_id: 'oc_abort',
    chat_type: 'p2p',
    sender_id: 'ou_alice',
    sender_type: 'user',
    message_type: 'post',
    content: '![1](img_v3_fast)\n![2](img_v3_slow)',
  }
  const abortTranslated = translateLarkRawEvent(abortRaw, {})
  assert.ok(abortTranslated)

  let slowStarted!: () => void
  const slowStartedPromise = new Promise<void>((r) => {
    slowStarted = r
  })
  const enrichPromise = enrichLarkEventImages(
    abortRaw,
    abortTranslated,
    {},
    {
      dataDir: abortDataDir,
      signal: controller.signal,
      exec: async (_bin: string, args: string[], opts: { cwd?: string; signal?: AbortSignal }) => {
        const key = args[args.indexOf('--file-key') + 1]
        if (key === 'img_v3_fast') {
          writeFileSync(join(opts.cwd!, 'image.png'), Buffer.from(PNG_1PX_BASE64, 'base64'))
          return { stdout: '', stderr: '', json: { ok: true, data: { output: 'image.png' } } }
        }
        slowStarted()
        await new Promise<void>((_resolve, reject) => {
          opts.signal?.addEventListener('abort', () => reject(new Error('aborted')), { once: true })
        })
        return { stdout: '', stderr: '', json: { ok: true } }
      },
    },
  )

  await slowStartedPromise
  // Give img_v3_fast a tick to finish staging before aborting
  await new Promise((r) => setTimeout(r, 20))
  controller.abort()
  await enrichPromise

  assert.deepEqual(readdirSync(abortInbox), [])
})
