import { test } from 'node:test'
import assert from 'node:assert/strict'
import { place, type Requirement } from '../../src/hub/engine/placement.ts'
import type { PlacementConfig } from '../../src/config/defaults.ts'
import type { ProfileInfo } from '../../src/protocol/assignment.ts'

const config: PlacementConfig = {
  classes: {
    'coder.high': { needs: ['tools:write', 'network:git'] },
    'reviewer.readonly': { needs: ['tools:readonly'], forbid: ['network'] },
  },
  dataClasses: {
    levels: ['personal', 'company'],
    providers: { personal: ['any'], company: ['private', 'approved_saas'] },
  },
  approvedSaas: ['anthropic'],
}

const coder = (over: Partial<ProfileInfo> = {}): ProfileInfo => ({
  id: 'claude-opus',
  agent: 'claude_code',
  provider: { name: 'anthropic', kind: 'approved_saas' },
  satisfies: ['coder.high'],
  capabilities: ['tools:write', 'network:git'],
  ...over,
})

const req = (over: Partial<Requirement> = {}): Requirement => ({
  capability: 'coder.high',
  dataClass: 'personal',
  ...over,
})

const reasons = (r: ReturnType<typeof place>) =>
  r.ok ? [] : r.rejected.map((x) => [x.profileId, x.reason])

test('picks the profile that satisfies the capability class', () => {
  const r = place(
    req(),
    [coder({ id: 'reader', satisfies: ['reviewer.readonly'] }), coder()],
    config,
  )

  assert.deepEqual(r, { ok: true, profileId: 'claude-opus' })
})

test('company data goes only to a private or approved provider', () => {
  const profiles = [
    coder({ id: 'openrouter', provider: { name: 'openrouter', kind: 'approved_saas' } }),
    coder({ id: 'corp', provider: { name: 'corp-llm', kind: 'private' } }),
  ]

  assert.deepEqual(place(req({ dataClass: 'company' }), profiles, config), {
    ok: true,
    profileId: 'corp',
  })
  assert.deepEqual(place(req(), profiles, config), { ok: true, profileId: 'openrouter' })
  assert.deepEqual(
    reasons(
      place(
        req({ dataClass: 'company' }),
        [coder({ provider: { name: 'groq', kind: 'any' } })],
        config,
      ),
    ),
    [['claude-opus', 'provider_not_allowed']],
  )
})

test('profiles not really fit for the class are passed over', () => {
  const r = place(
    req({ capability: 'reviewer.readonly' }),
    [
      coder({
        id: 'claims-readonly',
        satisfies: ['reviewer.readonly'],
        capabilities: ['tools:readonly', 'network:git'],
      }),
      coder({ id: 'no-capabilities', satisfies: ['reviewer.readonly'], capabilities: undefined }),
      coder({ id: 'coder-only' }),
    ],
    config,
  )

  assert.deepEqual(reasons(r), [
    ['claims-readonly', 'class_not_satisfied'],
    ['no-capabilities', 'class_not_satisfied'],
    ['coder-only', 'class_not_satisfied'],
  ])
})

test('the ticket goes back to the profile it last ran on, ahead of declaration order', () => {
  const profiles = [coder(), coder({ id: 'corp', provider: { name: 'corp', kind: 'private' } })]

  assert.deepEqual(place(req(), profiles, config), { ok: true, profileId: 'claude-opus' })
  assert.deepEqual(place(req({ affinity: 'corp' }), profiles, config), {
    ok: true,
    profileId: 'corp',
  })
  // Affinity is a preference: a profile that may not take the work is not chosen for it.
  assert.deepEqual(
    place(req({ affinity: 'corp', capability: 'reviewer.readonly' }), profiles, config).ok,
    false,
  )
})

test('a resumed session only runs on the profile that started it', () => {
  const profiles = [coder(), coder({ id: 'corp', provider: { name: 'corp', kind: 'private' } })]

  assert.deepEqual(place(req({ pinned: 'corp' }), profiles, config), {
    ok: true,
    profileId: 'corp',
  })
  assert.deepEqual(reasons(place(req({ pinned: 'gone' }), profiles, config)), [
    ['claude-opus', 'pinned_elsewhere'],
    ['corp', 'pinned_elsewhere'],
  ])
})
