// Shared sanitization helpers for hook configs, hook runs, and hook run logs
// returned to non-admin and `readonly_debug` callers.
// Delegates secret masking to `src/hub/inspect/redact.ts` so `hooks/*` and `debug/*`
// share a single redaction boundary.
import type { HookConfig, HookRunView } from '../../protocol/hooks.ts'
import type { UserScope } from '../store/users.ts'
import { redactString, redactText, redactValue } from './redact.ts'

const SYMBOLIC_HOOK_CWDS = new Set(['project', 'hub_dir'])

export interface HookReadCaller {
  login: string
  admin: boolean
  scope?: UserScope
}

export function shouldRedactHookRead(by?: HookReadCaller): boolean {
  return Boolean(by && (!by.admin || by.scope === 'readonly_debug'))
}

function sanitizeHookCwd(cwd: string | undefined): string | undefined {
  if (typeof cwd !== 'string') return undefined
  const trimmed = cwd.trim()
  return SYMBOLIC_HOOK_CWDS.has(trimmed) ? trimmed : undefined
}

export function sanitizeHookConfigForRead(hook: HookConfig): HookConfig {
  const safeCwd = sanitizeHookCwd(hook.action.cwd)
  const { cwd: _rawCwd, ...restAction } = hook.action
  const action = {
    ...restAction,
    command: redactString(hook.action.command, 0),
    ...(safeCwd !== undefined ? { cwd: safeCwd } : {}),
  }
  const { vars: rawVars, ...restHook } = hook
  const redactedVars =
    rawVars && Object.keys(rawVars).length > 0
      ? Object.fromEntries(Object.keys(rawVars).map((k) => [k, '[REDACTED]']))
      : undefined
  return {
    ...restHook,
    on: [...hook.on],
    action,
    ...(redactedVars ? { vars: redactedVars } : {}),
  }
}

export function sanitizeHookRunForRead(run: HookRunView): HookRunView {
  const {
    cwd: rawCwd,
    logPath: _logPath,
    contextPath: _contextPath,
    summary,
    error,
    artifacts,
    ...rest
  } = run
  const safeCwd = sanitizeHookCwd(rawCwd)
  return {
    ...rest,
    command: redactString(run.command, 0),
    ...(safeCwd !== undefined ? { cwd: safeCwd } : {}),
    ...(summary !== undefined ? { summary: redactString(summary, 0) } : {}),
    ...(error !== undefined ? { error: redactString(error, 0) } : {}),
    ...(artifacts !== undefined ? { artifacts: redactValue(artifacts) as unknown[] } : {}),
  }
}

export function sanitizeHookRunLogForRead(input: {
  runId: string
  logPath?: string
  content: string
  truncated: boolean
}): { runId: string; content: string; truncated: boolean } {
  const capped = redactText(input.content, 0)
  return {
    runId: input.runId,
    content: capped.text,
    truncated: input.truncated || capped.truncated,
  }
}
