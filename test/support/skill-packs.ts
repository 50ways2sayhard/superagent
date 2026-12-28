import { mkdirSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { tempDir } from './tmp.ts'

// Writes a pack directory: { 'skill/SKILL.md': '...', 'skill/scripts/x.sh': '...' }.
export function packDir(files: Record<string, string>): string {
  const dir = tempDir('sa-pack-')
  for (const [rel, content] of Object.entries(files)) {
    mkdirSync(dirname(join(dir, rel)), { recursive: true })
    writeFileSync(join(dir, rel), content)
  }
  return dir
}

export const skillMd = (name: string, body = 'Do the thing.', agents?: string[]) =>
  `---\nname: ${name}\ndescription: ${name} skill\n${agents ? `agents: [${agents.join(', ')}]\n` : ''}---\n\n${body}\n`
