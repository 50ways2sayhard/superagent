import { test } from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, readdirSync, readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { parse as parseYaml } from 'yaml'

const ROOT = resolve(import.meta.dirname, '..')
const PUB_DEV_URL = 'https://pub.dev'
const PUB_REFRESH_HINT = 'PUB_HOSTED_URL=https://pub.dev npm run gui:pub-get'

interface DependencySections {
  dependencies?: Record<string, string>
  devDependencies?: Record<string, string>
  optionalDependencies?: Record<string, string>
}

interface PackageLockEntry extends DependencySections {
  version?: string
  hasInstallScript?: boolean
}

interface PackageLock {
  lockfileVersion?: number
  packages?: Record<string, PackageLockEntry>
}

interface Pubspec {
  name?: string
  workspace?: unknown
  dependencies?: Record<string, unknown>
  dev_dependencies?: Record<string, unknown>
}

interface PubspecLockEntry {
  source?: string
  description?: { url?: unknown } | string | null
}

interface PubspecLock {
  packages?: Record<string, PubspecLockEntry>
}

interface DependabotGroup {
  patterns?: unknown
  'update-types'?: unknown
}

interface DependabotUpdate {
  'package-ecosystem'?: unknown
  directory?: unknown
  schedule?: { interval?: unknown } | null
  'open-pull-requests-limit'?: unknown
  groups?: Record<string, DependabotGroup> | null
}

interface DependabotConfig {
  version?: unknown
  updates?: DependabotUpdate[]
}

interface WorkflowStep {
  id?: unknown
  name?: unknown
  uses?: unknown
  run?: unknown
  env?: Record<string, unknown>
  'working-directory'?: unknown
  with?: Record<string, unknown>
}

interface WorkflowJob {
  needs?: unknown
  defaults?: {
    run?: {
      'working-directory'?: unknown
    }
  }
  outputs?: Record<string, unknown>
  steps?: unknown
}

interface WorkflowDocument {
  jobs?: Record<string, WorkflowJob>
}

interface CompositeActionDocument {
  runs?: {
    using?: unknown
    steps?: unknown
  }
}

interface LocalActionResolved {
  actionPath: string
  content: string
}

type LocalActionResolver = (usesRef: string) => LocalActionResolved | null

const DEPENDENCY_SECTIONS = ['dependencies', 'devDependencies', 'optionalDependencies'] as const
const PUBSPEC_DEPENDENCY_SECTIONS = ['dependencies', 'dev_dependencies'] as const
const FLUTTER_ACTION_PREFIX = 'subosito/flutter-action@'
const STEP_OUTPUT_EXPR_RE = /^\$\{\{\s*steps\.([A-Za-z0-9_-]+)\.outputs\.([A-Za-z0-9_-]+)\s*\}\}$/
const NEED_OUTPUT_EXPR_RE = /^\$\{\{\s*needs\.([A-Za-z0-9_-]+)\.outputs\.([A-Za-z0-9_-]+)\s*\}\}$/
const INPUT_EXPR_RE = /^\$\{\{\s*inputs\.([A-Za-z0-9_-]+)\s*\}\}$/
const FVMRC_WIRING_HINT =
  'Read `.flutter` from `.fvmrc` into `$GITHUB_OUTPUT` and pass `${{ steps.<id>.outputs.<key> }}` or `${{ needs.<job>.outputs.<key> }}` to `flutter-version`.'
const ALLOWED_INSTALL_SCRIPT_PACKAGES = new Set<string>([
  'node_modules/node-pty',
  'node_modules/protobufjs',
])
const ENV_ASSIGNMENT_RE = '[A-Za-z_][A-Za-z0-9_]*=(?:"[^"]*"|\'[^\']*\'|\\S+)'
const NPM_VALUE_OPTION_NAMES =
  'prefix|cache|loglevel|registry|userconfig|globalconfig|workspace|color|cwd'
const NPM_VALUE_OPTION_RE = `(?:--(?:${NPM_VALUE_OPTION_NAMES})|-[Cw])\\s+(?:"[^"]*"|'[^']*'|[^\\s-]+)`
const NPM_FLAG_OPTION_RE = `(?:--(?!(?:${NPM_VALUE_OPTION_NAMES})(?:\\s|$))[A-Za-z0-9][A-Za-z0-9-]*(?:=(?:"[^"]*"|'[^']*'|\\S+))?|-(?![Cw](?:\\s|$))[A-Za-z])`
const NPM_CI_COMMAND_RE = new RegExp(
  `^(?:${ENV_ASSIGNMENT_RE}\\s+)*(?:env\\s+(?:${ENV_ASSIGNMENT_RE}\\s+)*)?npm(?:\\s+(?:${NPM_VALUE_OPTION_RE}|${NPM_FLAG_OPTION_RE}))*\\s+(?:ci|clean-install)(?:\\s|$)`,
)
const IGNORE_SCRIPTS_FLAG_RE = /(?:^|\s)--ignore-scripts(?:=true)?(?:\s|$)/
const IGNORE_SCRIPTS_FALSE_RE = /(?:^|\s)--ignore-scripts=false(?:\s|$)/
const MACOS_NODE_PTY_HINT =
  'On macOS, any `--ignore-scripts` install skips root `postinstall` and must also run `node scripts/fix-node-pty.mjs` so `node-pty` `darwin-*/spawn-helper` has execute permissions (see docs/postmortems/2026-12-30-node-pty-spawn-helper-mode.md).'

function validateFvmrc(fvmrcContent: string): string {
  let parsed: unknown
  try {
    parsed = JSON.parse(fvmrcContent)
  } catch (error) {
    assert.fail(
      `.fvmrc must contain valid JSON with a non-empty "flutter" string: ${error instanceof Error ? error.message : String(error)}`,
    )
  }

  assert.ok(
    parsed && typeof parsed === 'object' && !Array.isArray(parsed),
    '.fvmrc must be a JSON object defining a non-empty "flutter" string',
  )

  const flutterVersion = (parsed as Record<string, unknown>).flutter
  assert.ok(
    typeof flutterVersion === 'string' && flutterVersion.trim().length > 0,
    '.fvmrc must define a non-empty string "flutter" version',
  )

  return flutterVersion.trim()
}

function normalizeJobNeeds(needs: unknown): string[] {
  if (typeof needs === 'string') return [needs]
  if (Array.isArray(needs)) {
    return needs.filter((item): item is string => typeof item === 'string')
  }
  return []
}

function assertFvmrcReaderStep(
  workflowPath: string,
  jobId: string,
  job: WorkflowJob,
  stepId: string,
  outputKey: string,
  beforeIndex?: number,
): void {
  const steps = Array.isArray(job.steps) ? (job.steps as WorkflowStep[]) : []
  const searchEnd = beforeIndex ?? steps.length
  const readerIndex = steps.findIndex(
    (candidate, index) => index < searchEnd && candidate?.id === stepId,
  )

  assert.ok(
    readerIndex !== -1,
    `${workflowPath} job "${jobId}" references steps.${stepId}.outputs.${outputKey}, but no preceding step with id "${stepId}" was found. ${FVMRC_WIRING_HINT}`,
  )

  const readerStep = steps[readerIndex]
  const runScript = typeof readerStep?.run === 'string' ? readerStep.run : ''
  assert.ok(
    runScript.includes('.fvmrc') &&
      runScript.includes('GITHUB_OUTPUT') &&
      runScript.includes(`${outputKey}=`),
    `${workflowPath} job "${jobId}" step "${stepId}" must read ".fvmrc" and write "${outputKey}=" to "$GITHUB_OUTPUT". ${FVMRC_WIRING_HINT}`,
  )

  const defaultWorkingDir = job.defaults?.run?.['working-directory']
  if (typeof defaultWorkingDir === 'string' && defaultWorkingDir !== '.') {
    assert.equal(
      readerStep?.['working-directory'],
      '.',
      `${workflowPath} job "${jobId}" sets default working-directory "${defaultWorkingDir}", so step "${stepId}" must set working-directory: . to read ".fvmrc" from the repository root.`,
    )
  }
}

function resolveLocalCompositeAction(usesRef: string): LocalActionResolved | null {
  if (!usesRef.startsWith('./')) return null
  const relDir = usesRef.slice(2).replace(/\/+$/, '')
  for (const filename of ['action.yml', 'action.yaml']) {
    const fullPath = resolve(ROOT, relDir, filename)
    if (existsSync(fullPath)) {
      return {
        actionPath: `${relDir}/${filename}`,
        content: readFileSync(fullPath, 'utf8'),
      }
    }
  }
  assert.fail(
    `Local action "${usesRef}" referenced by workflow was not found (expected ${relDir}/action.yml or ${relDir}/action.yaml)`,
  )
}

function assertCompositeFvmrcReaderStep(
  actionPath: string,
  steps: WorkflowStep[],
  stepId: string,
  outputKey: string,
  beforeIndex: number,
): void {
  const readerIndex = steps.findIndex(
    (candidate, index) => index < beforeIndex && candidate?.id === stepId,
  )

  assert.ok(
    readerIndex !== -1,
    `${actionPath} references steps.${stepId}.outputs.${outputKey}, but no preceding step with id "${stepId}" was found. ${FVMRC_WIRING_HINT}`,
  )

  const readerStep = steps[readerIndex]
  const runScript = typeof readerStep?.run === 'string' ? readerStep.run : ''
  assert.ok(
    runScript.includes('.fvmrc') &&
      runScript.includes('GITHUB_OUTPUT') &&
      runScript.includes(`${outputKey}=`),
    `${actionPath} step "${stepId}" must read ".fvmrc" and write "${outputKey}=" to "$GITHUB_OUTPUT". ${FVMRC_WIRING_HINT}`,
  )

  const stepWorkingDir = readerStep?.['working-directory']
  if (stepWorkingDir !== undefined) {
    assert.equal(
      stepWorkingDir,
      '.',
      `${actionPath} step "${stepId}" must use working-directory: . (or omit it) to read ".fvmrc" from the repository root.`,
    )
  }
}

function validateWorkflowFlutterVersionExpr(
  workflowPath: string,
  jobs: Record<string, WorkflowJob>,
  jobId: string,
  job: WorkflowJob,
  stepLabel: string,
  stepIndex: number,
  flutterVersion: unknown,
): void {
  assert.ok(
    typeof flutterVersion === 'string' && flutterVersion.trim().length > 0,
    `${workflowPath} job "${jobId}" (${stepLabel}) must pass a dynamic workflow expression to with.flutter-version. ${FVMRC_WIRING_HINT}`,
  )

  const trimmedVersion = flutterVersion.trim()
  const stepMatch = STEP_OUTPUT_EXPR_RE.exec(trimmedVersion)
  if (stepMatch) {
    const [, stepId, outputKey] = stepMatch
    assertFvmrcReaderStep(workflowPath, jobId, job, stepId, outputKey, stepIndex)
    return
  }

  const needMatch = NEED_OUTPUT_EXPR_RE.exec(trimmedVersion)
  if (needMatch) {
    const [, needJobId, outputKey] = needMatch
    const declaredNeeds = normalizeJobNeeds(job.needs)
    assert.ok(
      declaredNeeds.includes(needJobId),
      `${workflowPath} job "${jobId}" (${stepLabel}) references needs.${needJobId}.outputs.${outputKey}, but "${needJobId}" is not listed in job.needs. ${FVMRC_WIRING_HINT}`,
    )

    const upstreamJob: WorkflowJob | undefined = jobs[needJobId]
    assert.ok(
      upstreamJob && typeof upstreamJob === 'object',
      `${workflowPath} job "${jobId}" (${stepLabel}) references unknown upstream job "${needJobId}". ${FVMRC_WIRING_HINT}`,
    )

    const upstreamOutputExpr = upstreamJob.outputs?.[outputKey]
    assert.ok(
      typeof upstreamOutputExpr === 'string',
      `${workflowPath} job "${needJobId}" must expose outputs.${outputKey} from a step that reads ".fvmrc". ${FVMRC_WIRING_HINT}`,
    )

    const upstreamStepMatch = STEP_OUTPUT_EXPR_RE.exec(upstreamOutputExpr.trim())
    assert.ok(
      upstreamStepMatch,
      `${workflowPath} job "${needJobId}" outputs.${outputKey} must reference a step output (got "${upstreamOutputExpr}"). ${FVMRC_WIRING_HINT}`,
    )

    const [, upstreamStepId, upstreamStepOutputKey] = upstreamStepMatch
    assertFvmrcReaderStep(
      workflowPath,
      needJobId,
      upstreamJob,
      upstreamStepId,
      upstreamStepOutputKey,
    )
    return
  }

  assert.fail(
    `${workflowPath} job "${jobId}" (${stepLabel}) hardcodes or uses an unsupported flutter-version value "${trimmedVersion}". ${FVMRC_WIRING_HINT}`,
  )
}

function validateWorkflowFlutterWiring(
  workflowPath: string,
  workflowContent: string,
  resolveLocalAction: LocalActionResolver = resolveLocalCompositeAction,
): number {
  const workflow = parseYaml(workflowContent) as WorkflowDocument | null
  assert.ok(
    workflow && typeof workflow === 'object' && workflow.jobs && typeof workflow.jobs === 'object',
    `${workflowPath} must be a valid workflow YAML defining a jobs map`,
  )

  const jobs = workflow.jobs
  let flutterStepCount = 0
  for (const [jobId, job] of Object.entries(jobs)) {
    const steps = Array.isArray(job?.steps) ? (job.steps as WorkflowStep[]) : []
    for (let stepIndex = 0; stepIndex < steps.length; stepIndex += 1) {
      const step = steps[stepIndex]
      if (typeof step?.uses !== 'string') {
        continue
      }

      if (step.uses.startsWith(FLUTTER_ACTION_PREFIX)) {
        flutterStepCount += 1
        const stepLabel = typeof step.name === 'string' ? step.name : `step #${stepIndex + 1}`
        validateWorkflowFlutterVersionExpr(
          workflowPath,
          jobs,
          jobId,
          job,
          stepLabel,
          stepIndex,
          step.with?.['flutter-version'],
        )
        continue
      }

      if (!step.uses.startsWith('./')) {
        continue
      }

      const localAction = resolveLocalAction(step.uses)
      if (!localAction) continue

      const actionDoc = parseYaml(localAction.content) as CompositeActionDocument | null
      if (actionDoc?.runs?.using !== 'composite' || !Array.isArray(actionDoc.runs.steps)) {
        continue
      }

      const actionSteps = actionDoc.runs.steps as WorkflowStep[]
      for (let actionStepIndex = 0; actionStepIndex < actionSteps.length; actionStepIndex += 1) {
        const actionStep = actionSteps[actionStepIndex]
        if (
          typeof actionStep?.uses !== 'string' ||
          !actionStep.uses.startsWith(FLUTTER_ACTION_PREFIX)
        ) {
          continue
        }

        flutterStepCount += 1
        const actionStepLabel =
          typeof actionStep.name === 'string' ? actionStep.name : `step #${actionStepIndex + 1}`
        const flutterVersion = actionStep.with?.['flutter-version']

        assert.ok(
          typeof flutterVersion === 'string' && flutterVersion.trim().length > 0,
          `${localAction.actionPath} (${actionStepLabel}, used by ${workflowPath} job "${jobId}") must pass a dynamic expression to with.flutter-version. ${FVMRC_WIRING_HINT}`,
        )

        const trimmedVersion = flutterVersion.trim()
        const compositeStepMatch = STEP_OUTPUT_EXPR_RE.exec(trimmedVersion)
        if (compositeStepMatch) {
          const [, stepId, outputKey] = compositeStepMatch
          assertCompositeFvmrcReaderStep(
            localAction.actionPath,
            actionSteps,
            stepId,
            outputKey,
            actionStepIndex,
          )
          continue
        }

        const inputMatch = INPUT_EXPR_RE.exec(trimmedVersion)
        if (inputMatch) {
          const [, inputName] = inputMatch
          const callerStepLabel =
            typeof step.name === 'string'
              ? `${step.name} -> ${localAction.actionPath} (${actionStepLabel})`
              : `${step.uses} -> ${localAction.actionPath} (${actionStepLabel})`
          validateWorkflowFlutterVersionExpr(
            workflowPath,
            jobs,
            jobId,
            job,
            callerStepLabel,
            stepIndex,
            step.with?.[inputName],
          )
          continue
        }

        assert.fail(
          `${localAction.actionPath} (${actionStepLabel}, used by ${workflowPath} job "${jobId}") hardcodes or uses an unsupported flutter-version value "${trimmedVersion}". ${FVMRC_WIRING_HINT}`,
        )
      }
    }
  }

  return flutterStepCount
}

function validateReleasePublishWorkflow(workflowContent: string): void {
  const workflow = parseYaml(workflowContent) as WorkflowDocument | null
  assert.ok(
    workflow && typeof workflow === 'object' && workflow.jobs && typeof workflow.jobs === 'object',
    '.github/workflows/release.yml must be a valid workflow YAML defining a jobs map',
  )

  const publishJob = workflow.jobs.publish
  assert.ok(
    publishJob && typeof publishJob === 'object' && Array.isArray(publishJob.steps),
    '.github/workflows/release.yml must define a publish job with steps',
  )

  const steps = publishJob.steps as WorkflowStep[]
  const publishStep = steps.find((step) => step?.name === 'Publish GitHub Release')
  assert.ok(
    publishStep,
    '.github/workflows/release.yml publish job must define a "Publish GitHub Release" step',
  )

  const env = publishStep.env
  assert.ok(
    env && typeof env === 'object',
    '"Publish GitHub Release" step must bind required environment variables via env:',
  )
  for (const key of ['GH_TOKEN', 'GITHUB_REPOSITORY', 'RELEASE_TAG', 'IS_PRERELEASE'] as const) {
    assert.ok(
      typeof env[key] === 'string' && env[key].trim().length > 0,
      `"Publish GitHub Release" step must define non-empty env.${key}`,
    )
  }

  assert.ok(
    typeof publishStep.run === 'string' && publishStep.run.trim().length > 0,
    '"Publish GitHub Release" step must define a non-empty run script',
  )
  const runScript = publishStep.run

  assert.ok(
    !runScript.includes('${{'),
    '"Publish GitHub Release" run script must not interpolate ${{ ... }} expressions directly; use env bindings instead',
  )

  const viewMatch = /\bgh\s+release\s+view\b/.exec(runScript)
  assert.ok(
    viewMatch,
    '"Publish GitHub Release" step must check for an existing release via `gh release view` before creating one',
  )

  const createMatch = /\brelease\s+create\b/.exec(runScript)
  assert.ok(
    createMatch,
    '"Publish GitHub Release" step must create a draft release via `gh release create` when missing',
  )

  const uploadMatch = /\bgh\s+release\s+upload\b/.exec(runScript)
  assert.ok(uploadMatch, '"Publish GitHub Release" step must upload assets via `gh release upload`')

  const editMatch = /\bgh\s+release\s+edit\b/.exec(runScript)
  assert.ok(
    editMatch,
    '"Publish GitHub Release" step must publish the draft release via `gh release edit`',
  )

  assert.ok(
    viewMatch.index < createMatch.index &&
      createMatch.index < uploadMatch.index &&
      uploadMatch.index < editMatch.index,
    '"Publish GitHub Release" step must run `gh release view`, then draft `release create`, then `gh release upload`, then `gh release edit` in order',
  )

  const createSection = runScript.slice(createMatch.index, uploadMatch.index)
  assert.ok(
    /(?:^|\s)--draft(?:\s|$)/.test(createSection),
    '"Publish GitHub Release" step must pass `--draft` to `gh release create`',
  )
  assert.ok(
    /(?:^|\s)--verify-tag(?:\s|$)/.test(createSection) &&
      /(?:^|\s)--generate-notes(?:\s|$)/.test(createSection) &&
      /(?:^|[\s(])--prerelease(?:[\s)]|$)/.test(createSection),
    '"Publish GitHub Release" step must preserve `--verify-tag`, `--generate-notes`, and conditional `--prerelease` on `gh release create`',
  )

  const uploadSection = runScript.slice(uploadMatch.index, editMatch.index)
  assert.ok(
    /(?:^|\s)--clobber(?:\s|$)/.test(uploadSection),
    '"Publish GitHub Release" step must pass `--clobber` to `gh release upload` for idempotent retries',
  )
  for (const asset of [
    'dist/superagent-macos-arm64-${RELEASE_TAG}.zip',
    'dist/superagent-web-${RELEASE_TAG}.tar.gz',
    'dist/SHA256SUMS.txt',
  ]) {
    assert.ok(
      uploadSection.includes(asset),
      `"Publish GitHub Release" step must upload "${asset}" via \`gh release upload\``,
    )
  }

  const editSection = runScript.slice(editMatch.index)
  assert.ok(
    /(?:^|\s)--draft=false(?:\s|$)/.test(editSection),
    '"Publish GitHub Release" step must publish the release via `gh release edit ... --draft=false` after uploads succeed',
  )
}

function validateDependabotConfig(dependabotContent: string): void {
  const config = parseYaml(dependabotContent) as DependabotConfig | null

  assert.ok(config && typeof config === 'object', '.github/dependabot.yml must be a YAML object')
  assert.equal(config.version, 2, '.github/dependabot.yml must specify version: 2')
  assert.ok(Array.isArray(config.updates), '.github/dependabot.yml must define an updates list')

  const requiredEntries = [
    {
      ecosystem: 'github-actions',
      directory: '/',
      requireBoundedPrLimit: false,
      requireMinorPatchGrouping: false,
    },
    {
      ecosystem: 'npm',
      directory: '/',
      requireBoundedPrLimit: true,
      requireMinorPatchGrouping: true,
    },
    {
      ecosystem: 'pub',
      directory: '/clients/gui',
      requireBoundedPrLimit: true,
      requireMinorPatchGrouping: true,
    },
  ] as const

  const updates: DependabotUpdate[] = config.updates

  for (const required of requiredEntries) {
    const entry: DependabotUpdate | undefined = updates.find(
      (item) =>
        item?.['package-ecosystem'] === required.ecosystem &&
        item?.directory === required.directory,
    )
    assert.ok(
      entry,
      `.github/dependabot.yml must configure package-ecosystem "${required.ecosystem}" at directory "${required.directory}"`,
    )
    assert.equal(
      entry.schedule?.interval,
      'weekly',
      `.github/dependabot.yml "${required.ecosystem}" entry must use a weekly schedule`,
    )

    if (required.requireBoundedPrLimit) {
      const limit = entry['open-pull-requests-limit']
      assert.ok(
        typeof limit === 'number' && Number.isSafeInteger(limit) && limit >= 1 && limit <= 10,
        `.github/dependabot.yml "${required.ecosystem}" entry must set a bounded open-pull-requests-limit (1-10)`,
      )
    }

    const groups: DependabotGroup[] =
      entry.groups && typeof entry.groups === 'object' ? Object.values(entry.groups) : []
    assert.ok(
      groups.length > 0,
      `.github/dependabot.yml "${required.ecosystem}" entry must define at least one dependency group`,
    )

    const hasWildcardGroup = groups.some((group) => {
      const patterns = Array.isArray(group?.patterns) ? group.patterns : []
      if (!patterns.includes('*')) return false
      if (!required.requireMinorPatchGrouping) return true
      const updateTypes = Array.isArray(group?.['update-types']) ? group['update-types'] : []
      return (
        updateTypes.includes('minor') &&
        updateTypes.includes('patch') &&
        !updateTypes.includes('major')
      )
    })

    assert.ok(
      hasWildcardGroup,
      required.requireMinorPatchGrouping
        ? `.github/dependabot.yml "${required.ecosystem}" entry must group wildcard minor/patch updates while keeping major upgrades separate`
        : `.github/dependabot.yml "${required.ecosystem}" entry must group wildcard updates`,
    )
  }
}

function validatePackageLockInstallScripts(
  lock: PackageLock,
  allowedPackages: ReadonlySet<string> = ALLOWED_INSTALL_SCRIPT_PACKAGES,
): string[] {
  assert.ok(
    lock.packages && typeof lock.packages === 'object',
    'package-lock.json must define a packages map',
  )

  const found: string[] = []
  const unreviewed: string[] = []
  for (const [pkgPath, entry] of Object.entries(lock.packages)) {
    if (pkgPath === '' || entry?.hasInstallScript !== true) continue
    found.push(pkgPath)
    if (!allowedPackages.has(pkgPath)) {
      const label =
        typeof entry.version === 'string' && entry.version.length > 0
          ? `${pkgPath}@${entry.version}`
          : pkgPath
      unreviewed.push(label)
    }
  }

  unreviewed.sort()
  assert.deepEqual(
    unreviewed,
    [],
    `package-lock.json contains unreviewed package(s) with hasInstallScript: true: ${unreviewed.join(', ')}. Review their lifecycle scripts (CI blocks them via \`npm ci --ignore-scripts\`; ${MACOS_NODE_PTY_HINT}) and either remove the dependency or add the reviewed path to ALLOWED_INSTALL_SCRIPT_PACKAGES in test/lockfile.test.ts.`,
  )

  return found.sort()
}

function splitShellCommands(runScript: string): string[] {
  const withoutContinuations = runScript.replace(/\\\r?\n/g, ' ')
  const lines = withoutContinuations
    .split(/\r?\n/)
    .map((line) => line.replace(/^\s*#.*$/, '').trim())
    .filter((line) => line.length > 0)

  const segments: string[] = []
  for (const line of lines) {
    for (const segment of line.split(/&&|\|\||[;|]/)) {
      const trimmed = segment.trim()
      if (trimmed.length > 0) {
        segments.push(trimmed)
      }
    }
  }
  return segments
}

function assertRunScriptNpmCiIgnoreScripts(sourceLabel: string, runScript: string): number {
  let count = 0
  for (const command of splitShellCommands(runScript)) {
    if (!NPM_CI_COMMAND_RE.test(command)) continue
    count += 1
    assert.ok(
      IGNORE_SCRIPTS_FLAG_RE.test(command) && !IGNORE_SCRIPTS_FALSE_RE.test(command),
      `${sourceLabel} runs \`${command}\` without \`--ignore-scripts\`. Use \`npm ci --ignore-scripts\` to prevent third-party lifecycle scripts from executing on CI/release runners. ${MACOS_NODE_PTY_HINT}`,
    )
  }
  return count
}

function validateWorkflowNpmCiIgnoreScripts(
  workflowPath: string,
  workflowContent: string,
  resolveLocalAction: LocalActionResolver = resolveLocalCompositeAction,
): number {
  const workflow = parseYaml(workflowContent) as WorkflowDocument | null
  assert.ok(
    workflow && typeof workflow === 'object' && workflow.jobs && typeof workflow.jobs === 'object',
    `${workflowPath} must be a valid workflow YAML defining a jobs map`,
  )

  let npmCiCount = 0
  for (const [jobId, job] of Object.entries(workflow.jobs)) {
    const steps = Array.isArray(job?.steps) ? (job.steps as WorkflowStep[]) : []
    for (let stepIndex = 0; stepIndex < steps.length; stepIndex += 1) {
      const step = steps[stepIndex]
      const stepLabel = typeof step?.name === 'string' ? step.name : `step #${stepIndex + 1}`

      if (typeof step?.run === 'string') {
        npmCiCount += assertRunScriptNpmCiIgnoreScripts(
          `${workflowPath} job "${jobId}" (${stepLabel})`,
          step.run,
        )
      }

      if (typeof step?.uses === 'string' && step.uses.startsWith('./')) {
        const localAction = resolveLocalAction(step.uses)
        if (!localAction) continue
        const actionDoc = parseYaml(localAction.content) as CompositeActionDocument | null
        if (actionDoc?.runs?.using !== 'composite' || !Array.isArray(actionDoc.runs.steps)) {
          continue
        }
        const actionSteps = actionDoc.runs.steps as WorkflowStep[]
        for (let actionStepIndex = 0; actionStepIndex < actionSteps.length; actionStepIndex += 1) {
          const actionStep = actionSteps[actionStepIndex]
          if (typeof actionStep?.run !== 'string') continue
          const actionStepLabel =
            typeof actionStep.name === 'string' ? actionStep.name : `step #${actionStepIndex + 1}`
          npmCiCount += assertRunScriptNpmCiIgnoreScripts(
            `${localAction.actionPath} (${actionStepLabel}, used by ${workflowPath} job "${jobId}")`,
            actionStep.run,
          )
        }
      }
    }
  }

  return npmCiCount
}

function readWorkspaceMemberNames(guiDir: string, pubspecContent: string): Set<string> {
  const pubspec = parseYaml(pubspecContent) as Pubspec | null
  const members = new Set<string>()
  if (!Array.isArray(pubspec?.workspace)) return members
  for (const relPath of pubspec.workspace) {
    if (typeof relPath !== 'string' || !relPath.trim()) continue
    const memberPubspecPath = resolve(guiDir, relPath, 'pubspec.yaml')
    if (!existsSync(memberPubspecPath)) continue
    const member = parseYaml(readFileSync(memberPubspecPath, 'utf8')) as Pubspec | null
    if (typeof member?.name === 'string' && member.name.trim()) {
      members.add(member.name.trim())
    }
  }
  return members
}

function validateFlutterLockfile(
  pubspecContent: string,
  lockfileContent: string,
  workspaceMembers: ReadonlySet<string> = new Set(),
): void {
  const pubspec = parseYaml(pubspecContent) as Pubspec | null
  const lockfile = parseYaml(lockfileContent) as PubspecLock | null

  assert.ok(
    lockfile &&
      typeof lockfile === 'object' &&
      lockfile.packages &&
      typeof lockfile.packages === 'object',
    `clients/gui/pubspec.lock must define a packages map; regenerate with \`${PUB_REFRESH_HINT}\``,
  )

  const lockedPackages = lockfile.packages

  for (const section of PUBSPEC_DEPENDENCY_SECTIONS) {
    const declared = pubspec?.[section]
    if (!declared || typeof declared !== 'object') continue
    const missing = Object.keys(declared).filter(
      (name) => !Object.hasOwn(lockedPackages, name) && !workspaceMembers.has(name),
    )
    assert.deepEqual(
      missing,
      [],
      `clients/gui/pubspec.lock is missing ${section} declared in clients/gui/pubspec.yaml: ${missing.join(', ')}; run \`${PUB_REFRESH_HINT}\``,
    )
  }

  const invalidHosts: string[] = []
  for (const [pkgName, entry] of Object.entries(lockedPackages)) {
    if (entry?.source !== 'hosted') continue
    const url =
      entry.description && typeof entry.description === 'object' ? entry.description.url : undefined
    if (url !== PUB_DEV_URL) {
      invalidHosts.push(`${pkgName} (${typeof url === 'string' ? url : String(url)})`)
    }
  }

  assert.deepEqual(
    invalidHosts,
    [],
    `clients/gui/pubspec.lock has hosted packages not pinned to ${PUB_DEV_URL}: ${invalidHosts.slice(0, 5).join(', ')}${invalidHosts.length > 5 ? ` (+${invalidHosts.length - 5} more)` : ''}; regenerate with \`${PUB_REFRESH_HINT}\``,
  )
}

test('package-lock.json root entry stays in sync with package.json', () => {
  const pkg = JSON.parse(readFileSync(resolve(ROOT, 'package.json'), 'utf8')) as DependencySections
  const lock = JSON.parse(readFileSync(resolve(ROOT, 'package-lock.json'), 'utf8')) as PackageLock

  assert.equal(lock.lockfileVersion, 3, 'package-lock.json must use lockfileVersion 3')

  const rootEntry = lock.packages?.['']
  assert.ok(rootEntry, 'package-lock.json must define a root packages[""] entry')

  for (const section of DEPENDENCY_SECTIONS) {
    assert.deepEqual(
      rootEntry[section] ?? {},
      pkg[section] ?? {},
      `package-lock.json packages[""].${section} is out of sync with package.json; run \`npm install --package-lock-only\``,
    )
  }
})

test('clients/gui/pubspec.lock covers pubspec.yaml dependencies and pins hosted packages to https://pub.dev', () => {
  const guiDir = resolve(ROOT, 'clients/gui')
  const pubspecContent = readFileSync(resolve(guiDir, 'pubspec.yaml'), 'utf8')
  const lockfileContent = readFileSync(resolve(guiDir, 'pubspec.lock'), 'utf8')
  const workspaceMembers = readWorkspaceMemberNames(guiDir, pubspecContent)

  validateFlutterLockfile(pubspecContent, lockfileContent, workspaceMembers)
})

test('validateFlutterLockfile fails with an actionable error when a hosted entry uses a non-pub.dev URL', () => {
  const pubspecContent = `
name: superagent_gui
dependencies:
  http: ^1.6.0
`
  const lockfileContent = `
packages:
  http:
    dependency: "direct main"
    description:
      name: http
      sha256: abc123
      url: "https://pub-mirror.example.com"
    source: hosted
    version: "1.6.0"
`

  assert.throws(
    () => validateFlutterLockfile(pubspecContent, lockfileContent),
    /https:\/\/pub\.dev.*https:\/\/pub-mirror\.example\.com.*PUB_HOSTED_URL=https:\/\/pub\.dev npm run gui:pub-get/,
  )
})

test('validateFlutterLockfile fails with an actionable error when a direct dependency is missing from pubspec.lock', () => {
  const pubspecContent = `
name: superagent_gui
dependencies:
  http: ^1.6.0
dev_dependencies:
  bloc_test: ^10.0.0
`
  const lockfileContent = `
packages:
  http:
    dependency: "direct main"
    description:
      name: http
      sha256: abc123
      url: "https://pub.dev"
    source: hosted
    version: "1.6.0"
`

  assert.throws(
    () => validateFlutterLockfile(pubspecContent, lockfileContent),
    /missing dev_dependencies.*bloc_test.*PUB_HOSTED_URL=https:\/\/pub\.dev npm run gui:pub-get/,
  )
})

test('.github/dependabot.yml covers github-actions, npm, and pub with weekly grouping and bounded PR limits', () => {
  const dependabotContent = readFileSync(resolve(ROOT, '.github/dependabot.yml'), 'utf8')
  validateDependabotConfig(dependabotContent)
})

test('validateDependabotConfig fails when an ecosystem entry is missing or unbounded', () => {
  const missingPubConfig = `
version: 2
updates:
  - package-ecosystem: "github-actions"
    directory: "/"
    schedule:
      interval: "weekly"
    groups:
      github-actions:
        patterns:
          - "*"
  - package-ecosystem: "npm"
    directory: "/"
    schedule:
      interval: "weekly"
    open-pull-requests-limit: 5
    groups:
      npm-minor-and-patch:
        patterns:
          - "*"
        update-types:
          - "minor"
          - "patch"
`
  assert.throws(
    () => validateDependabotConfig(missingPubConfig),
    /package-ecosystem "pub" at directory "\/clients\/gui"/,
  )

  const unboundedNpmConfig = `
version: 2
updates:
  - package-ecosystem: "github-actions"
    directory: "/"
    schedule:
      interval: "weekly"
    groups:
      github-actions:
        patterns:
          - "*"
  - package-ecosystem: "npm"
    directory: "/"
    schedule:
      interval: "weekly"
    groups:
      npm-minor-and-patch:
        patterns:
          - "*"
        update-types:
          - "minor"
          - "patch"
  - package-ecosystem: "pub"
    directory: "/clients/gui"
    schedule:
      interval: "weekly"
    open-pull-requests-limit: 5
    groups:
      pub-minor-and-patch:
        patterns:
          - "*"
        update-types:
          - "minor"
          - "patch"
`
  assert.throws(
    () => validateDependabotConfig(unboundedNpmConfig),
    /"npm" entry must set a bounded open-pull-requests-limit/,
  )
})

test('.fvmrc and GitHub Actions workflows wire Flutter SDK version dynamically without hardcoded literals', () => {
  const fvmrcContent = readFileSync(resolve(ROOT, '.fvmrc'), 'utf8')
  validateFvmrc(fvmrcContent)

  const workflowsDir = resolve(ROOT, '.github/workflows')
  const workflowFiles = readdirSync(workflowsDir)
    .filter((file) => file.endsWith('.yml') || file.endsWith('.yaml'))
    .sort()

  assert.ok(workflowFiles.length > 0, '.github/workflows must contain at least one workflow file')

  let totalFlutterSteps = 0
  const flutterStepsByWorkflow = new Map<string, number>()
  for (const file of workflowFiles) {
    const workflowContent = readFileSync(resolve(workflowsDir, file), 'utf8')
    const count = validateWorkflowFlutterWiring(`.github/workflows/${file}`, workflowContent)
    flutterStepsByWorkflow.set(file, count)
    totalFlutterSteps += count
  }

  assert.ok(
    totalFlutterSteps > 0,
    'expected at least one subosito/flutter-action step across .github/workflows/*.{yml,yaml}',
  )
  assert.ok(
    (flutterStepsByWorkflow.get('ci.yml') ?? 0) >= 3,
    'expected .github/workflows/ci.yml split GUI jobs (gui-static, gui-test, gui-web-build) to wire subosito/flutter-action dynamically via .fvmrc',
  )
})

function normalizeShellCommand(script: string): string {
  return script
    .replace(/\\\r?\n/g, ' ')
    .replace(/\s+/g, ' ')
    .trim()
}

function hasFlutterBuildWithNoPub(
  script: string,
  target: 'macos' | 'web',
  mode: '--debug' | '--release',
): boolean {
  const normalized = normalizeShellCommand(script)
  return (
    new RegExp(`(?:^|\\s)flutter build ${target}(?:\\s|$)`).test(normalized) &&
    new RegExp(`(?:^|\\s)${mode}(?:\\s|$)`).test(normalized) &&
    /(?:^|\s)--no-pub(?:\s|$)/.test(normalized)
  )
}

function getEffectiveWorkingDirectory(job: WorkflowJob, step: WorkflowStep): string | undefined {
  if (typeof step['working-directory'] === 'string') {
    return step['working-directory'].trim()
  }
  if (typeof job.defaults?.run?.['working-directory'] === 'string') {
    return job.defaults.run['working-directory'].trim()
  }
  return undefined
}

function validateReleaseWorkflowParity(workflowContent: string): void {
  const parsed = parseYaml(workflowContent) as WorkflowDocument | null
  assert.ok(
    parsed && typeof parsed === 'object',
    '.github/workflows/release.yml must parse as YAML',
  )

  const jobs = parsed.jobs
  assert.ok(jobs && typeof jobs === 'object', '.github/workflows/release.yml must define jobs')

  const macosJob = jobs['build-macos']
  assert.ok(
    macosJob && Array.isArray(macosJob.steps),
    '.github/workflows/release.yml must define a build-macos job with steps',
  )
  const macosSteps = macosJob.steps as WorkflowStep[]

  const macosPubGetIndex = macosSteps.findIndex(
    (step) =>
      getEffectiveWorkingDirectory(macosJob, step) === 'clients/gui' &&
      typeof step.run === 'string' &&
      normalizeShellCommand(step.run).includes('flutter pub get --enforce-lockfile'),
  )
  assert.ok(
    macosPubGetIndex >= 0,
    'build-macos must run `flutter pub get --enforce-lockfile` in clients/gui',
  )

  const macosDebugBuildIndex = macosSteps.findIndex(
    (step) =>
      getEffectiveWorkingDirectory(macosJob, step) === 'clients/gui' &&
      typeof step.run === 'string' &&
      hasFlutterBuildWithNoPub(step.run, 'macos', '--debug'),
  )
  assert.ok(
    macosDebugBuildIndex > macosPubGetIndex,
    'build-macos must run `flutter build macos --debug --no-pub` in clients/gui after `flutter pub get --enforce-lockfile`',
  )

  const macosRunnerTestsIndex = macosSteps.findIndex((step) => {
    if (getEffectiveWorkingDirectory(macosJob, step) !== 'clients/gui/macos') return false
    if (typeof step.run !== 'string') return false
    const normalized = normalizeShellCommand(step.run)
    return (
      normalized.includes('xcodebuild test') &&
      normalized.includes('-workspace Runner.xcworkspace') &&
      normalized.includes('-scheme Runner') &&
      normalized.includes('-configuration Debug') &&
      normalized.includes("-destination 'platform=macOS'") &&
      normalized.includes('CODE_SIGNING_ALLOWED=NO')
    )
  })
  assert.ok(
    macosRunnerTestsIndex > macosDebugBuildIndex,
    'build-macos must run `xcodebuild test` for RunnerTests in clients/gui/macos after `flutter build macos --debug --no-pub`',
  )

  const macosReleaseBuildIndex = macosSteps.findIndex(
    (step) =>
      getEffectiveWorkingDirectory(macosJob, step) === 'clients/gui' &&
      typeof step.run === 'string' &&
      hasFlutterBuildWithNoPub(step.run, 'macos', '--release'),
  )
  assert.ok(
    macosReleaseBuildIndex > macosRunnerTestsIndex,
    'build-macos must run `flutter build macos --release --no-pub` in clients/gui after RunnerTests',
  )

  const macosSmokeCheckIndex = macosSteps.findIndex((step) => {
    if (typeof step.run !== 'string') return false
    const lintIndex = step.run.indexOf('plutil -lint "$APP_BUNDLE/Contents/Info.plist"')
    const plistBuddyIndex = step.run.indexOf(
      '/usr/libexec/PlistBuddy -c \'Print :CFBundleShortVersionString\' "$APP_BUNDLE/Contents/Info.plist"',
    )
    return lintIndex >= 0 && plistBuddyIndex > lintIndex
  })
  assert.ok(
    macosSmokeCheckIndex > macosReleaseBuildIndex,
    'build-macos smoke check must run `plutil -lint "$APP_BUNDLE/Contents/Info.plist"` before PlistBuddy reads version keys',
  )

  const webJob = jobs['build-web']
  assert.ok(
    webJob && Array.isArray(webJob.steps),
    '.github/workflows/release.yml must define a build-web job with steps',
  )
  const webSteps = webJob.steps as WorkflowStep[]

  const webPubGetIndex = webSteps.findIndex(
    (step) =>
      getEffectiveWorkingDirectory(webJob, step) === 'clients/gui' &&
      typeof step.run === 'string' &&
      normalizeShellCommand(step.run).includes('flutter pub get --enforce-lockfile'),
  )
  assert.ok(
    webPubGetIndex >= 0,
    'build-web must run `flutter pub get --enforce-lockfile` in clients/gui',
  )

  const webReleaseBuildIndex = webSteps.findIndex(
    (step) =>
      getEffectiveWorkingDirectory(webJob, step) === 'clients/gui' &&
      typeof step.run === 'string' &&
      hasFlutterBuildWithNoPub(step.run, 'web', '--release'),
  )
  assert.ok(
    webReleaseBuildIndex > webPubGetIndex,
    'build-web must run `flutter build web --release --no-pub` in clients/gui after `flutter pub get --enforce-lockfile`',
  )
}

test('.github/workflows/release.yml runs macOS Debug build, RunnerTests, Info.plist lint, and --no-pub release builds', () => {
  const releaseWorkflow = readFileSync(resolve(ROOT, '.github/workflows/release.yml'), 'utf8')
  validateReleaseWorkflowParity(releaseWorkflow)
})

test('validateReleaseWorkflowParity fails when macOS tests, Info.plist lint, or --no-pub flags are missing', () => {
  const baseWorkflow = readFileSync(resolve(ROOT, '.github/workflows/release.yml'), 'utf8')

  assert.throws(
    () =>
      validateReleaseWorkflowParity(
        baseWorkflow.replace('flutter build macos --debug --no-pub', 'echo skipped'),
      ),
    /flutter build macos --debug --no-pub/,
  )

  assert.throws(
    () => validateReleaseWorkflowParity(baseWorkflow.replace('xcodebuild test', 'echo skipped')),
    /xcodebuild test/,
  )

  assert.throws(
    () =>
      validateReleaseWorkflowParity(
        baseWorkflow.replace('plutil -lint "$APP_BUNDLE/Contents/Info.plist"', ''),
      ),
    /plutil -lint "\$APP_BUNDLE\/Contents\/Info\.plist"/,
  )

  assert.throws(
    () =>
      validateReleaseWorkflowParity(
        baseWorkflow.replace(
          'flutter build macos \\\n            --release \\\n            --no-pub',
          'flutter build macos \\\n            --release',
        ),
      ),
    /flutter build macos --release --no-pub/,
  )

  assert.throws(
    () =>
      validateReleaseWorkflowParity(
        baseWorkflow.replace(
          'flutter build web \\\n            --release \\\n            --no-pub',
          'flutter build web \\\n            --release',
        ),
      ),
    /flutter build web --release --no-pub/,
  )
})

test('validateFvmrc fails with an actionable error when .fvmrc is invalid or missing flutter version', () => {
  assert.throws(() => validateFvmrc('{ invalid json'), /\.fvmrc must contain valid JSON/)
  assert.throws(() => validateFvmrc('{}'), /\.fvmrc must define a non-empty string "flutter"/)
  assert.throws(
    () => validateFvmrc('{"flutter": "   "}'),
    /\.fvmrc must define a non-empty string "flutter"/,
  )
})

test('validateWorkflowFlutterWiring fails with an actionable error when a workflow hardcodes flutter-version', () => {
  const workflowContent = `
name: Example
on: push
jobs:
  gui:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
      - name: Set up Flutter
        uses: subosito/flutter-action@v2
        with:
          flutter-version: "3.47.9"
          channel: stable
`

  assert.throws(
    () => validateWorkflowFlutterWiring('.github/workflows/example.yml', workflowContent),
    /hardcodes or uses an unsupported flutter-version value "3\.47\.9".*\.fvmrc/,
  )
})

test('validateWorkflowFlutterWiring fails with an actionable error when .fvmrc output wiring is broken', () => {
  const workflowContent = `
name: Broken Wiring
on: push
jobs:
  gui:
    runs-on: ubuntu-latest
    defaults:
      run:
        working-directory: clients/gui
    steps:
      - uses: actions/checkout@v7
      - name: Read Flutter version
        id: fvmrc
        run: |
          echo "flutter_version=$(jq -er '.flutter' .fvmrc)" >> "$GITHUB_OUTPUT"
      - name: Set up Flutter
        uses: subosito/flutter-action@v2
        with:
          flutter-version: \${{ steps.fvmrc.outputs.flutter_version }}
`

  assert.throws(
    () => validateWorkflowFlutterWiring('.github/workflows/broken.yml', workflowContent),
    /working-directory: \./,
  )
})

test('validateWorkflowFlutterWiring validates local composite actions across split jobs and rejects hardcoded versions', () => {
  const workflowContent = `
name: Split GUI
on: push
jobs:
  gui-static:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
      - uses: ./.github/actions/setup-flutter
  gui-test:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
      - uses: ./.github/actions/setup-flutter
  gui-web-build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
      - uses: ./.github/actions/setup-flutter
`

  const validCompositeAction = `
name: Set up Flutter
runs:
  using: composite
  steps:
    - name: Read Flutter version from .fvmrc
      id: fvmrc
      shell: bash
      working-directory: .
      run: |
        echo "flutter_version=$(jq -er '.flutter' .fvmrc)" >> "$GITHUB_OUTPUT"
    - name: Set up Flutter
      uses: subosito/flutter-action@v2
      with:
        flutter-version: \${{ steps.fvmrc.outputs.flutter_version }}
`

  const hardcodedCompositeAction = `
name: Set up Flutter
runs:
  using: composite
  steps:
    - name: Set up Flutter
      uses: subosito/flutter-action@v2
      with:
        flutter-version: "3.47.9"
`

  const count = validateWorkflowFlutterWiring(
    '.github/workflows/split.yml',
    workflowContent,
    () => ({
      actionPath: '.github/actions/setup-flutter/action.yml',
      content: validCompositeAction,
    }),
  )
  assert.equal(count, 3)

  assert.throws(
    () =>
      validateWorkflowFlutterWiring('.github/workflows/split.yml', workflowContent, () => ({
        actionPath: '.github/actions/setup-flutter/action.yml',
        content: hardcodedCompositeAction,
      })),
    /\.github\/actions\/setup-flutter\/action\.yml.*hardcodes or uses an unsupported flutter-version value "3\.47\.9".*\.fvmrc/,
  )
})

test('GitHub Actions workflows pass --ignore-scripts to every npm ci invocation', () => {
  const workflowsDir = resolve(ROOT, '.github/workflows')
  const workflowFiles = readdirSync(workflowsDir)
    .filter((file) => file.endsWith('.yml') || file.endsWith('.yaml'))
    .sort()

  assert.ok(workflowFiles.length > 0, '.github/workflows must contain at least one workflow file')

  const npmCiStepsByWorkflow = new Map<string, number>()
  let totalNpmCiSteps = 0
  for (const file of workflowFiles) {
    const workflowContent = readFileSync(resolve(workflowsDir, file), 'utf8')
    const count = validateWorkflowNpmCiIgnoreScripts(`.github/workflows/${file}`, workflowContent)
    npmCiStepsByWorkflow.set(file, count)
    totalNpmCiSteps += count
  }

  assert.ok(
    totalNpmCiSteps >= 2,
    'expected npm ci --ignore-scripts steps across .github/workflows/*.{yml,yaml}',
  )
  assert.ok(
    (npmCiStepsByWorkflow.get('ci.yml') ?? 0) >= 1,
    'expected .github/workflows/ci.yml to run npm ci --ignore-scripts',
  )
  assert.ok(
    (npmCiStepsByWorkflow.get('release.yml') ?? 0) >= 1,
    'expected .github/workflows/release.yml to run npm ci --ignore-scripts',
  )
})

test('validateWorkflowNpmCiIgnoreScripts fails with an actionable error on bare or unguarded npm ci', () => {
  const bareWorkflow = `
name: Bare CI
on: push
jobs:
  verify:
    runs-on: ubuntu-latest
    steps:
      - name: Install dependencies
        run: npm ci
`
  assert.throws(
    () => validateWorkflowNpmCiIgnoreScripts('.github/workflows/bare.yml', bareWorkflow),
    /without `--ignore-scripts`.*npm ci --ignore-scripts/,
  )

  const disabledFlagWorkflow = `
name: Disabled Flag
on: push
jobs:
  verify:
    runs-on: ubuntu-latest
    steps:
      - name: Install dependencies
        run: npm ci --ignore-scripts=false
`
  assert.throws(
    () =>
      validateWorkflowNpmCiIgnoreScripts('.github/workflows/disabled.yml', disabledFlagWorkflow),
    /without `--ignore-scripts`.*npm ci --ignore-scripts/,
  )

  const chainedWorkflow = `
name: Chained
on: push
jobs:
  verify:
    runs-on: ubuntu-latest
    steps:
      - name: Install and test
        run: |
          set -euo pipefail
          # npm ci in comment is ignored
          npm ci --no-audit && npm test
`
  assert.throws(
    () => validateWorkflowNpmCiIgnoreScripts('.github/workflows/chained.yml', chainedWorkflow),
    /without `--ignore-scripts`.*npm ci --ignore-scripts/,
  )

  const guardedWorkflow = `
name: Guarded
on: push
jobs:
  verify:
    runs-on: ubuntu-latest
    steps:
      - name: Install and test
        run: |
          set -euo pipefail
          # npm ci in comment should not trigger
          echo "Run npm ci"
          echo npm ci
          npm run ci
          npm exec ci
          npm --prefix ci install
          npm ci --ignore-scripts --no-audit && npm test
          CI=true npm --prefix=. --ignore-scripts ci
          npm -C clients/gui ci --ignore-scripts
`
  assert.equal(
    validateWorkflowNpmCiIgnoreScripts('.github/workflows/guarded.yml', guardedWorkflow),
    3,
  )

  const prefixedBareWorkflow = `
name: Prefixed Bare
on: push
jobs:
  verify:
    runs-on: ubuntu-latest
    steps:
      - name: Install with prefix
        run: CI=true npm --prefix=. ci
`
  assert.throws(
    () =>
      validateWorkflowNpmCiIgnoreScripts(
        '.github/workflows/prefixed-bare.yml',
        prefixedBareWorkflow,
      ),
    /without `--ignore-scripts`.*scripts\/fix-node-pty\.mjs/,
  )

  const compositeWorkflow = `
name: Composite Node Setup
on: push
jobs:
  verify:
    runs-on: ubuntu-latest
    steps:
      - uses: ./.github/actions/setup-node
`
  const unguardedCompositeAction = `
name: Set up Node
runs:
  using: composite
  steps:
    - name: Install dependencies
      shell: bash
      run: npm ci
`
  const guardedCompositeAction = `
name: Set up Node
runs:
  using: composite
  steps:
    - name: Install dependencies
      shell: bash
      run: npm ci --ignore-scripts
`
  assert.throws(
    () =>
      validateWorkflowNpmCiIgnoreScripts(
        '.github/workflows/composite.yml',
        compositeWorkflow,
        () => ({
          actionPath: '.github/actions/setup-node/action.yml',
          content: unguardedCompositeAction,
        }),
      ),
    /\.github\/actions\/setup-node\/action\.yml.*without `--ignore-scripts`.*scripts\/fix-node-pty\.mjs/,
  )
  assert.equal(
    validateWorkflowNpmCiIgnoreScripts(
      '.github/workflows/composite.yml',
      compositeWorkflow,
      () => ({
        actionPath: '.github/actions/setup-node/action.yml',
        content: guardedCompositeAction,
      }),
    ),
    1,
  )
})

test('package-lock.json only allows reviewed packages with hasInstallScript: true', () => {
  const lock = JSON.parse(readFileSync(resolve(ROOT, 'package-lock.json'), 'utf8')) as PackageLock
  const found = validatePackageLockInstallScripts(lock)

  assert.deepEqual(found, ['node_modules/node-pty', 'node_modules/protobufjs'])
})

test('validatePackageLockInstallScripts fails with an actionable error for unreviewed install scripts', () => {
  const lockWithUnreviewed: PackageLock = {
    lockfileVersion: 3,
    packages: {
      '': {
        dependencies: {},
      },
      'node_modules/node-pty': {
        version: '1.1.0',
        hasInstallScript: true,
      },
      'node_modules/protobufjs': {
        version: '7.6.6',
        hasInstallScript: true,
      },
      'node_modules/evil-pkg': {
        version: '0.1.0',
        hasInstallScript: true,
      },
      'node_modules/safe-pkg': {
        version: '1.0.0',
      },
    },
  }

  assert.throws(
    () => validatePackageLockInstallScripts(lockWithUnreviewed),
    /unreviewed package\(s\) with hasInstallScript: true: node_modules\/evil-pkg@0\.1\.0.*ALLOWED_INSTALL_SCRIPT_PACKAGES/,
  )
})

test('.github/workflows/release.yml publishes GitHub Releases atomically via draft creation and --clobber uploads', () => {
  const releaseWorkflowContent = readFileSync(
    resolve(ROOT, '.github/workflows/release.yml'),
    'utf8',
  )
  validateReleasePublishWorkflow(releaseWorkflowContent)
})

test('validateReleasePublishWorkflow rejects non-atomic or unsafe Publish GitHub Release steps', () => {
  const directCreateWorkflow = `
name: Release
on: push
jobs:
  publish:
    runs-on: ubuntu-latest
    steps:
      - name: Publish GitHub Release
        env:
          GH_TOKEN: \${{ github.token }}
          GITHUB_REPOSITORY: \${{ github.repository }}
          RELEASE_TAG: \${{ needs.verify.outputs.tag }}
          IS_PRERELEASE: \${{ needs.verify.outputs.is_prerelease }}
        run: |
          set -euo pipefail
          gh release create "$RELEASE_TAG" "dist/superagent-macos-arm64-\${RELEASE_TAG}.zip" --repo "$GITHUB_REPOSITORY" --verify-tag --generate-notes
`
  assert.throws(() => validateReleasePublishWorkflow(directCreateWorkflow), /gh release view/)

  const interpolatedRunWorkflow = `
name: Release
on: push
jobs:
  publish:
    runs-on: ubuntu-latest
    steps:
      - name: Publish GitHub Release
        env:
          GH_TOKEN: \${{ github.token }}
          GITHUB_REPOSITORY: \${{ github.repository }}
          RELEASE_TAG: \${{ needs.verify.outputs.tag }}
          IS_PRERELEASE: \${{ needs.verify.outputs.is_prerelease }}
        run: |
          set -euo pipefail
          if ! gh release view "\${{ needs.verify.outputs.tag }}" --repo "$GITHUB_REPOSITORY"; then
            gh release create "$RELEASE_TAG" --draft --verify-tag --generate-notes --prerelease
          fi
          gh release upload "$RELEASE_TAG" "dist/superagent-macos-arm64-\${RELEASE_TAG}.zip" "dist/superagent-web-\${RELEASE_TAG}.tar.gz" "dist/SHA256SUMS.txt" --clobber --repo "$GITHUB_REPOSITORY"
          gh release edit "$RELEASE_TAG" --draft=false --repo "$GITHUB_REPOSITORY"
`
  assert.throws(
    () => validateReleasePublishWorkflow(interpolatedRunWorkflow),
    /must not interpolate \$\{\{/,
  )

  const missingClobberWorkflow = `
name: Release
on: push
jobs:
  publish:
    runs-on: ubuntu-latest
    steps:
      - name: Publish GitHub Release
        env:
          GH_TOKEN: \${{ github.token }}
          GITHUB_REPOSITORY: \${{ github.repository }}
          RELEASE_TAG: \${{ needs.verify.outputs.tag }}
          IS_PRERELEASE: \${{ needs.verify.outputs.is_prerelease }}
        run: |
          set -euo pipefail
          if ! gh release view "$RELEASE_TAG" --repo "$GITHUB_REPOSITORY" >/dev/null 2>&1; then
            gh release create "$RELEASE_TAG" --draft --repo "$GITHUB_REPOSITORY" --title "$RELEASE_TAG" --generate-notes --verify-tag --prerelease
          fi
          gh release upload "$RELEASE_TAG" "dist/superagent-macos-arm64-\${RELEASE_TAG}.zip" "dist/superagent-web-\${RELEASE_TAG}.tar.gz" "dist/SHA256SUMS.txt" --repo "$GITHUB_REPOSITORY"
          gh release edit "$RELEASE_TAG" --draft=false --repo "$GITHUB_REPOSITORY"
`
  assert.throws(() => validateReleasePublishWorkflow(missingClobberWorkflow), /--clobber/)

  const missingDraftFalseWorkflow = `
name: Release
on: push
jobs:
  publish:
    runs-on: ubuntu-latest
    steps:
      - name: Publish GitHub Release
        env:
          GH_TOKEN: \${{ github.token }}
          GITHUB_REPOSITORY: \${{ github.repository }}
          RELEASE_TAG: \${{ needs.verify.outputs.tag }}
          IS_PRERELEASE: \${{ needs.verify.outputs.is_prerelease }}
        run: |
          set -euo pipefail
          if ! gh release view "$RELEASE_TAG" --repo "$GITHUB_REPOSITORY" >/dev/null 2>&1; then
            gh release create "$RELEASE_TAG" --draft --repo "$GITHUB_REPOSITORY" --title "$RELEASE_TAG" --generate-notes --verify-tag --prerelease
          fi
          gh release upload "$RELEASE_TAG" "dist/superagent-macos-arm64-\${RELEASE_TAG}.zip" "dist/superagent-web-\${RELEASE_TAG}.tar.gz" "dist/SHA256SUMS.txt" --clobber --repo "$GITHUB_REPOSITORY"
          gh release edit "$RELEASE_TAG" --repo "$GITHUB_REPOSITORY"
`
  assert.throws(() => validateReleasePublishWorkflow(missingDraftFalseWorkflow), /--draft=false/)
})

interface AuditWorkflowDocument extends WorkflowDocument {
  on?: {
    schedule?: unknown
    workflow_dispatch?: unknown
  }
  permissions?: Record<string, string>
}

function expandWorkflowSteps(
  steps: WorkflowStep[],
  resolveLocalAction: LocalActionResolver,
): WorkflowStep[] {
  const expanded: WorkflowStep[] = []
  for (const step of steps) {
    if (typeof step?.uses === 'string' && step.uses.startsWith('./')) {
      const localAction = resolveLocalAction(step.uses)
      if (localAction) {
        const actionDoc = parseYaml(localAction.content) as CompositeActionDocument | null
        if (actionDoc?.runs?.using === 'composite' && Array.isArray(actionDoc.runs.steps)) {
          expanded.push(...(actionDoc.runs.steps as WorkflowStep[]))
          continue
        }
      }
    }
    expanded.push(step)
  }
  return expanded
}

function validateWorkflowNpmAuditGate(
  workflowPath: string,
  jobName: string,
  workflowContent: string,
  resolveLocalAction: LocalActionResolver = resolveLocalCompositeAction,
): void {
  const workflow = parseYaml(workflowContent) as AuditWorkflowDocument | null
  const job = workflow?.jobs?.[jobName]
  assert.ok(job && typeof job === 'object', `${workflowPath} must define job "${jobName}"`)

  const rawSteps = Array.isArray(job.steps) ? (job.steps as WorkflowStep[]) : []
  const steps = expandWorkflowSteps(rawSteps, resolveLocalAction)
  const installIdx = steps.findIndex(
    (step) => typeof step?.run === 'string' && /(?:^|\s)npm ci(?:\s|$)/.test(step.run),
  )
  assert.ok(
    installIdx >= 0,
    `${workflowPath} job "${jobName}" must run \`npm ci\` (inline or via a local composite action) before auditing dependencies`,
  )

  const auditIdx = steps.findIndex(
    (step) => typeof step?.run === 'string' && /(?:^|\s)npm run audit:deps(?:\s|$)/.test(step.run),
  )
  assert.ok(
    auditIdx >= 0,
    `${workflowPath} job "${jobName}" must invoke \`npm run audit:deps\` to check high/critical production vulnerabilities`,
  )
  assert.ok(
    auditIdx > installIdx,
    `${workflowPath} job "${jobName}" must run \`npm run audit:deps\` after \`npm ci\``,
  )
}

test('dependency-audit workflow schedules npm run audit:deps after npm ci with read-only permissions', () => {
  const pkg = JSON.parse(readFileSync(resolve(ROOT, 'package.json'), 'utf8')) as {
    scripts?: Record<string, string>
  }
  assert.equal(
    pkg.scripts?.['audit:deps'],
    'npm audit --omit=dev --audit-level=high',
    'package.json must define scripts["audit:deps"] as "npm audit --omit=dev --audit-level=high"',
  )

  const auditWorkflowPath = '.github/workflows/dependency-audit.yml'
  const auditContent = readFileSync(resolve(ROOT, auditWorkflowPath), 'utf8')
  const parsed = parseYaml(auditContent) as AuditWorkflowDocument | null
  assert.ok(
    Array.isArray(parsed?.on?.schedule) && parsed.on.schedule.length > 0,
    `${auditWorkflowPath} must configure a schedule trigger`,
  )
  assert.ok(
    parsed?.on && Object.prototype.hasOwnProperty.call(parsed.on, 'workflow_dispatch'),
    `${auditWorkflowPath} must allow manual workflow_dispatch runs`,
  )
  assert.equal(
    parsed?.permissions?.contents,
    'read',
    `${auditWorkflowPath} must declare read-only contents permissions`,
  )

  validateWorkflowNpmAuditGate(auditWorkflowPath, 'npm-audit', auditContent)
})

test('validateWorkflowNpmAuditGate supports local composite actions and rejects missing or misordered audit:deps', () => {
  const compositeWorkflow = `
name: Dependency Audit
on:
  schedule:
    - cron: "0 3 * * *"
  workflow_dispatch:
jobs:
  npm-audit:
    runs-on: ubuntu-latest
    steps:
      - uses: ./.github/actions/setup-node
      - name: Audit production dependencies
        run: npm run audit:deps
`
  const setupNodeCompositeAction = `
name: Set up Node.js
runs:
  using: composite
  steps:
    - name: Install dependencies
      shell: bash
      run: npm ci --ignore-scripts
`
  validateWorkflowNpmAuditGate(
    '.github/workflows/dependency-audit.yml',
    'npm-audit',
    compositeWorkflow,
    (usesRef) =>
      usesRef === './.github/actions/setup-node'
        ? {
            actionPath: '.github/actions/setup-node/action.yml',
            content: setupNodeCompositeAction,
          }
        : null,
  )

  const missingAuditWorkflow = `
name: Dependency Audit
on: workflow_dispatch
jobs:
  npm-audit:
    runs-on: ubuntu-latest
    steps:
      - name: Install dependencies
        run: npm ci
      - name: Test
        run: npm test
`
  assert.throws(
    () =>
      validateWorkflowNpmAuditGate(
        '.github/workflows/dependency-audit.yml',
        'npm-audit',
        missingAuditWorkflow,
      ),
    /must invoke `npm run audit:deps`/,
  )

  const misorderedAuditWorkflow = `
name: Dependency Audit
on: workflow_dispatch
jobs:
  npm-audit:
    runs-on: ubuntu-latest
    steps:
      - name: Audit dependencies
        run: npm run audit:deps
      - name: Install dependencies
        run: npm ci
`
  assert.throws(
    () =>
      validateWorkflowNpmAuditGate(
        '.github/workflows/dependency-audit.yml',
        'npm-audit',
        misorderedAuditWorkflow,
      ),
    /must run `npm run audit:deps` after `npm ci`/,
  )
})
