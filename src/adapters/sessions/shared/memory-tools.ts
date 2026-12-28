// Shared memory tools (`save_memory`, `read_memory`, `list_memories`) for Plan and Role sessions.
import { bool, num, obj, oneOf, opt, str } from '@earendil-works/pi-schema'
import { defineTool, type ToolRegistration } from '@earendil-works/pi-durable'

export type MemoryScopeKind = 'global' | 'project' | 'role' | 'plan' | 'worker'

export interface SaveMemoryArgs {
  scopeKind: 'plan' | 'role' | 'project'
  key: string
  abstract: string
  content?: string
}

export interface ReadMemoryArgs {
  id?: number
  key?: string
}

export interface ListMemoriesArgs {
  scopeKind?: MemoryScopeKind
  keyPrefix?: string
  query?: string
  includeArchived?: boolean
}

export interface MemoryToolsOptions {
  saveMemory?: (args: SaveMemoryArgs) => unknown
  readMemory?: (args: ReadMemoryArgs) => unknown
  listMemories?: (args: ListMemoriesArgs) => unknown
  includeArchived?: boolean
  descriptions?: { saveMemory?: string; readMemory?: string; listMemories?: string }
}

const jsonOut = (value: unknown, pretty = false) => ({
  output: [
    {
      type: 'text' as const,
      text: pretty ? JSON.stringify(value, null, 2) : JSON.stringify(value),
    },
  ],
})

const DEFAULT_SAVE_MEMORY_DESCRIPTION =
  'Save a low-trust agent note memory (`key + abstract + content?`). Keys must be dot-namespaced lowercase (`git.*`, `verify.*`, `repo.*`, `workflow.*`, `env.*`), `abstract` <= 100 chars, optional `content` <= 2000 chars.'

export function createMemoryTools(opts: MemoryToolsOptions): ToolRegistration[] {
  const saveMemoryTool = defineTool({
    name: 'save_memory',
    description: opts.descriptions?.saveMemory ?? DEFAULT_SAVE_MEMORY_DESCRIPTION,
    parameters: obj({
      scopeKind: oneOf(['plan', 'role', 'project'] as const),
      key: str(),
      abstract: str(),
      content: opt(str()),
    }),
    replay: 'safe',
    execute: async (args) =>
      jsonOut(
        opts.saveMemory ? opts.saveMemory(args) : { ok: false, error: 'save_memory unavailable' },
      ),
  })

  const readMemoryTool = defineTool({
    name: 'read_memory',
    description:
      opts.descriptions?.readMemory ??
      'Read full detail (`content`) of a visible memory by `id` or `key`.',
    parameters: obj({ id: opt(num()), key: opt(str()) }),
    replay: 'safe',
    execute: async (args) =>
      jsonOut(
        opts.readMemory ? opts.readMemory(args) : { ok: false, error: 'read_memory unavailable' },
        true,
      ),
  })

  const listMemoryFields = {
    scopeKind: opt(oneOf(['global', 'project', 'role', 'plan', 'worker'] as const)),
    keyPrefix: opt(str()),
    query: opt(str()),
    ...(opts.includeArchived ? { includeArchived: opt(bool()) } : {}),
  }

  const listMemoriesTool = defineTool({
    name: 'list_memories',
    description:
      opts.descriptions?.listMemories ??
      'List memories visible to this session (filter by scopeKind, keyPrefix, or query).',
    parameters: obj(listMemoryFields),
    replay: 'safe',
    execute: async (args) =>
      jsonOut(
        opts.listMemories
          ? opts.listMemories(args as ListMemoriesArgs)
          : { error: 'list_memories unavailable' },
        true,
      ),
  })

  return [saveMemoryTool, readMemoryTool, listMemoriesTool]
}
