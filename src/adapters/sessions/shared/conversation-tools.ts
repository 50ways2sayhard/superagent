// Shared conversation lookup tools (`conversation_search`, `conversation_read`)
// for Main Router and Plan sessions.
import { bool, num, obj, oneOf, opt, str } from '@earendil-works/pi-schema'
import { defineTool, type ToolRegistration } from '@earendil-works/pi-durable'
import { jsonOut } from './tool-output.ts'

export type ConversationSpeaker = 'person' | 'role' | 'router'

export interface BaseConversationSearchArgs {
  query: string
  since?: string
  until?: string
  speaker?: ConversationSpeaker
  limit?: number
  offset?: number
  relaxed?: boolean
}

export interface ConversationSearchArgs extends BaseConversationSearchArgs {
  triggerId?: string
  scope?: string
}

export interface TriggeredConversationSearchArgs extends BaseConversationSearchArgs {
  triggerId: string
  scope?: string
}

export interface BaseConversationReadArgs {
  id: number
  around?: number
  offset?: number
  maxChars?: number
}

export interface ConversationReadArgs extends BaseConversationReadArgs {
  triggerId?: string
}

export interface TriggeredConversationReadArgs extends BaseConversationReadArgs {
  triggerId: string
}

export interface ConversationToolsDescriptions {
  search?: string
  read?: string
}

export interface TriggeredConversationToolsOptions {
  includeTriggerId: true
  includeScope?: boolean
  searchConversation?: (args: TriggeredConversationSearchArgs) => unknown
  readConversation?: (args: TriggeredConversationReadArgs) => unknown
  descriptions?: ConversationToolsDescriptions
}

export interface ScopedConversationToolsOptions {
  includeTriggerId?: false
  includeScope?: boolean
  searchConversation?: (args: BaseConversationSearchArgs & { scope?: string }) => unknown
  readConversation?: (args: BaseConversationReadArgs) => unknown
  descriptions?: ConversationToolsDescriptions
}

export type ConversationToolsOptions =
  | TriggeredConversationToolsOptions
  | ScopedConversationToolsOptions

const DEFAULT_CONVERSATION_SEARCH_DESCRIPTION =
  "Full-text search across earlier conversation history visible to this trigger's actor (supports CJK exact phrases, English/ID tokens, `|` or `OR`, `relaxed: true` OR fallback, `since`/`until` timestamps, `speaker`, `scope`, and pagination)."

const DEFAULT_CONVERSATION_READ_DESCRIPTION =
  'Read a specific conversation entry by `id` with optional surrounding neighbors (`around`: 0-5) and UTF-16-safe chunking (`offset`, `maxChars`: 200-8000). Enforces the same actor visibility rules as conversation_search.'

export function createConversationTools(opts: ConversationToolsOptions): ToolRegistration[] {
  const searchFields = {
    ...(opts.includeTriggerId ? { triggerId: str() } : {}),
    query: str(),
    ...(opts.includeScope ? { scope: opt(str()) } : {}),
    since: opt(str()),
    until: opt(str()),
    speaker: opt(oneOf(['person', 'role', 'router'] as const)),
    limit: opt(num()),
    offset: opt(num()),
    relaxed: opt(bool()),
  }

  const conversationSearch = defineTool({
    name: 'conversation_search',
    description: opts.descriptions?.search ?? DEFAULT_CONVERSATION_SEARCH_DESCRIPTION,
    parameters: obj(searchFields),
    replay: 'safe',
    execute: async (args) =>
      jsonOut(
        opts.searchConversation
          ? opts.searchConversation(args as never)
          : { ok: false, error: 'conversation_search unavailable' },
        true,
      ),
  })

  const readFields = {
    ...(opts.includeTriggerId ? { triggerId: str() } : {}),
    id: num(),
    around: opt(num()),
    offset: opt(num()),
    maxChars: opt(num()),
  }

  const conversationRead = defineTool({
    name: 'conversation_read',
    description: opts.descriptions?.read ?? DEFAULT_CONVERSATION_READ_DESCRIPTION,
    parameters: obj(readFields),
    replay: 'safe',
    execute: async (args) =>
      jsonOut(
        opts.readConversation
          ? opts.readConversation(args as never)
          : { ok: false, error: 'conversation_read unavailable' },
        true,
      ),
  })

  return [conversationSearch, conversationRead]
}
