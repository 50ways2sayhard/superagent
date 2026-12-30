// Shared destructive-action confirmation helper for the CLI.
// Handles interactive TTY [y/N] prompts on stderr, non-TTY fail-fast checks,
// machine-readable --json confirmation errors, and SIGINT/SIGTERM exit code 130.
import { createInterface } from 'node:readline/promises'
import { print } from './format.ts'

export class PromptInterruptedError extends Error {
  readonly exitCode = 130
  constructor(message = 'interrupted') {
    super(message)
    this.name = 'PromptInterruptedError'
  }
}

export interface PromptYesNoOptions {
  input?: NodeJS.ReadableStream
  output?: NodeJS.WritableStream
}

export async function promptYesNo(prompt: string, opts: PromptYesNoOptions = {}): Promise<boolean> {
  const input = opts.input ?? process.stdin
  const output = opts.output ?? process.stderr
  const questionText = /\[y\/N\]\s*$/.test(prompt)
    ? prompt.endsWith(' ')
      ? prompt
      : `${prompt} `
    : `${prompt.trimEnd()} [y/N] `

  const rl = createInterface({ input, output })
  const ac = new AbortController()
  let interrupted = false
  let closed = false

  const onInterrupt = () => {
    if (interrupted) return
    interrupted = true
    ac.abort()
  }
  const onClose = () => {
    closed = true
    if (!ac.signal.aborted) ac.abort()
  }

  rl.on('SIGINT', onInterrupt)
  rl.on('close', onClose)
  process.on('SIGINT', onInterrupt)
  process.on('SIGTERM', onInterrupt)

  try {
    let raw: string
    try {
      raw = await rl.question(questionText, { signal: ac.signal })
    } catch (err) {
      if (interrupted) {
        output.write('\n')
        throw new PromptInterruptedError('interrupted')
      }
      if (
        closed ||
        (err instanceof Error && err.name === 'AbortError') ||
        (err as NodeJS.ErrnoException)?.code === 'ERR_USE_AFTER_CLOSE'
      ) {
        output.write('\n')
        return false
      }
      throw err
    }
    return /^y(es)?$/i.test(raw.trim())
  } finally {
    rl.off('SIGINT', onInterrupt)
    rl.off('close', onClose)
    process.off('SIGINT', onInterrupt)
    process.off('SIGTERM', onInterrupt)
    rl.close()
  }
}

export interface ConfirmActionOptions {
  yes: boolean
  json: boolean
  prompt: string
  details?: string[]
  nonInteractiveMessage?: string
  jsonData?: Record<string, unknown>
  input?: NodeJS.ReadableStream & { isTTY?: boolean }
  output?: NodeJS.WritableStream
}

export async function confirmAction(opts: ConfirmActionOptions): Promise<boolean> {
  if (opts.yes) return true

  const input = opts.input ?? process.stdin
  const output = opts.output ?? process.stderr
  const fallbackMsg = opts.nonInteractiveMessage ?? `${opts.prompt} Re-run with --yes to confirm.`

  if (opts.json) {
    print({
      ok: false,
      code: 'confirmation_required',
      confirmationRequired: true,
      error: fallbackMsg,
      ...opts.jsonData,
    })
    return false
  }

  if (opts.details?.length) {
    for (const line of opts.details) {
      output.write(`${line}\n`)
    }
  }

  if (!input.isTTY) {
    output.write(`${fallbackMsg}\n`)
    return false
  }

  const confirmed = await promptYesNo(opts.prompt, { input, output })
  if (!confirmed) {
    output.write('cancelled\n')
    return false
  }
  return true
}
