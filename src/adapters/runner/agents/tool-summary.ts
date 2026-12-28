// Concise tool-call target/output/todo extraction and sanitization for live worker progress display.
// Progress display only — never trusted as instructions and never wakes orchestrators.
import type { TodoProgressItem } from '../../../protocol/assignment.ts'
import { truncateHeadTail } from '../../../protocol/text.ts'

export const SECRET_BEARER_RE = /\b(Bearer)\s+[A-Za-z0-9._~+/=-]{8,}/g
export const SECRET_KV_RE =
  /(\b(?:[A-Z0-9_]*(?:TOKEN|API_KEY|SECRET|PASSWORD|PASSWD|AUTH_HEADER|PRIVATE_KEY))[A-Z0-9_]*\s*[=:]\s*)(?:"[^"]*"|'[^']*'|\S+)/gi
export const SECRET_URL_CRED_RE = /(https?:\/\/)([^/\s:@]+):([^/\s@]+)@/gi

const SHELL_TOOLS = new Set(['bash', 'shell', 'exec', 'command_execution', 'run_command'])
const READ_DUMP_TOOLS = new Set(['read', 'read_file', 'file_read', 'view', 'cat'])

function compactText(raw: string): string {
  return raw.replace(/\s+/g, ' ').trim()
}

function truncateText(text: string, maxLen: number): string {
  if (maxLen <= 1 || text.length <= maxLen) return text
  return `${text.slice(0, maxLen - 1)}…`
}

export function isShellToolName(toolName: string): boolean {
  return SHELL_TOOLS.has(toolName.trim().toLowerCase())
}

/**
 * Strips simple `/bin/zsh -lc '...'` or `/bin/bash -lc "..."` shell wrappers
 * emitted by CLI runners (such as Codex) when there is no inner escaping ambiguity.
 */
export function unwrapShellCommand(raw: string): string {
  const trimmed = raw.trim()
  const match = trimmed.match(/^\/(?:usr\/)?bin\/(?:zsh|bash|sh)\s+-[a-z]*c\s+([\s\S]+)$/)
  if (!match) return trimmed
  const body = match[1].trim()
  if (
    body.length >= 2 &&
    body.startsWith("'") &&
    body.endsWith("'") &&
    !body.slice(1, -1).includes("'")
  ) {
    return body.slice(1, -1).trim()
  }
  if (
    body.length >= 2 &&
    body.startsWith('"') &&
    body.endsWith('"') &&
    !body.slice(1, -1).includes('"') &&
    !body.slice(1, -1).includes('\\')
  ) {
    return body.slice(1, -1).trim()
  }
  return trimmed
}

/** Redacts common secrets and strips workspace root prefixes (including macOS `/private` prefix). */
export function redactSecretsAndWorkspace(raw: string, workDir?: string): string {
  let out = raw
    .replace(SECRET_BEARER_RE, '$1 [REDACTED]')
    .replace(SECRET_KV_RE, '$1[REDACTED]')
    .replace(SECRET_URL_CRED_RE, '$1[REDACTED]@')

  if (workDir) {
    const normalized = workDir.replace(/\/+$/, '')
    const candidates = [
      ...new Set<string>([
        normalized,
        normalized.startsWith('/private/')
          ? normalized.slice('/private'.length)
          : `/private${normalized}`,
      ]),
    ].sort((a, b) => b.length - a.length)
    for (const root of candidates) {
      if (!root) continue
      out = out.split(`${root}/`).join('')
    }
  }

  return out
}

/**
 * Redacts obvious secrets, strips workspace root prefixes into repo-relative paths,
 * collapses excessive whitespace, and caps output length.
 */
export function sanitizeActivityText(raw: string, workDir?: string, maxLen = 200): string {
  const out = compactText(redactSecretsAndWorkspace(raw, workDir))
  return truncateText(out, maxLen)
}

/**
 * Preserves newlines for readable tool outputs, edit diffs, and thinking prose while
 * redacting secrets, stripping workspace prefixes, and capping line/character counts.
 */
export function sanitizeMultilineActivityText(
  raw: string,
  workDir?: string,
  opts?: { maxLen?: number; maxLines?: number; retain?: 'head' | 'tail' | 'head-tail' },
): string {
  const maxLen = opts?.maxLen ?? 2400
  const maxLines = opts?.maxLines ?? 40
  const retain = opts?.retain ?? 'head'

  let normalized = redactSecretsAndWorkspace(raw, workDir)
    .replace(/\r\n/g, '\n')
    .replace(/\r/g, '\n')
    .replace(/\n{3,}/g, '\n\n')
    .trim()
  if (!normalized) return ''

  const lines = normalized.split('\n')
  let omittedLines = 0
  let truncatedByLines = false
  if (lines.length > maxLines) {
    truncatedByLines = true
    omittedLines = lines.length - maxLines
    if (retain === 'tail') {
      normalized = lines.slice(-maxLines).join('\n')
    } else if (retain === 'head-tail') {
      const headLines = Math.max(1, Math.ceil(maxLines * 0.55))
      const tailLines = Math.max(1, maxLines - headLines)
      const midOmitted = Math.max(0, lines.length - headLines - tailLines)
      normalized = [
        ...lines.slice(0, headLines),
        `…（已省略中间 ${midOmitted} 行）`,
        ...lines.slice(-tailLines),
      ].join('\n')
    } else {
      normalized = lines.slice(0, maxLines).join('\n')
    }
  }

  if (normalized.length > maxLen) {
    if (retain === 'tail') {
      const sliceLen = Math.max(1, maxLen - 16)
      normalized = `…${normalized.slice(-sliceLen).replace(/^\n+/, '')}`
    } else if (retain === 'head-tail') {
      normalized = truncateHeadTail(normalized, { maxChars: maxLen }).text
    } else {
      const sliceLen = Math.max(1, maxLen - 2)
      normalized = `${normalized.slice(0, sliceLen).trimEnd()}\n…`
    }
  } else if (truncatedByLines && retain !== 'head-tail') {
    normalized =
      retain === 'tail'
        ? `…（已省略前 ${omittedLines} 行）\n${normalized}`
        : `${normalized}\n…（已省略后 ${omittedLines} 行）`
  }

  return normalized
}

function normalizeTodoStatus(raw: unknown, completedFlag?: unknown): TodoProgressItem['status'] {
  if (raw === 'completed' || raw === 'done' || completedFlag === true) return 'completed'
  if (raw === 'in_progress' || raw === 'active' || raw === 'running') return 'in_progress'
  return 'pending'
}

/**
 * Extracts structured Todo/checklist items from Claude `TodoWrite`, structured `TaskCreate`/`TaskUpdate`,
 * or Codex `todo_list` payloads.
 */
export function extractTodoItems(toolName: string, input: unknown): TodoProgressItem[] | undefined {
  if (!input || typeof input !== 'object' || Array.isArray(input)) return undefined
  const obj = input as Record<string, unknown>
  const name = toolName.trim().toLowerCase()

  const rawList =
    Array.isArray(obj.todos) &&
    (name === 'todowrite' || name === 'todo_write' || name.includes('todo'))
      ? obj.todos
      : Array.isArray(obj.items) && (name === 'todo_list' || name === 'todolist')
        ? obj.items
        : undefined

  if (rawList) {
    const items: TodoProgressItem[] = []
    for (const entry of rawList) {
      if (items.length >= 50) break
      if (!entry || typeof entry !== 'object') continue
      const row = entry as Record<string, unknown>
      const contentRaw =
        typeof row.content === 'string'
          ? row.content
          : typeof row.text === 'string'
            ? row.text
            : typeof row.subject === 'string'
              ? row.subject
              : ''
      const content = truncateText(compactText(contentRaw), 200)
      if (!content) continue
      const status = normalizeTodoStatus(row.status, row.completed)
      const activeFormRaw = typeof row.activeForm === 'string' ? compactText(row.activeForm) : ''
      const activeForm = activeFormRaw ? truncateText(activeFormRaw, 200) : undefined
      items.push({
        content,
        status,
        ...(activeForm ? { activeForm } : {}),
      })
    }
    return items.length > 0 ? items : undefined
  }

  return undefined
}

/** Formats a concise `"done/total · current"` summary line from structured todo items. */
export function formatTodoTargetSummary(todos: TodoProgressItem[]): string | undefined {
  if (!todos.length) return undefined
  const done = todos.filter((t) => t.status === 'completed').length
  const total = todos.length
  const active = todos.find((t) => t.status === 'in_progress')
  if (active) return truncateText(`${done}/${total} · ${active.activeForm || active.content}`, 200)
  if (done === total) return `${done}/${total} · 全部完成`
  const next = todos.find((t) => t.status === 'pending')
  return truncateText(next ? `${done}/${total} · ${next.content}` : `${done}/${total}`, 200)
}

/** Extracts a concise human-readable target (file path, command, pattern, query, URL) from tool arguments. */
export function extractToolTarget(toolName: string, input: unknown): string | undefined {
  const todos = extractTodoItems(toolName, input)
  if (todos) return formatTodoTargetSummary(todos)

  if (!input || typeof input !== 'object' || Array.isArray(input)) return undefined
  const obj = input as Record<string, unknown>
  const name = toolName.trim().toLowerCase()

  if (isShellToolName(name)) {
    for (const key of ['command', 'cmd']) {
      const v = obj[key]
      if (typeof v === 'string' && v.trim()) {
        return compactText(unwrapShellCommand(v))
      }
    }
  }

  if (name === 'spawn') {
    const cap = typeof obj.capability === 'string' ? compactText(obj.capability) : ''
    const prompt = typeof obj.prompt === 'string' ? compactText(obj.prompt) : ''
    if (cap && prompt) return `${cap} · ${prompt}`
  }

  if (name === 'steer') {
    const aid = typeof obj.assignmentId === 'string' ? compactText(obj.assignmentId) : ''
    const text = typeof obj.text === 'string' ? compactText(obj.text) : ''
    if (aid && text) return `${aid} · ${text}`
  }

  if (typeof obj.pattern === 'string' && obj.pattern.trim()) {
    const pat = compactText(obj.pattern)
    const scope =
      typeof obj.path === 'string' && obj.path.trim() ? compactText(obj.path) : undefined
    return scope ? `${pat} in ${scope}` : pat
  }

  for (const key of ['file_path', 'path', 'filePath', 'notebook_path']) {
    const v = obj[key]
    if (typeof v === 'string' && v.trim()) {
      const pathStr = compactText(v)
      if (READ_DUMP_TOOLS.has(name)) {
        const hasOffset = typeof obj.offset === 'number' && Number.isFinite(obj.offset)
        const hasLimit = typeof obj.limit === 'number' && Number.isFinite(obj.limit)
        if (hasOffset && hasLimit) return `${pathStr} (L${obj.offset}+${obj.limit})`
        if (hasOffset) return `${pathStr} (L${obj.offset})`
        if (hasLimit) return `${pathStr} (${obj.limit}行)`
      }
      return pathStr
    }
  }

  for (const key of ['command', 'cmd']) {
    const v = obj[key]
    if (typeof v === 'string' && v.trim()) {
      return compactText(unwrapShellCommand(v))
    }
  }

  for (const key of [
    'planRef',
    'assignmentId',
    'stepKey',
    'ticketId',
    'key',
    'title',
    'role',
    'scopeKind',
    'query',
    'url',
    'description',
    'prompt',
    'summary',
    'capability',
    'worker',
    'subject',
  ]) {
    const v = obj[key]
    if (typeof v === 'string' && v.trim()) {
      return compactText(v)
    }
  }

  if (typeof obj.planId === 'number' && Number.isFinite(obj.planId)) return `plan #${obj.planId}`
  if (typeof obj.reportId === 'number' && Number.isFinite(obj.reportId))
    return `report #${obj.reportId}`
  if (typeof obj.id === 'number' && Number.isFinite(obj.id)) return `#${obj.id}`

  for (const v of Object.values(obj)) {
    if (typeof v === 'string') {
      const s = compactText(v)
      if (s && s.length <= 120) return s
    }
  }
  return undefined
}

function formatEditSnippet(oldStr: unknown, newStr: unknown, maxLines = 16): string {
  const oldLines =
    typeof oldStr === 'string' && oldStr.length > 0 ? oldStr.replace(/\r\n/g, '\n').split('\n') : []
  const newLines =
    typeof newStr === 'string' && newStr.length > 0 ? newStr.replace(/\r\n/g, '\n').split('\n') : []
  const header = `-${oldLines.length} / +${newLines.length} 行`
  const preview: string[] = [header]
  const oldBudget = Math.floor(maxLines / 2)
  const newBudget = maxLines - oldBudget
  for (const line of oldLines.slice(0, oldBudget)) preview.push(`- ${line}`)
  if (oldLines.length > oldBudget) preview.push(`- …（省略 ${oldLines.length - oldBudget} 行）`)
  for (const line of newLines.slice(0, newBudget)) preview.push(`+ ${line}`)
  if (newLines.length > newBudget) preview.push(`+ …（省略 ${newLines.length - newBudget} 行）`)
  return truncateText(preview.join('\n'), 1200)
}

/** Extracts a concise diff preview for Edit/Write tools or full command text for long shell calls. */
export function extractToolInputSummary(toolName: string, input: unknown): string | undefined {
  if (!input || typeof input !== 'object' || Array.isArray(input)) return undefined
  const obj = input as Record<string, unknown>
  const name = toolName.trim().toLowerCase()

  if (name === 'edit' || name === 'edit_file') {
    const oldStr = obj.old_string ?? obj.oldString ?? obj.Target
    const newStr = obj.new_string ?? obj.newString ?? obj.Replacement
    if (typeof oldStr === 'string' || typeof newStr === 'string') {
      return formatEditSnippet(oldStr, newStr, 16)
    }
  }

  if (name === 'multiedit' || name === 'multi_edit') {
    const edits = Array.isArray(obj.edits)
      ? obj.edits
      : Array.isArray(obj.Edits)
        ? obj.Edits
        : undefined
    if (edits && edits.length > 0) {
      const blocks: string[] = [`${edits.length} 处修改`]
      for (const e of edits.slice(0, 3)) {
        if (!e || typeof e !== 'object') continue
        const row = e as Record<string, unknown>
        blocks.push(
          formatEditSnippet(
            row.old_string ?? row.oldString ?? row.Target,
            row.new_string ?? row.newString ?? row.Replacement,
            6,
          ),
        )
      }
      if (edits.length > 3) blocks.push(`…（其余 ${edits.length - 3} 处省略）`)
      return truncateText(blocks.join('\n'), 1200)
    }
  }

  if (name === 'write' || name === 'write_file') {
    const body =
      typeof obj.content === 'string'
        ? obj.content
        : typeof obj.Content === 'string'
          ? obj.Content
          : undefined
    if (body !== undefined) {
      const lineCount = body.length === 0 ? 0 : body.replace(/\r\n/g, '\n').split('\n').length
      return `写入 ${lineCount} 行`
    }
  }

  if (name === 'spawn') {
    if (typeof obj.prompt === 'string') {
      const p = obj.prompt.trim()
      if (p.includes('\n') || p.length > 120) {
        return truncateText(p, 3000)
      }
    }
  }

  if (name === 'steer') {
    if (typeof obj.text === 'string') {
      const t = obj.text.trim()
      if (t.includes('\n') || t.length > 120) {
        return truncateText(t, 2000)
      }
    }
  }

  if (isShellToolName(name)) {
    const cmd =
      typeof obj.command === 'string'
        ? obj.command
        : typeof obj.cmd === 'string'
          ? obj.cmd
          : undefined
    if (cmd) {
      const unwrapped = unwrapShellCommand(cmd)
      if (unwrapped.includes('\n') || unwrapped.length > 100) {
        return truncateText(unwrapped, 4000)
      }
    }
  }

  return undefined
}

/** Summarizes Codex `file_change.changes[]` entries cleanly (up to 3 paths + remainder count). */
export function summarizeFileChanges(changes: unknown): string | undefined {
  if (!Array.isArray(changes) || changes.length === 0) return undefined
  const paths = changes
    .map((c) => (c && typeof c === 'object' ? (c as { path?: unknown }).path : undefined))
    .filter((p): p is string => typeof p === 'string' && p.trim().length > 0)
    .map((p) => p.trim())
  if (paths.length === 0) return undefined
  if (paths.length <= 3) return paths.join(', ')
  return `${paths.slice(0, 3).join(', ')} +${paths.length - 3}`
}

function extractRawPayloadText(content: unknown): string {
  if (content === null || content === undefined) return ''
  if (typeof content === 'string') return content
  if (Array.isArray(content)) {
    return content
      .map((part) => {
        if (typeof part === 'string') return part
        if (part && typeof part === 'object') {
          const p = part as { text?: unknown; message?: unknown }
          if (typeof p.text === 'string') return p.text
          if (typeof p.message === 'string') return p.message
        }
        return ''
      })
      .filter(Boolean)
      .join('\n')
  }
  if (typeof content === 'object') {
    const obj = content as {
      stdout?: unknown
      stderr?: unknown
      aggregated_output?: unknown
      output?: unknown
      text?: unknown
      message?: unknown
      error?: unknown
    }
    const parts: string[] = []
    if (typeof obj.aggregated_output === 'string' && obj.aggregated_output)
      parts.push(obj.aggregated_output)
    else {
      if (typeof obj.stdout === 'string' && obj.stdout) parts.push(obj.stdout)
      if (typeof obj.stderr === 'string' && obj.stderr) parts.push(obj.stderr)
    }
    if (parts.length > 0) return parts.join('\n')
    if (typeof obj.output === 'string') return obj.output
    if (typeof obj.text === 'string') return obj.text
    if (typeof obj.message === 'string') return obj.message
    if (typeof obj.error === 'string') return obj.error
  }
  return ''
}

/**
 * Extracts a multiline sanitized preview of tool output for worker detail inspection.
 * File-read tools collapse to a line count so full file dumps never bloat the DB.
 */
export function extractToolOutputPreview(
  toolName: string,
  content: unknown,
  maxLen = 2400,
): string | undefined {
  const raw = extractRawPayloadText(content)
  if (!raw || !raw.trim()) return undefined
  const name = toolName.trim().toLowerCase()
  if (READ_DUMP_TOOLS.has(name)) {
    const lineCount = raw.replace(/\r\n/g, '\n').split('\n').length
    return `已读取 ${lineCount} 行`
  }
  const preview = sanitizeMultilineActivityText(raw, undefined, {
    maxLen,
    maxLines: 40,
    retain: isShellToolName(name) ? 'head-tail' : 'head',
  })
  return preview || undefined
}

/** Extracts a concise single-line error excerpt from heterogeneous CLI tool_result / error payloads. */
export function extractToolErrorDetail(content: unknown, maxLen = 600): string | undefined {
  const text = extractRawPayloadText(content)
  const clean = compactText(text)
  return clean ? truncateText(clean, maxLen) : undefined
}
