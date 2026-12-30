// Managing the Hub (admin): login, logout, whoami, pause, resume, users.
import { readFileSync } from 'node:fs'
import { createInterface } from 'node:readline/promises'
import { StringDecoder } from 'node:string_decoder'
import { Client, type TokenSource, UsageError, removeConfig, saveConfig } from '../client.ts'
import { print } from '../format.ts'
import type { Opts } from '../options.ts'

export interface HiddenInputStream {
  isTTY?: boolean
  isRaw?: boolean
  setRawMode?: (mode: boolean) => void
  resume: () => void
  pause: () => void
  on(event: 'data', listener: (chunk: string | Buffer) => void): unknown
  on(event: 'end', listener: () => void): unknown
  on(event: 'error', listener: (err: unknown) => void): unknown
  off(event: 'data', listener: (chunk: string | Buffer) => void): unknown
  off(event: 'end', listener: () => void): unknown
  off(event: 'error', listener: (err: unknown) => void): unknown
}

export interface HiddenOutputStream {
  write: (chunk: string) => unknown
}

/**
 * Reads a line of input from a TTY without echoing characters to stdout or stderr.
 * Returns `null` if interrupted via Ctrl+C / SIGINT. Always restores terminal raw mode.
 */
export function readHiddenInput(
  prompt: string,
  input: HiddenInputStream = process.stdin,
  output: HiddenOutputStream = process.stderr,
): Promise<string | null> {
  return new Promise((resolve, reject) => {
    const chars: string[] = []
    const decoder = new StringDecoder('utf8')
    let escState: 'none' | 'esc' | 'csi' = 'none'
    const canSetRaw = Boolean(input.isTTY) && typeof input.setRawMode === 'function'
    const wasRaw = Boolean(input.isRaw)
    let rawModeChanged = false
    let settled = false

    const cleanup = () => {
      input.off('data', onData)
      input.off('end', onEnd)
      input.off('error', onError)
      if (input === process.stdin) process.off('SIGINT', onSigint)
      if (rawModeChanged && typeof input.setRawMode === 'function') {
        try {
          input.setRawMode(wasRaw)
        } catch {
          // Best-effort restore if the stream is already closed.
        }
        rawModeChanged = false
      }
      input.pause()
    }

    const finish = (value: string | null) => {
      if (settled) return
      settled = true
      cleanup()
      output.write('\n')
      resolve(value)
    }

    const fail = (err: unknown) => {
      if (settled) return
      settled = true
      cleanup()
      reject(err)
    }

    const processText = (text: string) => {
      for (const ch of text) {
        const code = ch.codePointAt(0)!
        if (escState === 'esc') {
          if (ch === '[') {
            escState = 'csi'
            continue
          }
          if (ch === '\x1b') continue
          escState = 'none'
        } else if (escState === 'csi') {
          if (code >= 0x20 && code <= 0x3f) continue
          if (code >= 0x40 && code <= 0x7e) {
            escState = 'none'
            continue
          }
          escState = ch === '\x1b' ? 'esc' : 'none'
          if (escState === 'esc') continue
        }

        if (ch === '\x1b') {
          escState = 'esc'
          continue
        }
        if (ch === '\u0003') {
          finish(null)
          return
        }
        if (ch === '\r' || ch === '\n') {
          finish(chars.join(''))
          return
        }
        if (ch === '\u0004') {
          finish(chars.join(''))
          return
        }
        if (ch === '\u007f' || ch === '\b') {
          if (chars.length > 0) chars.pop()
          continue
        }
        if (ch === '\u0015') {
          chars.length = 0
          continue
        }
        // Ignore other control characters.
        if (code < 0x20) continue
        chars.push(ch)
      }
    }

    const onSigint = () => finish(null)
    const onEnd = () => {
      const remaining = decoder.end()
      if (remaining) processText(remaining)
      finish(chars.join(''))
    }
    const onError = (err: unknown) => fail(err)
    const onData = (chunk: string | Buffer) => {
      const text = typeof chunk === 'string' ? chunk : decoder.write(chunk)
      if (text) processText(text)
    }

    try {
      if (canSetRaw && !wasRaw) {
        input.setRawMode!(true)
        rawModeChanged = true
      }
      output.write(prompt)
      input.on('data', onData)
      input.on('end', onEnd)
      input.on('error', onError)
      if (input === process.stdin) process.on('SIGINT', onSigint)
      input.resume()
    } catch (err) {
      fail(err)
    }
  })
}

export async function login(o: Opts): Promise<number> {
  let hubRaw = o.hub?.trim()
  if (!hubRaw && process.stdin.isTTY) {
    const rl = createInterface({ input: process.stdin, output: process.stderr })
    try {
      hubRaw = (await rl.question('Hub URL (e.g. http://localhost:8787): ')).trim()
    } finally {
      rl.close()
    }
  }
  if (!hubRaw) throw new UsageError('superagent login needs --hub <url>')
  const hub = (/^https?:\/\//i.test(hubRaw) ? hubRaw : `http://${hubRaw}`).replace(/\/$/, '')

  let token = o.token
  let tokenSource: TokenSource = { kind: 'flag', label: '--token' }
  if (!token) {
    if (o['token-stdin'] || !process.stdin.isTTY) {
      tokenSource = { kind: 'stdin' }
      token = readFileSync(0, 'utf8').trim()
    } else {
      tokenSource = { kind: 'prompt' }
      const entered = await readHiddenInput('Token: ')
      if (entered === null) return 130
      token = entered.trim()
    }
  }
  if (!token) throw new UsageError('superagent login needs --token <token> (or --token-stdin)')

  const me = await new Client({ hub, token, tokenSource }).call('whoami')
  saveConfig({ hub, token })
  if (o.json)
    return print({
      hub,
      login: me.login,
      admin: !!me.admin,
      ...(me.scope ? { scope: me.scope } : {}),
    })
  const badge = me.admin ? ' (admin)' : me.scope === 'readonly_debug' ? ' (readonly_debug)' : ''
  console.log(`logged in to ${hub} as ${me.login}${badge}`)
  return 0
}

export async function logout(o: Opts): Promise<number> {
  const removed = removeConfig()
  if (o.json) return print({ loggedOut: true, removed })
  console.log(removed ? 'logged out' : 'already logged out')
  return 0
}

export async function whoami(api: Client, o: Opts): Promise<number> {
  const me = await api.call('whoami')
  if (o.json) return print({ ...me, hub: api.c.hub })
  const badge = me.admin ? ' (admin)' : me.scope === 'readonly_debug' ? ' (readonly_debug)' : ''
  console.log(`${me.login}${badge}  (${api.c.hub})`)
  return 0
}

export async function pause(api: Client, o: Opts): Promise<number> {
  if (!o.yes && !o.force) {
    if (o.json) {
      print({
        ok: false,
        code: 'confirmation_required',
        confirmationRequired: true,
        error: 'pause requires confirmation in --json mode; re-run with --yes',
      })
      return 1
    }
    if (process.stdin.isTTY) {
      const rl = createInterface({ input: process.stdin, output: process.stderr })
      try {
        const answer = await rl.question('Pause hub execution for all users? [y/N] ')
        if (!/^y(es)?$/i.test(answer.trim())) {
          console.log('cancelled')
          return 1
        }
      } finally {
        rl.close()
      }
    }
  }
  await api.call('pause', { reason: o.reason })
  if (o.json) return print({ paused: true, ...(o.reason ? { reason: o.reason } : {}) })
  console.log(
    'paused: new requests are recorded; nothing is started or sent until `superagent resume`',
  )
  return 0
}

export async function resume(api: Client, o: Opts): Promise<number> {
  await api.call('resume')
  if (o.json) return print({ paused: false })
  console.log('resumed')
  return 0
}

export async function user(api: Client, o: Opts, rest: string[]): Promise<number> {
  const [sub, loginName, ...extra] = rest
  if (sub !== 'add' || !loginName || extra.length > 0) {
    throw new UsageError('superagent user add <login> [--admin] [--readonly-debug] [--rotate]')
  }
  const readonlyDebug = o['readonly-debug'] === true
  if (readonlyDebug && o.admin === true) {
    throw new UsageError('--readonly-debug cannot be combined with --admin')
  }
  const { token, scope } = await api.call('users/add', {
    login: loginName,
    admin: o.admin === true,
    ...(readonlyDebug ? { scope: 'readonly_debug' } : {}),
    ...(o.rotate ? { rotate: true } : {}),
  })
  const resolvedScope = scope ?? (readonlyDebug ? 'readonly_debug' : 'full')
  if (o.json)
    return print({
      login: loginName,
      admin: o.admin === true,
      scope: resolvedScope,
      hub: api.c.hub,
      token,
    })
  const label = resolvedScope === 'readonly_debug' ? `${loginName} (readonly_debug)` : loginName
  console.log(`token for ${label} (shown once). On their machine:`)
  console.log(`  superagent login --hub ${api.c.hub} --token ${token}`)
  return 0
}
