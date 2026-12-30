// Protocol-level prose question guard for Router, Role, and PlanSession:
// detects plain-text discrete choice lists or direct human decision prompts so
// agents use the structured `ask_user_question` tool instead of asking in prose.
import { LiveDoc, type EntryRecord, type GenerationHooks } from '@earendil-works/pi-durable'
import { SUFFICIENT_CONTEXT_FOR_BACKREF_CHARS } from '../../../protocol/questions.ts'

export const PROSE_QUESTION_GUARD_MARKER = '[sa-guard:prose-question]'

export interface ProseQuestionHit {
  reason: 'option_list' | 'decision_prompt'
}

export const PROSE_QUESTION_GUARD_MESSAGES = {
  router:
    'Do not ask the human to choose options or confirm decisions in plain prose. Your previous plain text was NOT delivered to the person — copy any background, analysis, or proposed plan needed to decide into `ask_user_question.context` (Markdown) so the card is self-contained. If human input is NOT genuinely required (already settled by memories/context or an obvious default path), proceed directly without asking. Only when a genuine unresolved human decision is required on a direct GUI/CLI message, call `ask_user_question(triggerId, whyBlocked, context?, ...)` (1–5 structured questions, no `A ·`/`1.` label prefixes), then settle with `route([{ triggerId, decision: "direct", note: "asked_question" }])` without repeating the questions in `reply`.',
  role: 'Do not ask the human questions or present discrete options in plain text — the person cannot see free-form assistant text directly unless escalated structurally. Your previous plain text was NOT delivered to the person — copy any background, analysis, or proposed plan needed to decide into `ask_user_question.context` (Markdown) so the card is self-contained. If the answer is already in Confirmed Memories or ticket context, proceed directly without asking; otherwise call `ask_user_question(whyBlocked, context, ...)` (or `report(status: "waiting", ...)` if escalation is required) and end your turn.',
  rolePlanStep:
    'This ticket is executing a Plan step: NEVER call `ask_user_question`, and do NOT ask the human in plain text. Proceed directly from Plan/ticket context and Confirmed Memories whenever possible; only call `report(status: "waiting", summary: ...)` when genuinely blocked so the Plan Orchestrator can answer or escalate.',
  plan: 'Do not ask the human discrete choices or clarification decisions via plain prose or `notify` text. Your previous plain text was NOT delivered to the person — copy any background, analysis, or proposed plan needed to decide into `ask_user_question.context` (Markdown) so the card is self-contained. First check Confirmed Memories and Plan context: if no genuine unresolved fork exists, proceed directly with the obvious default path (`patch_plan_step` / `dispatch_task` / `continue_task`) instead of asking. Only when genuinely blocked on a human decision, call `ask_user_question({ target: "plan" | "main", whyBlocked, context, ... })` (no `A ·`/`1.` label prefixes) and end your turn without repeating the questions via `notify`.',
} as const

const FENCED_CODE_RE = /```[\s\S]*?```|~~~[\s\S]*?~~~/g
const INLINE_CODE_RE = /`[^`\n]+`/g

const TRAILING_POLITE_CLOSING_RES = [
  /^(?:如有|如果还有?|若还有?)(?:任何|其他)?(?:需要|问题|疑问|修改|调整|帮助).{0,24}(?:请告诉我|随时告诉我|随时问我|随时联系|告诉我|说一声)[。！!？?]*$/,
  /^(?:还有|还需要)(?:其他|什么)(?:帮助|问题|需要的|要做的|要改的)(?:吗)?[。！!？?]*$/,
  /^有什么(?:问题|需要|想法)(?:可以|请)?(?:随时)?(?:问我|告诉我)[。！!？?]*$/,
  /^(?:如果)?需要我(?:顺便|进一步|继续|再|帮你)?(?:做什么|做其他|调整什么|处理什么)?(?:的话)?(?:吗)?[。！!？?]*$/,
  /^要不要我(?:顺便|再)[^？?]{1,36}[？?]?$/,
  /^(?:let me know|feel free to ask|tell me) if (?:you need|you have|there is) anything(?: else)?[.!?]*$/i,
  /^(?:is there )?anything else (?:i can|you(?:'d| would) like me to) help(?: you)? with[?.!]*$/i,
  /^(?:happy to help|let me know)[.!?]*$/i,
]

function stripCode(text: string): string {
  return text.replace(FENCED_CODE_RE, ' ').replace(INLINE_CODE_RE, ' ').trim()
}

function stripTrailingPoliteClosings(text: string): string {
  let current = text.trim()
  for (let pass = 0; pass < 3; pass++) {
    const parts = current
      .split(/(?<=[。！？.!?\n])\s*/)
      .map((s) => s.trim())
      .filter(Boolean)
    if (parts.length === 0) return ''
    const last = parts[parts.length - 1]!
    if (TRAILING_POLITE_CLOSING_RES.some((re) => re.test(last))) {
      parts.pop()
      current = parts.join(' ').trim()
      continue
    }
    break
  }
  return current
}

const CHOICE_CUE_RE =
  /[？?]|选哪个|选择|选一个|选哪一个|倾向|还是|你希望|请确认|请选|请选择|请告诉我|请问|\bprefer\b|\bwhich option\b|\bwhich approach\b|\bwhich one\b|\bchoose\b|\bplease confirm\b/i

const PAST_TENSE_DECIDED_RE = /(?:已选用|已采用|最终选择|已选择|we chose|opted for|decided on)/i

function countMatches(text: string, re: RegExp): Set<string> {
  const keys = new Set<string>()
  for (const m of text.matchAll(re)) {
    const token = (m[1] ?? '').toUpperCase()
    if (token) keys.add(token)
  }
  return keys
}

function hasOptionList(text: string): boolean {
  // Structured lettered options (`A. ...`, `B) ...`, `(A) ...`) or Chinese/English Option/方案 markers.
  const letterTokens = countMatches(
    text,
    /(?:^|[\n\r]|(?<=[：:，,。；;？?\s（(]))([A-D])[.．、)）](?=\s*[^\s.])/gm,
  )
  const parenLetterTokens = countMatches(text, /[（(]([A-D])[）)](?=\s*\S)/g)
  const schemeTokens = countMatches(text, /(?:方案|选项|做法|路径)\s*([A-Da-d1-4])/g)
  const enOptionTokens = countMatches(text, /\bOption\s+([A-Da-d1-4])\b/gi)

  const maxStructuredChoices = Math.max(
    letterTokens.size,
    parenLetterTokens.size,
    schemeTokens.size,
    enOptionTokens.size,
  )
  if (maxStructuredChoices >= 2) {
    if (CHOICE_CUE_RE.test(text)) return true
    if (!PAST_TENSE_DECIDED_RE.test(text)) return true
  }

  // Numbered list (`1. ... \n 2. ...`) counts as option_list ONLY when paired with a question or choice cue,
  // avoiding false positives on completed change summaries ("1. Fixed X \n 2. Added test").
  const numberedLineTokens = countMatches(text, /(?:^|\n)\s*([1-4])[.．、)）]\s+\S/g)
  if (numberedLineTokens.size >= 2 && CHOICE_CUE_RE.test(text)) {
    return true
  }

  return false
}

const IMPERATIVE_DECISION_PROMPT_RES = [
  /(?:请确认|请你确认|麻烦确认|请告诉我|请选|请选择|选哪个|选哪一个|需要你确认|需要您确认|需要你决定|需要您决定|你更倾向|你倾向于|确认一下|是否继续[？?]?|要继续吗)/,
  /\b(?:please confirm|please clarify|please choose|please let me know which|which (?:option|approach|one|ticket|plan)\b|which do you prefer)\b/i,
]

const QUESTION_SENTENCE_PROMPT_RE =
  /(?:(?:你倾向|您倾向|你希望|您希望|你想|你是想|你想先|要继续|还要继续|能否确认|请问|哪一个|哪张工单|哪个计划|哪种方案|还是|是否要|要不要(?!我顺便))[^。\n!！]*[？?])|(?:(?:\bwould you like me to\b|\bdo you want (?:me )?to\b|\bshould i\b|\bcould you clarify\b|\bcould you confirm\b|\bcan you confirm\b|\bwhich\b)[^.\n!]*\?)/i

export function detectProseHumanQuestion(rawText: string): ProseQuestionHit | null {
  if (!rawText || !rawText.trim()) return null
  const withoutCode = stripCode(rawText)
  if (!withoutCode) return null
  const text = stripTrailingPoliteClosings(withoutCode)
  if (!text) return null

  if (hasOptionList(text)) {
    return { reason: 'option_list' }
  }

  if (
    IMPERATIVE_DECISION_PROMPT_RES.some((re) => re.test(text)) ||
    QUESTION_SENTENCE_PROMPT_RE.test(text)
  ) {
    return { reason: 'decision_prompt' }
  }

  return null
}

export function extractAssistantPlainText(message: unknown): string {
  if (!message || typeof message !== 'object') return ''
  const content = (message as { content?: unknown }).content
  if (typeof content === 'string') return content.trim()
  if (!Array.isArray(content)) return ''
  const parts: string[] = []
  for (const block of content) {
    if (block && typeof block === 'object' && (block as { type?: unknown }).type === 'text') {
      const text = (block as { text?: unknown }).text
      if (typeof text === 'string' && text.trim()) parts.push(text.trim())
    }
  }
  return parts.join('\n\n').trim()
}

function userMessageHasGuardMarker(msg: Record<string, unknown>): boolean {
  const content = msg.content
  if (typeof content === 'string') {
    return content.includes(PROSE_QUESTION_GUARD_MARKER)
  }
  if (Array.isArray(content)) {
    for (const block of content) {
      if (
        block &&
        typeof block === 'object' &&
        (block as { type?: unknown }).type === 'text' &&
        typeof (block as { text?: unknown }).text === 'string' &&
        (block as { text: string }).text.includes(PROSE_QUESTION_GUARD_MARKER)
      ) {
        return true
      }
    }
  }
  return false
}

function toolResultReturnedOkFalse(msg: Record<string, unknown>): boolean {
  const content = msg.content
  if (!Array.isArray(content)) return false
  for (const block of content) {
    if (
      block &&
      typeof block === 'object' &&
      (block as { type?: unknown }).type === 'text' &&
      typeof (block as { text?: unknown }).text === 'string'
    ) {
      const raw = (block as { text: string }).text.trim()
      if (raw.startsWith('{')) {
        try {
          const parsed = JSON.parse(raw) as { ok?: unknown }
          if (parsed.ok === false) return true
        } catch {
          // ignore non-json
        }
      }
    }
  }
  return false
}

export function hasGuardNudgeOrToolInEntries(
  entries: readonly Pick<EntryRecord, 'kind' | 'model'>[],
  terminalToolNames: ReadonlySet<string>,
): { alreadyNudged: boolean; calledTerminalTool: boolean } {
  let alreadyNudged = false
  let calledTerminalTool = false

  for (const entry of entries) {
    if (!Array.isArray(entry.model)) continue
    for (const rawMsg of entry.model) {
      if (!rawMsg || typeof rawMsg !== 'object') continue
      const msg = rawMsg as Record<string, unknown>
      if (msg.role === 'user') {
        if (userMessageHasGuardMarker(msg)) {
          alreadyNudged = true
        }
      } else if (msg.role === 'toolResult') {
        const toolName = typeof msg.toolName === 'string' ? msg.toolName : ''
        if (
          terminalToolNames.has(toolName) &&
          msg.isError !== true &&
          !toolResultReturnedOkFalse(msg)
        ) {
          calledTerminalTool = true
        }
      }
    }
  }

  return { alreadyNudged, calledTerminalTool }
}

const DANGLING_CONTEXT_BACKREF_RES = [
  /(?:上面|上述|以上|前面|前述|刚才|刚刚|上文|如上)(?:的)?(?:方案|计划|设计|修改|改动|思路|结论|建议|分析|选项|步骤|内容|所述|提到|给出|列出)/,
  /按(?:上面|上述|以上|前面|刚才|上文|此|该)(?:的)?(?:方案|计划|设计|思路|步骤|做法)/,
  /\b(?:(?:the\s+)?(?:plan|proposal|approach|design|changes?|steps?|options?|analysis|summary)\s+(?:above|(?:outlined|mentioned|described|shown)\s+above)|(?:above|aforementioned|preceding)\s+(?:plan|proposal|approach|design|changes?|steps?|options?|analysis|summary)|as\s+(?:outlined|described|mentioned|discussed|shown)\s+above)\b/i,
]

export function detectDanglingQuestionContextReference(input: {
  title?: string
  context?: string
  questions?: ReadonlyArray<{ prompt?: string }>
}): { matched: string } | null {
  if ((input.context ?? '').trim().length >= SUFFICIENT_CONTEXT_FOR_BACKREF_CHARS) {
    return null
  }
  const rawParts: string[] = []
  if (typeof input.title === 'string' && input.title.trim()) {
    rawParts.push(input.title.trim())
  }
  for (const q of input.questions ?? []) {
    if (typeof q?.prompt === 'string' && q.prompt.trim()) {
      rawParts.push(q.prompt.trim())
    }
  }
  const cleaned = stripCode(rawParts.join('\n'))
  if (!cleaned) return null
  for (const re of DANGLING_CONTEXT_BACKREF_RES) {
    const m = cleaned.match(re)
    if (m?.[0]) return { matched: m[0] }
  }
  return null
}

export function formatMissingContextRejection(matched: string): string {
  return `Your question references "${matched}", which points to text the person cannot see (assistant prose, tool outputs, worker reports, and messages in other channels are NOT attached to question cards). Re-call \`ask_user_question\` with the full decision background, findings, and proposed plan written in \`context\` (Markdown) so the card is self-contained.`
}

export type ProseQuestionGuardEventKind =
  | 'guard.prose_question_nudged'
  | 'guard.prose_question_bypassed'

export interface ProseQuestionGuardDecision<TContext = undefined> {
  message: string
  context?: TContext
}

export interface ProseQuestionOnYieldOptions<TContext = undefined> {
  terminalToolNames: ReadonlySet<string>
  shouldSkip?: () => boolean
  shouldSkipBeforeScan?: (hit: ProseQuestionHit) => boolean
  resolve?: (args: {
    hit: ProseQuestionHit
    entries: readonly EntryRecord[]
  }) => ProseQuestionGuardDecision<TContext> | undefined
  nudgeMessage?: string
  onEvent?: (
    kind: ProseQuestionGuardEventKind,
    info: { reason: ProseQuestionHit['reason']; context: TContext },
  ) => void
  onAllow?: () => void
}

export function createProseQuestionOnYield<TContext = undefined>(
  opts: ProseQuestionOnYieldOptions<TContext>,
): GenerationHooks['onYield'] {
  return async (answer, api, context) => {
    if (opts.shouldSkip?.()) return undefined
    const text = extractAssistantPlainText(answer)
    const hit = detectProseHumanQuestion(text)
    if (!hit) {
      opts.onAllow?.()
      return undefined
    }
    if (opts.shouldSkipBeforeScan?.(hit)) {
      opts.onAllow?.()
      return undefined
    }
    const live = await api.snapshot(LiveDoc, api.conversationId, context)
    const first = live?.run?.first
    const page = await api.entries(
      { ...(first !== undefined ? { minEntryId: first } : {}), order: 'descending' },
      50,
      undefined,
      context,
    )
    const { alreadyNudged, calledTerminalTool } = hasGuardNudgeOrToolInEntries(
      page.items,
      opts.terminalToolNames,
    )
    if (calledTerminalTool) {
      opts.onAllow?.()
      return undefined
    }
    const decision = opts.resolve
      ? opts.resolve({ hit, entries: page.items })
      : opts.nudgeMessage !== undefined
        ? { message: opts.nudgeMessage }
        : undefined
    if (!decision) {
      opts.onAllow?.()
      return undefined
    }
    const eventInfo = { reason: hit.reason, context: decision.context as TContext }
    if (alreadyNudged) {
      opts.onAllow?.()
      opts.onEvent?.('guard.prose_question_bypassed', eventInfo)
      return undefined
    }
    opts.onEvent?.('guard.prose_question_nudged', eventInfo)
    return {
      kind: 'continue',
      continue: `${PROSE_QUESTION_GUARD_MARKER}\n${decision.message}`,
    }
  }
}
