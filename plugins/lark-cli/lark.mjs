// Self-contained Feishu / Lark CLI helpers and event translator for the `lark-cli`
// `sa-ext/v1` plugin. Zero imports outside Node built-ins.
import { execFile } from 'node:child_process'
import { createHash, randomUUID } from 'node:crypto'
import {
  closeSync,
  existsSync,
  mkdirSync,
  openSync,
  readdirSync,
  readFileSync,
  readSync,
  realpathSync,
  rmSync,
  statSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, resolve, sep } from 'node:path'

export const DEFAULT_LARK_CLI_BINARY = '/opt/homebrew/bin/lark-cli'
const MAX_REPLY_CHARS = 12_000
const DEFAULT_EXEC_TIMEOUT_MS = 20_000
const MAX_LARK_IMAGES = 6
const MAX_LARK_IMAGE_BYTES = 4 * 1024 * 1024
const MAX_INLINE_IMAGE_BYTES = 160 * 1024
const MEDIA_TTL_MS = 15 * 60_000
const MARKDOWN_IMAGE_KEY_RE = /!\[[^\]]*\]\((img_[A-Za-z0-9_-]+)\)/g

const SAFE_BASE_ENV_KEYS = [
  'PATH',
  'HOME',
  'USER',
  'LANG',
  'LC_ALL',
  'TMPDIR',
  'TEMP',
  'TMP',
  'SHELL',
  'TERM',
  'NO_COLOR',
  'SSL_CERT_FILE',
  'NODE_EXTRA_CA_CERTS',
  'HTTP_PROXY',
  'HTTPS_PROXY',
  'NO_PROXY',
  'http_proxy',
  'https_proxy',
  'no_proxy',
]

/**
 * Resolves symlinked `~/.lark-cli` so macOS Unix domain socket paths inside
 * long profile `HOME` directories stay within the 104-byte `sun_path` limit.
 */
export function resolveLarkHome(baseEnv = process.env) {
  const home = baseEnv.HOME
  if (!home) return undefined
  const larkDir = join(home, '.lark-cli')
  if (!existsSync(larkDir)) return home
  try {
    return dirname(realpathSync(larkDir))
  } catch {
    return home
  }
}

export function buildLarkEnv(baseEnv = process.env) {
  const out = {}
  for (const key of SAFE_BASE_ENV_KEYS) {
    if (baseEnv[key] !== undefined) out[key] = baseEnv[key]
  }
  const resolvedHome = resolveLarkHome(baseEnv)
  if (resolvedHome) out.HOME = resolvedHome
  return out
}

export function larkBinaryPath(config) {
  return typeof config?.binary === 'string' && config.binary.trim()
    ? config.binary.trim()
    : DEFAULT_LARK_CLI_BINARY
}

export function larkProfileArgs(config) {
  const profile = typeof config?.profile === 'string' ? config.profile.trim() : ''
  return profile ? ['--profile', profile] : []
}

export function isAuthOrPermissionError(err) {
  const msg = (err instanceof Error ? err.message : String(err)).toLowerCase()
  return /permission|unauthorized|forbidden|scope|token|auth|not logged in|login required/.test(msg)
}

export function isRateLimitError(err) {
  const msg = (err instanceof Error ? err.message : String(err)).toLowerCase()
  return /rate limit|too many requests|429/.test(msg)
}

export function execLarkCli(binary, args, opts = {}) {
  return new Promise((resolve, reject) => {
    execFile(
      binary,
      args,
      {
        ...(opts.cwd ? { cwd: opts.cwd } : {}),
        env: opts.env ?? buildLarkEnv(),
        timeout: opts.timeoutMs ?? DEFAULT_EXEC_TIMEOUT_MS,
        maxBuffer: 4 * 1024 * 1024,
      },
      (err, stdout, stderr) => {
        const outStr = String(stdout ?? '')
        const errStr = String(stderr ?? '')
        let parsed = null
        const trimmed = outStr.trim()
        if (trimmed) {
          try {
            const p = JSON.parse(trimmed)
            if (p && typeof p === 'object' && !Array.isArray(p)) parsed = p
          } catch {
            parsed = null
          }
        }
        if (err) {
          const msg =
            (typeof parsed?.error?.message === 'string' && parsed.error.message.trim()) ||
            errStr.trim() ||
            err.message
          reject(Object.assign(new Error(msg), { stderr: errStr, stdout: outStr, code: err.code }))
          return
        }
        if (parsed && parsed.ok === false) {
          const msg =
            (typeof parsed.error?.message === 'string' && parsed.error.message.trim()) ||
            'lark-cli returned ok=false'
          reject(
            Object.assign(new Error(msg), {
              stderr: errStr,
              stdout: outStr,
              larkError: parsed.error,
            }),
          )
          return
        }
        resolve({ stdout: outStr, stderr: errStr, json: parsed })
      },
    )
  })
}

export async function probeLarkBot(config, opts = {}) {
  const run = opts.exec ?? execLarkCli
  const binary = larkBinaryPath(config)
  const args = [...larkProfileArgs(config), 'auth', 'status']
  try {
    const res = await run(binary, args, { env: buildLarkEnv(opts.baseEnv), timeoutMs: 10_000 })
    const data = res.json ?? {}
    const bot = data.identities?.bot
    const user = data.identities?.user
    if (!bot || bot.available !== true) {
      const error = typeof bot?.message === 'string' ? bot.message : 'bot identity is not available'
      return {
        ok: false,
        authRequired: true,
        ...(typeof data.appId === 'string' ? { appId: data.appId } : {}),
        ...(typeof data.brand === 'string' ? { brand: data.brand } : {}),
        error,
      }
    }
    return {
      ok: true,
      ...(typeof data.appId === 'string' ? { appId: data.appId } : {}),
      ...(typeof data.brand === 'string' ? { brand: data.brand } : {}),
      ...(typeof user?.userName === 'string' ? { userName: user.userName } : {}),
      ...(typeof user?.openId === 'string' ? { openId: user.openId } : {}),
    }
  } catch (err) {
    return {
      ok: false,
      authRequired: isAuthOrPermissionError(err),
      error: err instanceof Error ? err.message : String(err),
    }
  }
}

function clampReplyText(raw) {
  if (raw.length <= MAX_REPLY_CHARS) return raw
  return `${raw.slice(0, MAX_REPLY_CHARS)}\n…(truncated)`
}

function makeIdempotencyKey(seed) {
  return `sa_${createHash('sha256').update(seed).digest('hex').slice(0, 32)}`
}

function decorateSendError(err) {
  const message = err instanceof Error ? err.message : String(err)
  if (isAuthOrPermissionError(err)) {
    return Object.assign(new Error(message), { status: 403, retryable: false })
  }
  if (isRateLimitError(err)) {
    return Object.assign(new Error(message), { status: 429, retryable: true })
  }
  return Object.assign(new Error(message), { status: 503, retryable: true })
}

export async function sendLarkReply(config, address, body, opts = {}) {
  const run = opts.exec ?? execLarkCli
  const binary = larkBinaryPath(config)
  const env = buildLarkEnv(opts.baseEnv)
  const text = clampReplyText(String(body ?? '').trim() || '(empty)')
  const messageId = typeof address?.messageId === 'string' ? address.messageId.trim() : ''
  const chatId = typeof address?.chatId === 'string' ? address.chatId.trim() : ''
  const replyInThread = address?.replyInThread === true
  const prefix = larkProfileArgs(config)

  if (messageId) {
    const key = makeIdempotencyKey(`${messageId}:${text}`)
    const args = [
      ...prefix,
      'im',
      '+messages-reply',
      '--as',
      'bot',
      '--message-id',
      messageId,
      '--markdown',
      text,
      '--idempotency-key',
      key,
      ...(replyInThread ? ['--reply-in-thread'] : []),
    ]
    try {
      const res = await run(binary, args, { env })
      return {
        ok: true,
        ...(typeof res?.json?.data?.message_id === 'string'
          ? { externalMessageId: res.json.data.message_id }
          : {}),
      }
    } catch (err) {
      if (!chatId || isAuthOrPermissionError(err)) throw decorateSendError(err)
    }
  }

  if (!chatId) {
    throw Object.assign(new Error('lark reply address missing both messageId and chatId'), {
      status: 400,
      retryable: false,
    })
  }
  const sendKey = makeIdempotencyKey(`chat:${chatId}:${text}`)
  const sendArgs = [
    ...prefix,
    'im',
    '+messages-send',
    '--as',
    'bot',
    '--chat-id',
    chatId,
    '--markdown',
    text,
    '--idempotency-key',
    sendKey,
  ]
  try {
    const res = await run(binary, sendArgs, { env })
    return {
      ok: true,
      ...(typeof res?.json?.data?.message_id === 'string'
        ? { externalMessageId: res.json.data.message_id }
        : {}),
    }
  } catch (err) {
    throw decorateSendError(err)
  }
}

function extractMessageText(ev) {
  const raw = typeof ev?.content === 'string' ? ev.content : ''
  if (!raw.trim()) return ''
  if (ev.message_type === 'interactive') {
    try {
      const parsed = JSON.parse(raw)
      const title =
        typeof parsed?.header?.title?.content === 'string' ? parsed.header.title.content.trim() : ''
      if (title) return `[Interactive Card: ${title}]\n${raw}`
    } catch {
      // Fall through to raw string.
    }
    return raw.trim()
  }
  return raw.trim()
}

function stripLeadingMentions(text, mentions, botNames) {
  let out = text.trim()
  const names = new Set()
  for (const m of mentions ?? []) {
    if (typeof m?.name === 'string' && m.name.trim()) names.add(m.name.trim())
    if (typeof m?.key === 'string' && m.key.trim()) names.add(m.key.trim())
  }
  for (const bn of botNames ?? []) {
    if (typeof bn === 'string' && bn.trim()) names.add(bn.trim())
  }
  let changed = true
  while (changed && out) {
    changed = false
    const userPlaceholder = /^@_user_\d+\s*/.exec(out)
    if (userPlaceholder) {
      out = out.slice(userPlaceholder[0].length).trimStart()
      changed = true
      continue
    }
    for (const name of names) {
      const token = name.startsWith('@') ? name : `@${name}`
      if (out.startsWith(token)) {
        out = out.slice(token.length).trimStart()
        changed = true
        break
      }
    }
  }
  return out.trim()
}

function matchesBotMention(mentions, botNames) {
  if (!Array.isArray(mentions) || mentions.length === 0) return false
  if (!Array.isArray(botNames) || botNames.length === 0) return true
  const needles = botNames.map((n) => String(n).trim().toLowerCase()).filter(Boolean)
  if (needles.length === 0) return true
  return mentions.some((m) => {
    const mName = typeof m?.name === 'string' ? m.name.trim().toLowerCase() : ''
    const mId = typeof m?.id === 'string' ? m.id.trim().toLowerCase() : ''
    return needles.includes(mName) || needles.includes(mId)
  })
}

function sniffImageMime(buf) {
  if (buf.length >= 8 && buf[0] === 0x89 && buf[1] === 0x50 && buf[2] === 0x4e && buf[3] === 0x47)
    return 'image/png'
  if (buf.length >= 3 && buf[0] === 0xff && buf[1] === 0xd8 && buf[2] === 0xff) return 'image/jpeg'
  if (buf.length >= 6 && /^GIF8[79]a/.test(buf.toString('ascii', 0, 6))) return 'image/gif'
  if (
    buf.length >= 12 &&
    buf.toString('ascii', 0, 4) === 'RIFF' &&
    buf.toString('ascii', 8, 12) === 'WEBP'
  )
    return 'image/webp'
  return undefined
}

function readHeadBytes(filePath, count = 16) {
  const fd = openSync(filePath, 'r')
  try {
    const buf = Buffer.alloc(count)
    const n = readSync(fd, buf, 0, count, 0)
    return buf.subarray(0, n)
  } finally {
    closeSync(fd)
  }
}

function escapeRegExp(s) {
  return s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
}

function pruneExpiredMediaDirs(rootDir, nowMs = Date.now()) {
  if (!existsSync(rootDir)) return
  try {
    for (const entry of readdirSync(rootDir)) {
      const full = join(rootDir, entry)
      try {
        const st = statSync(full)
        if (nowMs - st.mtimeMs > MEDIA_TTL_MS) {
          rmSync(full, { recursive: true, force: true })
        }
      } catch {
        // Ignore racing deletions.
      }
    }
  } catch {
    // Best-effort cleanup.
  }
}

function resolveDownloadedFile(itemDir, resJson) {
  const resolvedDir = realpathSync(itemDir)
  const candidates = [resJson?.data?.output, resJson?.data?.path, resJson?.output].filter(
    (v) => typeof v === 'string' && v.trim(),
  )

  for (const raw of candidates) {
    try {
      const abs = resolve(itemDir, raw.trim())
      if (!existsSync(abs)) continue
      const real = realpathSync(abs)
      if (real.startsWith(resolvedDir + sep) && statSync(real).isFile()) {
        return real
      }
    } catch {
      // Fall through to directory scan.
    }
  }

  for (const name of readdirSync(itemDir)) {
    const full = join(itemDir, name)
    try {
      const real = realpathSync(full)
      if (real.startsWith(resolvedDir + sep) && statSync(real).isFile()) {
        return real
      }
    } catch {
      // Ignore transient entries.
    }
  }
  return undefined
}

function removeImageKeyToken(text, imageKey, messageType) {
  const mdRe = new RegExp(`!\\[[^\\]]*\\]\\(${escapeRegExp(imageKey)}\\)`, 'g')
  let out = text.replace(mdRe, '')
  if (messageType === 'image') {
    const bracketRe = new RegExp(`\\[image:\\s*${escapeRegExp(imageKey)}\\]`, 'gi')
    const jsonKeyRe = new RegExp(
      `\\{\\s*"image_key"\\s*:\\s*"${escapeRegExp(imageKey)}"\\s*\\}`,
      'g',
    )
    const bareRe = new RegExp(`\\b${escapeRegExp(imageKey)}\\b`, 'g')
    out = out.replace(bracketRe, '').replace(jsonKeyRe, '').replace(bareRe, '')
  }
  return out
}

function replaceImageKeyToken(text, imageKey, messageType, replacement) {
  const mdRe = new RegExp(`!\\[[^\\]]*\\]\\(${escapeRegExp(imageKey)}\\)`, 'g')
  if (mdRe.test(text)) {
    return text.replace(
      new RegExp(`!\\[[^\\]]*\\]\\(${escapeRegExp(imageKey)}\\)`, 'g'),
      replacement,
    )
  }
  if (messageType === 'image') {
    return replacement
  }
  return text
}

/**
 * Extracts deduplicated Feishu image resource keys (`img_*`) from message content.
 */
export function extractLarkImageKeys(content, messageType) {
  const raw = typeof content === 'string' ? content : ''
  if (!raw) return []
  const out = []
  const seen = new Set()
  const add = (key) => {
    const k = String(key || '').trim()
    if (!k || !/^img_[A-Za-z0-9_-]+$/.test(k) || seen.has(k)) return
    seen.add(k)
    out.push(k)
  }

  for (const m of raw.matchAll(MARKDOWN_IMAGE_KEY_RE)) {
    add(m[1])
    if (out.length >= MAX_LARK_IMAGES) return out
  }

  if (messageType === 'image' && out.length === 0) {
    try {
      const parsed = JSON.parse(raw)
      if (typeof parsed?.image_key === 'string') add(parsed.image_key)
    } catch {
      // Not JSON — check bracketed and standalone markers.
    }
    if (out.length === 0) {
      for (const m of raw.matchAll(/\[image:\s*(img_[A-Za-z0-9_-]+)\]/gi)) {
        add(m[1])
        if (out.length >= MAX_LARK_IMAGES) return out
      }
    }
    if (out.length === 0) {
      for (const m of raw.matchAll(/\b(img_[A-Za-z0-9_-]+)\b/g)) {
        add(m[1])
        if (out.length >= MAX_LARK_IMAGES) return out
      }
    }
  }

  return out
}

/**
 * Downloads Feishu image resources referenced in a translated event and converts them to
 * `sa-ext/v1` `channel/event.images` entries (confined path under `SA_DATA_DIR/inbox-media/`
 * when available, or inline base64 fallback for small images without `dataDir`).
 * Failed downloads degrade to a plain text marker rather than leaving broken markdown links.
 */
export async function enrichLarkEventImages(rawEv, translatedEv, config = {}, opts = {}) {
  const keys = extractLarkImageKeys(translatedEv?.text ?? '', rawEv?.message_type)
  if (keys.length === 0) {
    return { event: translatedEv, warnings: [] }
  }

  const run = opts.exec ?? execLarkCli
  const binary = larkBinaryPath(config)
  const env = buildLarkEnv(opts.baseEnv)
  const prefix = larkProfileArgs(config)
  const messageId = String(rawEv?.message_id || rawEv?.id || translatedEv?.eventId || '').trim()
  const rawDataDir =
    typeof opts.dataDir === 'string' && opts.dataDir.trim()
      ? opts.dataDir.trim()
      : typeof process.env.SA_DATA_DIR === 'string' && process.env.SA_DATA_DIR.trim()
        ? process.env.SA_DATA_DIR.trim()
        : ''
  const useDataDir = Boolean(rawDataDir)
  const stagingRoot = useDataDir ? join(rawDataDir, 'inbox-media') : join(tmpdir(), 'sa-lark-media')
  mkdirSync(stagingRoot, { recursive: true, mode: 0o700 })
  if (useDataDir) pruneExpiredMediaDirs(stagingRoot)

  let text = String(translatedEv?.text ?? '')
  const images = []
  const warnings = []

  for (const imageKey of keys) {
    const itemDir = join(stagingRoot, `${Date.now()}-${randomUUID()}`)
    mkdirSync(itemDir, { recursive: true, mode: 0o700 })
    try {
      if (!messageId) throw new Error('missing message_id for image download')
      const res = await run(
        binary,
        [
          ...prefix,
          'im',
          '+messages-resources-download',
          '--as',
          'bot',
          '--message-id',
          messageId,
          '--file-key',
          imageKey,
          '--type',
          'image',
          '--output',
          'image',
        ],
        { env, cwd: itemDir, timeoutMs: opts.timeoutMs ?? DEFAULT_EXEC_TIMEOUT_MS },
      )
      const filePath = resolveDownloadedFile(itemDir, res?.json)
      if (!filePath) throw new Error('downloaded image file not found')
      const st = statSync(filePath)
      if (!st.isFile() || st.size <= 0) throw new Error('downloaded image is empty')
      if (st.size > MAX_LARK_IMAGE_BYTES) {
        throw new Error(`downloaded image exceeds ${MAX_LARK_IMAGE_BYTES >> 20} MiB`)
      }
      const mimeType = sniffImageMime(readHeadBytes(filePath))
      if (!mimeType) throw new Error('unsupported image format (png, jpeg, gif, webp only)')

      if (useDataDir) {
        images.push({ path: filePath, mimeType })
      } else {
        if (st.size > MAX_INLINE_IMAGE_BYTES) {
          throw new Error('image exceeds inline limit without SA_DATA_DIR')
        }
        const data = readFileSync(filePath).toString('base64')
        images.push({ data, mimeType })
        rmSync(itemDir, { recursive: true, force: true })
      }
      text = removeImageKeyToken(text, imageKey, rawEv?.message_type)
    } catch (err) {
      try {
        rmSync(itemDir, { recursive: true, force: true })
      } catch {
        // Ignore cleanup errors.
      }
      const reason = err instanceof Error ? err.message : String(err)
      warnings.push(`failed to download lark image ${imageKey}: ${reason}`)
      text = replaceImageKeyToken(
        text,
        imageKey,
        rawEv?.message_type,
        `[飞书图片下载失败: ${imageKey}]`,
      )
    }
  }

  text = text.replace(/\n{3,}/g, '\n\n').trim()
  return {
    event: {
      ...translatedEv,
      text,
      ...(images.length > 0 ? { images } : {}),
    },
    warnings,
  }
}

/**
 * Translates a raw `lark-cli event consume` NDJSON event into `sa-ext/v1` `channel/event` params.
 * Returns `null` when filtered locally (bot self-message, missing fields, chatMode, empty text).
 * Note: Hub enforces `allowedSenders` and `actorLogin` centrally in its policy layer.
 */
export function translateLarkRawEvent(ev, config = {}) {
  if (!ev || typeof ev !== 'object') return null
  if (ev.sender_type === 'bot') return null

  const messageId = String(ev.message_id || ev.id || '').trim()
  const chatId = String(ev.chat_id || '').trim()
  const senderId = String(ev.sender_id || '').trim()
  if (!messageId || !chatId || !senderId) return null

  const chatMode =
    config.chatMode === 'p2p_only' || config.chatMode === 'all'
      ? config.chatMode
      : 'p2p_and_mention'
  const botNames = Array.isArray(config.botNames) ? config.botNames : undefined
  const chatType = ev.chat_type === 'group' ? 'group' : 'p2p'
  const mentions = Array.isArray(ev.mentions) ? ev.mentions : []

  let addressed = 'direct'
  if (chatType === 'group') {
    if (chatMode === 'p2p_only') return null
    if (chatMode === 'p2p_and_mention') {
      if (!matchesBotMention(mentions, botNames)) return null
      addressed = 'mention'
    } else {
      addressed = mentions.length > 0 ? 'mention' : 'direct'
    }
  }

  const rawText = extractMessageText(ev)
  const cleanedText = stripLeadingMentions(rawText, mentions, botNames)
  const text = cleanedText || rawText
  const hasImageKeys = extractLarkImageKeys(rawText, ev.message_type).length > 0
  if (!text && !(ev.message_type === 'image' && hasImageKeys)) return null

  const threadAnchor = String(ev.thread_id || ev.root_id || ev.reply_to || messageId).trim()
  const replyInThread =
    chatType === 'group' ? config.replyInThread !== false : config.replyInThread === true

  return {
    eventId: messageId,
    kind: 'message',
    threadId: `${chatId}:${threadAnchor}`,
    threadUrl: `feishu://chat/${chatId}/message/${messageId}`,
    chatType,
    sender: {
      id: senderId,
      isBot: false,
    },
    addressed,
    text,
    replyAddress: {
      chatId,
      chatType,
      messageId,
      replyInThread,
    },
    meta: {
      chatId,
      chatType,
      messageId,
      senderOpenId: senderId,
      ...(ev.message_type ? { messageType: ev.message_type } : {}),
      ...(ev.thread_id ? { larkThreadId: ev.thread_id } : {}),
      ...(ev.root_id ? { rootId: ev.root_id } : {}),
    },
  }
}
