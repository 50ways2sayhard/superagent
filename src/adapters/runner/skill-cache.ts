// Node-side Skill cache (§9.3): <workRoot>/.skills/<pack>/<skill>/<version>/. Content is verified
// against its version hash before it is ever written, so a cached directory is always trustworthy.
import { existsSync, mkdirSync, renameSync, rmSync, writeFileSync } from 'node:fs'
import { dirname, join, normalize, isAbsolute } from 'node:path'
import { skillHash, type SkillBundle, type SkillRef } from '../../protocol/skills.ts'
import type { InstalledSkill } from './agents/adapter.ts'

export interface SkillSource {
  fetch(ref: SkillRef): Promise<SkillBundle>
}

export class SkillCache {
  root: string
  source?: SkillSource

  constructor(workRoot: string, source?: SkillSource) {
    this.root = join(workRoot, '.skills')
    this.source = source
  }

  async ensure(refs: SkillRef[]): Promise<InstalledSkill[]> {
    const out: InstalledSkill[] = []
    for (const ref of refs) out.push({ ...ref, dir: await this.one(ref) })
    return out
  }

  private async one(ref: SkillRef): Promise<string> {
    const dir = join(this.root, ...ref.name.split('/').map(safeSegment), safeSegment(ref.version))
    if (existsSync(join(dir, 'SKILL.md'))) return dir
    if (!this.source)
      throw new Error(`skill ${ref.name}@${ref.version} is not cached and no source is configured`)
    const bundle = await this.source.fetch(ref)
    if (!bundle?.files || skillHash(bundle.files) !== ref.version)
      throw new Error(`skill ${ref.name}@${ref.version}: hash mismatch`)
    // Write next to the target, then rename, so a crash never leaves a half-written version.
    const tmp = `${dir}.tmp-${process.pid}-${Date.now()}`
    for (const [rel, b64] of Object.entries(bundle.files)) {
      const path = normalize(join(tmp, rel))
      if (isAbsolute(rel) || !path.startsWith(tmp + '/'))
        throw new Error(`skill ${ref.name}: bad path ${rel}`)
      mkdirSync(dirname(path), { recursive: true })
      writeFileSync(path, Buffer.from(b64, 'base64'))
    }
    mkdirSync(dirname(dir), { recursive: true })
    if (existsSync(dir)) rmSync(dir, { recursive: true, force: true })
    renameSync(tmp, dir)
    return dir
  }
}

function safeSegment(s: string): string {
  if (!/^[A-Za-z0-9._-]+$/.test(s) || s === '.' || s === '..')
    throw new Error(`invalid skill name segment: ${s}`)
  return s
}
