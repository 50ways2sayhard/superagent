// Project mention resolution (uses Hub mention helpers) + re-exports pure project config helpers.
import {
  consumeFileTokenEnd,
  consumePlanTokenEnd,
  consumeRoleTokenEnd,
  isMentionBoundary,
  isMentionStart,
  stripSkillAppendix,
} from './mentions.ts'
import type { ProjectConfig } from '../../config/defaults.ts'
import {
  findProjectByRef,
  generateProjectId,
  gitRepoSlug,
  projectLocation,
  projectSummaryLine,
  projectWorkspaceOf,
  validateProjects,
} from '../../config/projects.ts'

export {
  findProjectByRef,
  generateProjectId,
  gitRepoSlug,
  projectLocation,
  projectSummaryLine,
  projectWorkspaceOf,
  validateProjects,
}

// Extract projects explicitly mentioned with `@<name>` in order of appearance.
// Longest names are checked first so `@app-web` wins over `@app`.
export function extractProjectMentions(text: string, projects: ProjectConfig[]): ProjectConfig[] {
  const scan = stripSkillAppendix(text)
  if (!scan || !projects.length) return []
  const ordered = [...projects].sort((a, b) => b.name.length - a.name.length)
  const matches: { index: number; project: ProjectConfig }[] = []
  const seen = new Set<string>()

  for (let i = 0; i < scan.length; i++) {
    if (!isMentionStart(scan, i)) continue
    const skipEnd =
      consumeFileTokenEnd(scan, i) ?? consumeRoleTokenEnd(scan, i) ?? consumePlanTokenEnd(scan, i)
    if (skipEnd !== null) {
      i = Math.max(i, skipEnd - 1)
      continue
    }
    const rest = scan.slice(i + 1)
    const restLower = rest.toLowerCase()
    const hit =
      ordered.find(
        (p) => rest.startsWith(p.name) && isMentionBoundary(p.name, rest.slice(p.name.length)),
      ) ??
      ordered.find(
        (p) =>
          restLower.startsWith(p.name.toLowerCase()) &&
          isMentionBoundary(p.name, rest.slice(p.name.length)),
      )
    if (hit) {
      if (!seen.has(hit.name)) {
        seen.add(hit.name)
        matches.push({ index: i, project: hit })
      }
      i += hit.name.length
    }
  }
  return matches.sort((a, b) => a.index - b.index).map((m) => m.project)
}

// Resolve the project behind a trigger:
// 1. Explicit `@<project>` mention in the text
// 2. Explicit `projectId`
// 3. Router's explicit `project` routing decision (matches id or name)
// 4. Matching `scope` (exact project name or `owner/repo` from gitUrl)
export function resolveProject(
  projects: ProjectConfig[],
  input: { text?: string; scope?: string; hintedProject?: string; projectId?: string },
): ProjectConfig | undefined {
  if (!projects.length) return undefined
  const mentioned = extractProjectMentions(input.text ?? '', projects)[0]
  if (mentioned) return mentioned
  if (input.projectId) {
    const byId = projects.find((p) => p.id === input.projectId)
    if (byId) return byId
  }
  if (input.hintedProject) {
    const hinted = projects.find(
      (p) => p.id === input.hintedProject || p.name === input.hintedProject,
    )
    if (hinted) return hinted
  }
  const scope = input.scope?.trim()
  if (scope) {
    const byName = projects.find((p) => p.name === scope)
    if (byName) return byName
    const scopeLower = scope.toLowerCase()
    const bySlug = projects.find(
      (p) => p.kind === 'git' && gitRepoSlug(p.gitUrl)?.toLowerCase() === scopeLower,
    )
    if (bySlug) return bySlug
  }
  return undefined
}
