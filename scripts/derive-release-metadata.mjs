#!/usr/bin/env node
import { appendFileSync, realpathSync } from 'node:fs'
import { resolve } from 'node:path'

const COMMIT_SHA_RE = /^[0-9a-f]{40}$/
const RUN_NUMBER_RE = /^[0-9]+$/
const SEMVER_RE =
  /^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?$/

const MAX_MAJOR = 2146
const MAX_MINOR = 999
const MAX_PATCH = 999

function canonicalPath(filePath) {
  try {
    return realpathSync(filePath)
  } catch {
    return resolve(filePath)
  }
}

export function deriveReleaseMetadata(env = process.env) {
  const eventName = env.EVENT_NAME ?? ''
  const refType = env.REF_TYPE ?? ''
  const rawRefName = env.RAW_REF_NAME ?? ''
  const inputTag = env.INPUT_TAG ?? ''
  const commitSha = env.COMMIT_SHA ?? ''
  const runNumberRaw = env.RUN_NUMBER ?? ''

  if (!COMMIT_SHA_RE.test(commitSha)) {
    throw new Error(`Invalid commit SHA: ${commitSha}`)
  }

  if (!RUN_NUMBER_RE.test(runNumberRaw)) {
    throw new Error(`Invalid run number: ${runNumberRaw}`)
  }

  const runNumber = Number(runNumberRaw)
  if (!Number.isSafeInteger(runNumber)) {
    throw new Error(`Invalid run number: ${runNumberRaw}`)
  }

  let tag
  let shouldPublish
  if (eventName === 'push' && refType === 'tag') {
    tag = rawRefName
    shouldPublish = true
  } else if (eventName === 'workflow_dispatch') {
    tag = inputTag !== '' ? inputTag : `v0.0.0-dryrun.${runNumberRaw}`
    shouldPublish = false
  } else {
    throw new Error(`Unsupported event: ${eventName} (ref_type=${refType})`)
  }

  const match = SEMVER_RE.exec(tag)
  if (!match) {
    throw new Error(`Tag must match strict semver (vMAJOR.MINOR.PATCH[-prerelease]): ${tag}`)
  }

  const major = Number(match[1])
  const minor = Number(match[2])
  const patch = Number(match[3])
  const prerelease = match[4] ?? ''

  if (!Number.isSafeInteger(major) || major > MAX_MAJOR) {
    throw new Error(`MAJOR version out of bounds (must be <= ${MAX_MAJOR}): ${match[1]}`)
  }
  if (!Number.isSafeInteger(minor) || minor > MAX_MINOR) {
    throw new Error(`MINOR version out of bounds (must be <= ${MAX_MINOR}): ${match[2]}`)
  }
  if (!Number.isSafeInteger(patch) || patch > MAX_PATCH) {
    throw new Error(`PATCH version out of bounds (must be <= ${MAX_PATCH}): ${match[3]}`)
  }

  const base = major * 1000000 + minor * 1000 + patch
  const buildName = `${major}.${minor}.${patch}`
  const isPrerelease = prerelease.length > 0
  const effectiveRunNumber = runNumber > 0 ? runNumber : 1

  let buildNumber
  if (base === 0) {
    buildNumber = String(effectiveRunNumber)
  } else if (isPrerelease) {
    buildNumber = `${base}.0.${effectiveRunNumber}`
  } else {
    buildNumber = `${base}.1.0`
  }

  return {
    tag,
    buildName,
    buildNumber,
    commitSha,
    isPrerelease,
    shouldPublish,
  }
}

export function formatGithubOutputs(metadata) {
  return (
    [
      `tag=${metadata.tag}`,
      `build_name=${metadata.buildName}`,
      `build_number=${metadata.buildNumber}`,
      `commit_sha=${metadata.commitSha}`,
      `is_prerelease=${metadata.isPrerelease ? 'true' : 'false'}`,
      `should_publish=${metadata.shouldPublish ? 'true' : 'false'}`,
    ].join('\n') + '\n'
  )
}

export function runCli(env = process.env) {
  const metadata = deriveReleaseMetadata(env)
  if (env.GITHUB_OUTPUT) {
    appendFileSync(env.GITHUB_OUTPUT, formatGithubOutputs(metadata), 'utf8')
  }
  console.log(
    `Validated release metadata: tag=${metadata.tag} build=${metadata.buildName}+${metadata.buildNumber} commit=${metadata.commitSha} prerelease=${metadata.isPrerelease} publish=${metadata.shouldPublish}`,
  )
  return metadata
}

const isDirectExecution =
  typeof process.argv[1] === 'string' &&
  canonicalPath(process.argv[1]) === canonicalPath(import.meta.filename)

if (isDirectExecution) {
  try {
    runCli()
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error)
    console.error(`::error::${message}`)
    process.exit(1)
  }
}
