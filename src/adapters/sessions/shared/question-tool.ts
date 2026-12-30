// Shared pi-schema definition and prompt guidance for `ask_user_question` across
// Router, Role, and PlanSession extensions.
import { arr, bool, obj, opt, str } from '@earendil-works/pi-schema'
import {
  MAX_OPTIONS_PER_QUESTION,
  MAX_QUESTION_CONTEXT_CHARS,
  MAX_QUESTION_RELATED_TICKETS,
  MAX_QUESTIONS_PER_CARD,
  MIN_REQUIRED_QUESTION_CONTEXT_CHARS,
} from '../../../protocol/questions.ts'
import {
  detectDanglingQuestionContextReference,
  formatMissingContextRejection,
} from './prose-question-guard.ts'
import { jsonOut } from './tool-output.ts'

export const QUESTION_CONTEXT_DESCRIPTION =
  'Markdown background shown directly to the person above the questions. The person CANNOT see your assistant prose, tool outputs, worker reports, or messages in other channels — include every fact, finding, proposed plan/change, trade-off, and risk needed to decide here. Never say "上面的方案" / "the plan above" unless written inside this field.'

const relatedTicketIdsField = opt(
  arr(str({ minLength: 1, maxLength: 32 }), {
    maxItems: MAX_QUESTION_RELATED_TICKETS,
    description:
      'Optional child/related ticket IDs (e.g. ["T-1234abcd"]) whose reports informed this question, rendered as clickable jump chips on the card.',
  }),
)

const questionItemsField = arr(
  obj({
    id: opt(str({ maxLength: 32 })),
    prompt: str({ minLength: 1, maxLength: 1000 }),
    multiSelect: opt(bool()),
    options: opt(
      arr(
        obj({
          key: str({ minLength: 1, maxLength: 16 }),
          label: opt(str({ maxLength: 80 })),
          description: opt(str({ maxLength: 160 })),
        }),
        { maxItems: MAX_OPTIONS_PER_QUESTION },
      ),
    ),
    freeTextPlaceholder: opt(str({ maxLength: 80 })),
  }),
  { minItems: 1, maxItems: MAX_QUESTIONS_PER_CARD },
)

const whyBlockedField = str({
  minLength: 4,
  maxLength: 240,
  description:
    'Internal gate (not shown to the user): state concisely why Confirmed Memories, context, and the obvious default path cannot resolve this without interrupting the person.',
})

export const baseQuestionFields = {
  title: opt(str({ maxLength: 80 })),
  context: opt(
    str({
      maxLength: MAX_QUESTION_CONTEXT_CHARS,
      description: QUESTION_CONTEXT_DESCRIPTION,
    }),
  ),
  relatedTicketIds: relatedTicketIdsField,
  questions: questionItemsField,
}

export const askUserQuestionFields = {
  whyBlocked: whyBlockedField,
  ...baseQuestionFields,
}

export const contextualAskUserQuestionFields = {
  whyBlocked: whyBlockedField,
  title: opt(str({ maxLength: 80 })),
  context: str({
    minLength: MIN_REQUIRED_QUESTION_CONTEXT_CHARS,
    maxLength: MAX_QUESTION_CONTEXT_CHARS,
    description: QUESTION_CONTEXT_DESCRIPTION,
  }),
  relatedTicketIds: relatedTicketIdsField,
  questions: questionItemsField,
}

export const ASK_USER_QUESTION_DESCRIPTION = `Ask the human 1–${MAX_QUESTIONS_PER_CARD} structured questions ONLY when genuinely blocked on an unresolved decision (check Confirmed Memories first; do NOT ask routine "what next?" / push / re-verify / approval menus). Requires internal \`whyBlocked\`. Cards MUST be self-contained: put decision background, findings, proposed plan, and trade-offs in \`context\` (Markdown), because the human cannot see assistant prose, tool outputs, worker reports, or other channels. Pass \`relatedTicketIds\` when summarizing child tickets. Each question supports optional single-select (default) or multi-select (\`multiSelect: true\`) \`options: [{ key, label, description? }]\` (do NOT prefix labels with \`A ·\`, \`1.\`, or \`①\`) AND always includes free text. Asynchronous (never-wait): end your turn right after calling this tool without repeating the questions in \`notify\` or \`reply\`.`

export const ASK_USER_QUESTION_GUIDANCE = [
  `- Structured human questions & anti-interruption gate: treat the person's attention as scarce. Before calling \`ask_user_question\`, verify all five rules:`,
  `  1. NEVER re-ask anything already settled in Confirmed Memories or prior human answers in context (e.g. push hold policy, target test device, authorized repos).`,
  `  2. NEVER ask when one option is clearly the only sensible default (e.g. verifying a bug fix, holding push before verification passes) — execute the obvious path directly.`,
  `  3. NEVER emit routine "step complete · what next?" menu cards. When a genuine unresolved fork or scope expansion exists, ask ONLY that single fork question (do not bundle already-settled items onto it; single-question single-select cards let the person decide in one click).`,
  `  4. NEVER duplicate dedicated plan approval or acceptance cards (\`submit_plan\` / \`complete_plan_for_acceptance\`) via \`ask_user_question\`.`,
  `  5. Self-contained context: the person CANNOT see your assistant prose, tool outputs, worker reports, or messages in other channels. Put all decision background, concrete proposed plan/changes, trade-offs, and risks in \`context\` (Markdown) — NEVER write dangling references like "上面的方案" / "上述修改" / "the plan above" without putting the full content in \`context\`. Include \`relatedTicketIds\` when summarizing child tickets so the user can jump directly to them.`,
  `  - When you truly must ask (at most ${MAX_QUESTIONS_PER_CARD} questions), pass \`whyBlocked\`, never put \`A ·\` / \`1.\` / \`①\` prefixes in \`options[].label\`, and end your turn immediately WITHOUT repeating the questions via \`notify\` or \`reply\`.`,
].join('\n')

export interface AskUserQuestionValidationInput {
  title?: string
  context?: string
  questions?: ReadonlyArray<{ prompt?: string }>
}

export interface ValidateAskUserQuestionOptions {
  requireContext?: boolean
  skipDanglingCheck?: boolean
  onDanglingBlocked?: () => void
  onMissingContextEvent?: (
    kind: 'guard.question_missing_context',
    reason: 'dangling_reference',
  ) => void
}

export function validateAskUserQuestion(
  input: AskUserQuestionValidationInput,
  opts: ValidateAskUserQuestionOptions = {},
): ReturnType<typeof jsonOut> | undefined {
  if (
    opts.requireContext &&
    (input.context ?? '').trim().length < MIN_REQUIRED_QUESTION_CONTEXT_CHARS
  ) {
    return jsonOut({
      ok: false,
      error: `context must contain at least ${MIN_REQUIRED_QUESTION_CONTEXT_CHARS} non-whitespace characters explaining the background/proposal so the person can answer directly.`,
    })
  }
  if (!opts.skipDanglingCheck) {
    const dangling = detectDanglingQuestionContextReference(input)
    if (dangling) {
      opts.onDanglingBlocked?.()
      opts.onMissingContextEvent?.('guard.question_missing_context', 'dangling_reference')
      return jsonOut({
        ok: false,
        error: formatMissingContextRejection(dangling.matched),
      })
    }
  }
  return undefined
}
