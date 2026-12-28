// M6 acceptance (ARCHITECTURE §14), single-node part: `init` writes hub.yaml + workers.yaml, the
// in-process Runner does the work, and Placement picks a local profile the Ticket's data may
// reach. The role layer and the GUI parts of M6 are not built yet.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { existsSync } from 'node:fs'
import { join } from 'node:path'
import {
  agentCalls,
  hubUp,
  machine,
  planAgent,
  sa,
  scriptedClaude,
  ticketIn,
} from '../support/e2e.ts'

test(
  'M6: init sets up a single-node hub that runs a task end to end through the in-process runner',
  { timeout: 60_000 },
  async (t) => {
    const m = machine(t, { claude: scriptedClaude })
    planAgent(m, [{ report: { status: 'ready', summary: 'Wrote hello.py' } }])
    const hub = await hubUp(m)

    assert.ok(existsSync(join(m.dir, 'workers.yaml')))
    assert.ok(existsSync(join(m.dir, 'hub.yaml')))

    const asked = await sa(['ask', 'write hello.py', '--wait', '--timeout', '15'], m.env)
    assert.equal(asked.code, 0, asked.err + hub.log())
    const ticket = ticketIn(asked.out)!
    assert.match(asked.out, /Wrote hello\.py/)
    assert.equal(agentCalls(m).length, 1)
    assert.match((await sa(['tickets'], m.env)).out, new RegExp(`${ticket}\\s+ended`))
  },
)

// CLI requests have no scope, so the CLI Source as a whole is company data here.
const COMPANY_CLI = `
default_class: coder.high
classes:
  coder.high: { needs: [tools:write] }
data_classes:
  levels: [personal, company]
  providers: { personal: [any], company: [private, approved_saas] }
approved_saas: [anthropic]
sources:
  cli: { default: company }
`

test(
  'M6: company work runs only on a profile whose provider may read it',
  { timeout: 60_000 },
  async (t) => {
    const m = machine(t, { claude: scriptedClaude })
    planAgent(m, [{ report: { status: 'ready', summary: 'Done' } }])
    const claude = join(m.root, 'bin', 'claude')
    const coder = (id: string, provider: string) =>
      `  - { id: ${id}, agent: claude_code, provider: ${provider}, satisfies: [coder.high], capabilities: [tools:write], bin: ${claude} }`
    const hub = await hubUp(m, {
      settings: COMPANY_CLI,
      files: {
        'workers.yaml': [
          'workspace: { root: work }',
          'profiles:',
          coder('groq', '{ name: groq, kind: any }'),
          coder('corp', '{ name: corp-llm, kind: private }'),
        ].join('\n'),
      },
    })

    const asked = await sa(['ask', 'fix the build', '--wait', '--timeout', '20'], m.env)

    assert.equal(asked.code, 0, asked.out + asked.err + hub.log())
    assert.match(asked.out, /taken by claude_code \(profile corp\)/)
    assert.equal(agentCalls(m).length, 1)
  },
)

test(
  'M6: a request goes through Router, the coder and reviewer roles, and their workers end to end',
  { timeout: 60_000 },
  async (t) => {
    const m = machine(t, { claude: scriptedClaude })
    planAgent(m, [
      {
        when: 'Check the PR or workspace',
        report: { status: 'ready', verdict: 'approve', summary: 'Looks right' },
      },
      {
        when: 'review approved your work',
        report: { status: 'ready', summary: 'Committed hello.py' },
      },
      { report: { status: 'ready', summary: 'Wrote hello.py' } },
    ])
    const claude = join(m.root, 'bin', 'claude')
    const hub = await hubUp(m, {
      settings: [
        'default_class: coder.high',
        'default_role: coder',
        'classes:',
        '  coder.high: { needs: [tools:write] }',
        '  reviewer.readonly: { needs: [tools:readonly], forbid: [tools:write] }',
        'data_classes:',
        '  levels: [personal]',
        '  providers: { personal: [any] }',
        'review: { role: reviewer, capability: reviewer.readonly, max_rounds: 2 }',
      ].join('\n'),
      hubYaml: 'roles: roles.yaml',
      files: {
        'workers.yaml': [
          'workspace: { root: work }',
          'profiles:',
          `  - { id: claude-opus, agent: claude_code, provider: { name: anthropic, kind: approved_saas }, satisfies: [coder.high], capabilities: [tools:write], bin: ${claude} }`,
          `  - { id: codex-review, agent: claude_code, provider: { name: openai, kind: approved_saas }, satisfies: [reviewer.readonly], capabilities: [tools:readonly], bin: ${claude} }`,
        ].join('\n'),
        'roles.yaml': [
          'roles:',
          '  - name: coder',
          '    prompt: Write and verify the solution.',
          '    model: { provider: { name: anthropic, kind: approved_saas }, modelId: claude-opus-5-5 }',
          '    workers: [claude-opus]',
          '    collaboration: review',
          '  - name: reviewer',
          '    prompt: Check the PR or workspace for regressions.',
          '    model: { provider: { name: openai, kind: approved_saas }, modelId: gpt-5.5 }',
          '    workers: [codex-review]',
          '    collaboration: solo',
        ].join('\n'),
      },
    })

    const asked = await sa(['ask', 'write hello.py', '--wait', '--timeout', '30'], m.env)

    assert.equal(asked.code, 0, asked.out + asked.err + hub.log())
    assert.match(asked.out, /Committed hello\.py[\s\S]*\bended\b/)
    const ticket = ticketIn(asked.out)!
    const trace = (await sa(['trace', ticket], m.env)).out
    for (const kind of [
      'role.dispatched',
      'role.spawned',
      'review.requested',
      'review.verdict',
      'role.reported',
    ]) {
      assert.match(trace, new RegExp(kind.replace('.', '\\.')), trace)
    }
    assert.equal(agentCalls(m).length, 3)
  },
)
