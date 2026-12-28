import { writeFileSync } from 'node:fs'
import { join } from 'node:path'
import type {
  AgentAdapter,
  AgentEvent,
  AssignmentContext,
  InstalledSkill,
} from '../../src/adapters/runner/agents/adapter.ts'
import { tempDir } from './tmp.ts'

export function ctx(over: Partial<AssignmentContext> = {}): AssignmentContext {
  return {
    ticketId: 'T-1',
    assignmentId: 'A-1',
    shortName: 't-1',
    dir: tempDir('sa-work-'),
    prompt: 'Fix the parser',
    contextFile: '/dev/null',
    ...over,
  }
}

export async function collect(adapter: AgentAdapter, c: AssignmentContext): Promise<AgentEvent[]> {
  const h = await adapter.start(c)
  const events: AgentEvent[] = []
  for await (const e of adapter.events(h)) events.push(e)
  return events
}

export function skill(name: string, body: string): InstalledSkill {
  const dir = tempDir('sa-skill-')
  writeFileSync(join(dir, 'SKILL.md'), `---\nname: ${name.split('/')[1]}\n---\n${body}\n`)
  return { name, version: 'v1', dir }
}
