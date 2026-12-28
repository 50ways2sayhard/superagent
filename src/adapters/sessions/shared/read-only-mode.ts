// Reusable read-only execution guard for Role sessions (Plan mode, Review roles, etc.).
// Enforces host-level tool & shell mutation blocking independent of model prompts.
import { hook, ToolTask } from '@earendil-works/pi-durable'

export const READ_ONLY_BLOCKED_TOOLS = new Set<string>(['write', 'edit'])

// Strip benign stderr/null redirections (2>/dev/null, 2>&1, >/dev/null) before checking `>`.
const BENIGN_REDIR = /(?:\b[12])?\s*>\s*(?:\/dev\/null|&[12])\b/g

const MUTATING_SHELL_PATTERNS: readonly RegExp[] = [
  // Output redirection to files (`>` or `>>`, after stripping benign /dev/null and 2>&1).
  /(?:^|[^0-9&])>>?\s*[^\s&]/,
  // Common file-mutating commands at command boundaries.
  /(?:^|[;&|(`]\s*)(?:sudo\s+)?(?:tee|rm|mv|cp|mkdir|rmdir|touch|chmod|chown|chgrp|ln|truncate|dd|install|mktemp|unlink|shred)\b/,
  // In-place stream editors.
  /\bsed\b[^;&|]*\s-i(?:\b|\S)/,
  /\bperl\b[^;&|]*\s-[a-zA-Z]*i/,
  // Mutating git subcommands.
  /\bgit\b(?:\s+-[^\s]+(?:\s+[^\s]+)?)*\s+(?:commit|push|checkout|switch|reset|clean|apply|am|merge|rebase|cherry-pick|revert|stash|add|rm|mv|tag|init|clone|pull|fetch)\b/,
  /\bgit\b(?:\s+-[^\s]+(?:\s+[^\s]+)?)*\s+branch\s+-[dDmM]\b/,
  // Package manager mutations.
  /\b(?:npm|pnpm|yarn|bun|pip|pip3|cargo|brew|apt|apt-get)\b\s+(?:install|i|add|remove|rm|uninstall|update|upgrade|publish|link|unlink|ci)\b/,
  // Inline script file writes.
  /\b(?:node|python|python3|ruby)\b[^;&|]*(?:writeFile|open\([^)]*['"][wa]|unlinkSync|rmSync|mkdirSync|renameSync)/,
]

export function isMutatingShellCommand(command: string): boolean {
  const normalized = command.replace(BENIGN_REDIR, ' ').trim()
  if (!normalized) return false
  return MUTATING_SHELL_PATTERNS.some((re) => re.test(normalized))
}

export function checkReadOnlyToolCall(
  call: { name: string; arguments: unknown },
  opts?: { reason?: string },
): { block: string } | undefined {
  const reason =
    opts?.reason?.trim() || 'Read-only mode is active; file modifications are not allowed.'
  if (READ_ONLY_BLOCKED_TOOLS.has(call.name)) {
    return { block: reason }
  }
  if (call.name === 'bash') {
    const command = String(
      (call.arguments as { command?: string } | null | undefined)?.command ?? '',
    )
    if (isMutatingShellCommand(command)) {
      return { block: `${reason} Blocked mutating shell command.` }
    }
  }
  return undefined
}

export function createReadOnlyHook(isReadOnly: () => boolean, opts?: { reason?: () => string }) {
  return hook(ToolTask, {
    beforeTool: (call) => {
      if (!isReadOnly()) return undefined
      return checkReadOnlyToolCall(call, { reason: opts?.reason?.() })
    },
  })
}

export function readOnlyPromptGuidance(kind: 'plan' | 'review'): string {
  if (kind === 'plan') {
    return [
      'PLAN MODE (STRICT READ-ONLY):',
      '- You are in read-only planning mode. Do NOT modify repository or workspace files; `write`, `edit`, and mutating `bash` commands are blocked by the host.',
      '- A planning ticket normally already has a bound `drafting` plan (`planId` in `ticket_context`). Inspect it with `read_plan`, research the codebase read-only, then update the bound draft using `update_plan`, `set_plan_steps`, and `patch_plan_step` (calling `create_plan` also updates the bound `drafting` plan in-place).',
      '- If you receive a `recovery` card after a hub restart, inspect `read_plan` and `ticket_context` and continue drafting the same bound plan before submitting.',
      '- Break the implementation into clear, ordered, DAG-acyclic steps with optional suggested roles and `dependsOn` step keys.',
      '- When the plan is ready for user review, call `submit_plan` and then call `report(status: "ready", summary: ...)` with a concise overview.',
    ].join('\n')
  }
  return 'REVIEW MODE (READ-ONLY): You may inspect files and run read-only checks, but modifying workspace files is disabled.'
}
