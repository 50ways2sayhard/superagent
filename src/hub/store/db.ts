// SQLite store. Only the Engine (hub.ts) writes domain tables.
import { randomUUID } from 'node:crypto'
import { chmodSync, existsSync, mkdirSync } from 'node:fs'
import { dirname } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { extractConversationFtsFields } from '../../protocol/text.ts'

export type Db = DatabaseSync

export interface OpenStoreOptions {
  readOnly?: boolean
}

const SCHEMA = `
CREATE TABLE IF NOT EXISTS trigger (
  id TEXT PRIMARY KEY,
  thread_id TEXT NOT NULL,
  data TEXT NOT NULL,
  disposition TEXT NOT NULL,
  reason TEXT,
  received_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS trigger_thread_received ON trigger (thread_id, received_at);
CREATE INDEX IF NOT EXISTS trigger_disposition ON trigger (disposition, received_at);
CREATE TABLE IF NOT EXISTS journal (
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  at INTEGER NOT NULL,
  kind TEXT NOT NULL,
  trigger_id TEXT,
  ticket_id TEXT,
  assignment_id TEXT,
  ref TEXT,
  data TEXT NOT NULL DEFAULT '{}'
);
CREATE INDEX IF NOT EXISTS journal_trigger ON journal (trigger_id);
CREATE INDEX IF NOT EXISTS journal_ticket ON journal (ticket_id);
CREATE INDEX IF NOT EXISTS journal_ticket_at ON journal (ticket_id, at);
CREATE INDEX IF NOT EXISTS journal_assignment ON journal (assignment_id);
CREATE INDEX IF NOT EXISTS journal_kind ON journal (kind, seq);
CREATE INDEX IF NOT EXISTS journal_plan ON journal (json_extract(data, '$.planId'), seq);
CREATE INDEX IF NOT EXISTS journal_assignment_started_assignee ON journal (kind, ticket_id, seq) WHERE kind = 'assignment.started' AND ticket_id IS NOT NULL AND json_extract(data, '$.assignee') IS NOT NULL;
CREATE TABLE IF NOT EXISTS decision (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  trigger_id TEXT NOT NULL,
  thread_id TEXT NOT NULL,
  strength TEXT NOT NULL,
  basis TEXT NOT NULL,
  decision TEXT NOT NULL,
  note TEXT,
  ticket_id TEXT,
  policy_version TEXT NOT NULL,
  candidate TEXT NOT NULL,
  at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS decision_trigger ON decision (trigger_id, id);
CREATE INDEX IF NOT EXISTS decision_ticket ON decision (ticket_id, id);
CREATE TABLE IF NOT EXISTS ticket (
  id TEXT PRIMARY KEY,
  short_name TEXT NOT NULL,
  mandate TEXT NOT NULL,
  channel TEXT NOT NULL,
  follows TEXT NOT NULL DEFAULT '[]',
  ended TEXT,
  archived TEXT,
  phase TEXT,
  placement TEXT,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS ticket_created_id ON ticket (created_at, id);
CREATE TABLE IF NOT EXISTS subscription (
  ticket_id TEXT NOT NULL,
  thread_id TEXT NOT NULL,
  PRIMARY KEY (ticket_id, thread_id)
);
CREATE INDEX IF NOT EXISTS subscription_thread ON subscription (thread_id, ticket_id);
CREATE TABLE IF NOT EXISTS assignment (
  id TEXT PRIMARY KEY,
  ticket_id TEXT NOT NULL,
  status TEXT NOT NULL,
  role TEXT NOT NULL DEFAULT 'work',
  prompt TEXT NOT NULL,
  context TEXT NOT NULL DEFAULT '[]',
  session_ref TEXT,
  accepted INTEGER NOT NULL DEFAULT 0,
  attempt INTEGER NOT NULL DEFAULT 1,
  failure TEXT,
  ended_reason TEXT,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS assignment_ticket_latest ON assignment (ticket_id DESC, created_at ASC);
CREATE INDEX IF NOT EXISTS assignment_ticket_created ON assignment (ticket_id, created_at);
CREATE INDEX IF NOT EXISTS assignment_ticket_status ON assignment (ticket_id, status);
CREATE INDEX IF NOT EXISTS assignment_status_created ON assignment (status, created_at);
CREATE INDEX IF NOT EXISTS assignment_session_ref ON assignment (session_ref) WHERE session_ref IS NOT NULL;
CREATE TABLE IF NOT EXISTS checkpoint (
  id TEXT PRIMARY KEY,
  ticket_id TEXT NOT NULL,
  assignment_id TEXT,
  ref TEXT NOT NULL,
  commit_sha TEXT NOT NULL,
  tree_sha TEXT NOT NULL,
  workspace_dir TEXT NOT NULL,
  kind TEXT NOT NULL DEFAULT 'turn',
  files_changed INTEGER,
  changed_file_count INTEGER,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS checkpoint_ticket_created ON checkpoint (ticket_id, created_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS checkpoint_assignment ON checkpoint (assignment_id);
CREATE TABLE IF NOT EXISTS report (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  ticket_id TEXT NOT NULL,
  assignment_id TEXT NOT NULL,
  status TEXT NOT NULL,
  data TEXT NOT NULL,
  at INTEGER NOT NULL,
  origin TEXT
);
CREATE INDEX IF NOT EXISTS report_assignment ON report (assignment_id, id);
CREATE INDEX IF NOT EXISTS report_ticket ON report (ticket_id, id);
CREATE INDEX IF NOT EXISTS report_status_at ON report (status, at, id);
CREATE TABLE IF NOT EXISTS input (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  ticket_id TEXT NOT NULL,
  trigger_id TEXT,
  item TEXT NOT NULL,
  assignment_id TEXT,
  role_claimed_at INTEGER
);
CREATE INDEX IF NOT EXISTS input_ticket ON input (ticket_id, id);
CREATE INDEX IF NOT EXISTS input_trigger ON input (trigger_id);
CREATE TABLE IF NOT EXISTS user (
  login TEXT PRIMARY KEY,
  token_hash TEXT NOT NULL UNIQUE,
  admin INTEGER NOT NULL DEFAULT 0,
  scope TEXT NOT NULL DEFAULT 'full',
  created_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS hub_state (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS feedback (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  trigger_id TEXT NOT NULL,
  ticket_id TEXT,
  label TEXT NOT NULL,
  by_login TEXT NOT NULL,
  note TEXT,
  at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS feedback_trigger ON feedback (trigger_id);
CREATE TABLE IF NOT EXISTS decision_log (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  kind TEXT NOT NULL,
  topic TEXT NOT NULL,
  quote TEXT NOT NULL,
  by_login TEXT NOT NULL,
  scope TEXT,
  ticket_id TEXT,
  created_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS assignment_depth (
  assignment_id TEXT PRIMARY KEY,
  depth INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS cron_job (
  job TEXT PRIMARY KEY,
  since INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS cli_message (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  thread TEXT NOT NULL,
  body TEXT NOT NULL,
  at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS cli_message_thread ON cli_message (thread, id);
CREATE TABLE IF NOT EXISTS conversation (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  body TEXT NOT NULL,
  at INTEGER NOT NULL,
  target_to TEXT NOT NULL DEFAULT 'main',
  speaker TEXT,
  ticket_id TEXT,
  trigger_id TEXT
);
CREATE VIRTUAL TABLE IF NOT EXISTS conversation_fts USING fts5(
  content,
  author,
  scope,
  tokenize='unicode61'
);
-- Live steps of a running Assignment (interim text, tool calls). Progress display for clients,
-- kept out of the journal because it carries message text.
CREATE TABLE IF NOT EXISTS activity (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  ticket_id TEXT NOT NULL,
  assignment_id TEXT NOT NULL,
  kind TEXT NOT NULL,
  text TEXT NOT NULL,
  meta TEXT,
  at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS activity_ticket ON activity (ticket_id, id);
CREATE INDEX IF NOT EXISTS activity_assignment ON activity (assignment_id, id);
CREATE TABLE IF NOT EXISTS ticket_todo (
  id TEXT PRIMARY KEY,
  ticket_id TEXT NOT NULL,
  content TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'pending',
  source TEXT NOT NULL DEFAULT 'user',
  active_form TEXT,
  user_checked INTEGER NOT NULL DEFAULT 0,
  sort_order INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS ticket_todo_ticket ON ticket_todo (ticket_id, sort_order, created_at, id);
CREATE TABLE IF NOT EXISTS effect (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  kind TEXT NOT NULL,
  payload TEXT NOT NULL,
  attempts INTEGER NOT NULL DEFAULT 0,
  next_at INTEGER NOT NULL,
  done INTEGER NOT NULL DEFAULT 0,
  priority INTEGER NOT NULL DEFAULT 10,
  claim_id TEXT,
  claim_lease_until INTEGER,
  last_error TEXT
);
CREATE TABLE IF NOT EXISTS outbox (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  ticket_id TEXT,
  address TEXT NOT NULL,
  body TEXT NOT NULL,
  attempts INTEGER NOT NULL DEFAULT 0,
  next_at INTEGER NOT NULL,
  sent INTEGER NOT NULL DEFAULT 0,
  last_error TEXT
);
CREATE INDEX IF NOT EXISTS outbox_due ON outbox (sent, next_at, id);
CREATE INDEX IF NOT EXISTS outbox_ticket_sent ON outbox (ticket_id, sent, id);
CREATE TABLE IF NOT EXISTS ticket_dep (
  ticket_id TEXT NOT NULL,
  depends_on TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (ticket_id, depends_on)
);
CREATE INDEX IF NOT EXISTS ticket_dep_on ON ticket_dep (depends_on);
-- Plan Mode: materialized status codes:
-- 0:drafting 1:pending_review 2:executing 3:needs_attention 4:completed 5:cancelled 6:archived
CREATE TABLE IF NOT EXISTS plan (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  slug TEXT NOT NULL UNIQUE,
  title TEXT NOT NULL,
  summary TEXT NOT NULL DEFAULT '',
  body_markdown TEXT NOT NULL DEFAULT '',
  status INTEGER NOT NULL DEFAULT 0,
  project_id TEXT,
  project_name TEXT,
  author_role TEXT,
  orchestrator_role_id TEXT,
  orchestrator_role TEXT,
  session_id TEXT,
  pending_reapproval_reason TEXT,
  planning_ticket_id TEXT,
  initiator TEXT NOT NULL,
  version INTEGER NOT NULL DEFAULT 1,
  sync_to_project_file INTEGER NOT NULL DEFAULT 0,
  completion_summary TEXT,
  completed_at INTEGER,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  archived_at INTEGER
);
CREATE INDEX IF NOT EXISTS plan_project ON plan (project_name);
CREATE INDEX IF NOT EXISTS plan_status ON plan (status);
CREATE TABLE IF NOT EXISTS plan_activity (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  plan_id INTEGER NOT NULL REFERENCES plan(id) ON DELETE CASCADE,
  turn_id TEXT NOT NULL,
  kind TEXT NOT NULL,
  text TEXT NOT NULL,
  at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS plan_activity_plan ON plan_activity (plan_id, id);
CREATE TABLE IF NOT EXISTS plan_step (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  plan_id INTEGER NOT NULL REFERENCES plan(id) ON DELETE CASCADE,
  step_key TEXT NOT NULL,
  sort_order INTEGER NOT NULL,
  title TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  role TEXT,
  ticket_id TEXT,
  UNIQUE (plan_id, step_key)
);
CREATE INDEX IF NOT EXISTS plan_step_plan ON plan_step (plan_id, sort_order);
CREATE INDEX IF NOT EXISTS plan_step_ticket ON plan_step (ticket_id);
CREATE TABLE IF NOT EXISTS plan_step_dep (
  step_id INTEGER NOT NULL REFERENCES plan_step(id) ON DELETE CASCADE,
  depends_on_step_id INTEGER NOT NULL REFERENCES plan_step(id) ON DELETE CASCADE,
  PRIMARY KEY (step_id, depends_on_step_id)
);
CREATE INDEX IF NOT EXISTS plan_step_dep_on ON plan_step_dep (depends_on_step_id);
CREATE TABLE IF NOT EXISTS plan_artifact (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  plan_id INTEGER NOT NULL REFERENCES plan(id) ON DELETE CASCADE,
  key TEXT NOT NULL,
  kind TEXT NOT NULL,
  title TEXT NOT NULL,
  body TEXT,
  pr TEXT,
  file_path TEXT,
  links_json TEXT NOT NULL DEFAULT '[]',
  source_ticket_id TEXT,
  source_report_id INTEGER,
  role TEXT,
  meta_json TEXT,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  UNIQUE (plan_id, key)
);
CREATE INDEX IF NOT EXISTS plan_artifact_plan ON plan_artifact (plan_id, updated_at DESC);
CREATE TABLE IF NOT EXISTS control_proposal (
  id TEXT PRIMARY KEY,
  trigger_id TEXT NOT NULL,
  actor TEXT NOT NULL,
  client_session_id TEXT,
  domain TEXT NOT NULL,
  action TEXT NOT NULL,
  risk_level TEXT NOT NULL,
  summary TEXT NOT NULL,
  diff_json TEXT NOT NULL DEFAULT '{}',
  payload_json TEXT NOT NULL DEFAULT '{}',
  base_hash TEXT,
  status TEXT NOT NULL,
  result_json TEXT,
  created_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL,
  resolved_at INTEGER,
  resolved_by TEXT
);
CREATE INDEX IF NOT EXISTS control_proposal_status ON control_proposal (status, expires_at);
CREATE INDEX IF NOT EXISTS control_proposal_trigger ON control_proposal (trigger_id);
CREATE TABLE IF NOT EXISTS user_question (
  id TEXT PRIMARY KEY,
  caller_kind TEXT NOT NULL,
  role TEXT,
  ticket_id TEXT,
  plan_id INTEGER,
  trigger_id TEXT,
  thread_id TEXT,
  channel_to TEXT NOT NULL DEFAULT 'main',
  initiator TEXT NOT NULL,
  title TEXT,
  context_markdown TEXT,
  related_ticket_ids_json TEXT,
  questions_json TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'pending',
  answers_json TEXT,
  answered_by TEXT,
  answered_at INTEGER,
  created_at INTEGER NOT NULL,
  target_kind TEXT NOT NULL DEFAULT 'human',
  decline_reason TEXT,
  why_blocked TEXT
);
CREATE INDEX IF NOT EXISTS user_question_status ON user_question (status, created_at);
CREATE INDEX IF NOT EXISTS user_question_ticket ON user_question (ticket_id, status);
CREATE INDEX IF NOT EXISTS user_question_plan ON user_question (plan_id, status);
CREATE TABLE IF NOT EXISTS memory (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  horizon TEXT NOT NULL,
  scope_kind TEXT NOT NULL,
  scope_id TEXT NOT NULL DEFAULT '',
  trust TEXT NOT NULL,
  key TEXT NOT NULL,
  abstract TEXT NOT NULL,
  content TEXT,
  status TEXT NOT NULL DEFAULT 'active',
  source_kind TEXT NOT NULL,
  source_ref TEXT,
  promoted_to_id INTEGER,
  promotion_proposal_json TEXT,
  promotion_dismissed_at INTEGER,
  created_by TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  expires_at INTEGER
);
CREATE INDEX IF NOT EXISTS memory_scope_status ON memory (scope_kind, scope_id, status);
CREATE INDEX IF NOT EXISTS memory_key_status ON memory (key, status);
CREATE TABLE IF NOT EXISTS attention_snooze (
  target_kind INTEGER NOT NULL, -- 0: ticket, 1: plan, 2: question
  target_id TEXT NOT NULL,
  snoozed_until INTEGER NOT NULL,
  snoozed_by TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (target_kind, target_id)
);
CREATE INDEX IF NOT EXISTS idx_attention_snooze_until ON attention_snooze(snoozed_until);
CREATE TABLE IF NOT EXISTS session_notice (
  id TEXT PRIMARY KEY,
  target_kind TEXT NOT NULL, -- 'main' | 'plan' | 'ticket'
  target_id TEXT NOT NULL DEFAULT '',
  source_kind TEXT NOT NULL,
  source_ref TEXT,
  sender TEXT NOT NULL,
  topic TEXT NOT NULL,
  title TEXT NOT NULL,
  body TEXT NOT NULL,
  meta_json TEXT NOT NULL DEFAULT '{}',
  dedupe_key TEXT,
  depth INTEGER NOT NULL DEFAULT 0,
  status TEXT NOT NULL DEFAULT 'pending', -- pending | delivered | handled | ignored | escalated | failed
  resolution_note TEXT,
  created_at INTEGER NOT NULL,
  settled_at INTEGER
);
CREATE INDEX IF NOT EXISTS session_notice_target ON session_notice (target_kind, target_id, status, created_at);
CREATE INDEX IF NOT EXISTS session_notice_dedupe ON session_notice (target_kind, target_id, dedupe_key);
CREATE TABLE IF NOT EXISTS external_watch (
  id TEXT PRIMARY KEY,
  owner_kind TEXT NOT NULL, -- 'plan' | 'ticket' | 'user'
  owner_id TEXT NOT NULL,
  target_kind TEXT NOT NULL, -- 'main' | 'plan' | 'ticket'
  target_id TEXT NOT NULL DEFAULT '',
  integration_id TEXT NOT NULL,
  mode TEXT NOT NULL, -- 'mcp_poll' | 'webhook'
  label TEXT NOT NULL,
  spec_json TEXT NOT NULL,
  trigger_mode TEXT NOT NULL DEFAULT 'once', -- 'once' | 'continuous'
  status TEXT NOT NULL DEFAULT 'active', -- 'active' | 'triggered' | 'cancelled'
  interval_sec INTEGER NOT NULL DEFAULT 60,
  next_poll_at INTEGER,
  last_poll_at INTEGER,
  last_value_hash TEXT,
  last_error TEXT,
  created_by TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  triggered_at INTEGER
);
CREATE INDEX IF NOT EXISTS external_watch_status ON external_watch (status, mode, next_poll_at);
CREATE INDEX IF NOT EXISTS external_watch_owner ON external_watch (owner_kind, owner_id, status);
CREATE TABLE IF NOT EXISTS scheduled_wakeup (
  id TEXT PRIMARY KEY,
  owner_kind TEXT NOT NULL, -- 'plan' | 'ticket'
  owner_id TEXT NOT NULL,
  wake_key TEXT NOT NULL,
  about TEXT NOT NULL,
  wake_at INTEGER NOT NULL,
  status TEXT NOT NULL DEFAULT 'pending', -- 'pending' | 'fired' | 'cancelled'
  auto_chain_count INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL,
  fired_at INTEGER
);
CREATE INDEX IF NOT EXISTS scheduled_wakeup_due ON scheduled_wakeup (status, wake_at);
CREATE INDEX IF NOT EXISTS scheduled_wakeup_owner ON scheduled_wakeup (owner_kind, owner_id, status);
CREATE TABLE IF NOT EXISTS session_delivery_baseline (
  session_key TEXT NOT NULL,
  entry_key TEXT NOT NULL,
  fingerprint TEXT NOT NULL,
  updated_at INTEGER NOT NULL,
  PRIMARY KEY (session_key, entry_key)
);
CREATE INDEX IF NOT EXISTS session_delivery_baseline_session ON session_delivery_baseline (session_key);
CREATE TABLE IF NOT EXISTS plan_hook (
  plan_id INTEGER NOT NULL REFERENCES plan(id) ON DELETE CASCADE,
  id TEXT NOT NULL,
  kind TEXT NOT NULL, -- 'override' | 'custom'
  base_hook_id TEXT,
  name TEXT,
  enabled INTEGER,
  on_events_json TEXT,
  priority INTEGER,
  command TEXT,
  cwd TEXT,
  timeout_ms INTEGER,
  visibility TEXT,
  vars_json TEXT,
  source TEXT NOT NULL DEFAULT 'user', -- 'user' | 'agent'
  approved INTEGER NOT NULL DEFAULT 1,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  PRIMARY KEY (plan_id, id)
);
CREATE TABLE IF NOT EXISTS plan_target (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  plan_id INTEGER NOT NULL REFERENCES plan(id) ON DELETE CASCADE,
  target_key TEXT NOT NULL,
  path TEXT NOT NULL,
  kind TEXT NOT NULL DEFAULT 'workspace', -- 'workspace' | 'temp' | 'output'
  note TEXT,
  baseline_json TEXT,
  created_by TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  UNIQUE (plan_id, target_key)
);
CREATE INDEX IF NOT EXISTS plan_target_plan ON plan_target (plan_id, id);
CREATE TABLE IF NOT EXISTS plan_hook_context (
  plan_id INTEGER PRIMARY KEY REFERENCES plan(id) ON DELETE CASCADE,
  vars_json TEXT NOT NULL DEFAULT '{}',
  updated_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS hook_run (
  id TEXT PRIMARY KEY,
  hook_id TEXT NOT NULL,
  hook_name TEXT NOT NULL,
  source_scope TEXT NOT NULL, -- 'global' | 'project' | 'plan'
  event TEXT NOT NULL,
  entity_type TEXT NOT NULL DEFAULT 'plan',
  entity_id TEXT NOT NULL,
  plan_id INTEGER REFERENCES plan(id) ON DELETE SET NULL,
  plan_slug TEXT,
  project_id TEXT,
  project_name TEXT,
  command TEXT NOT NULL,
  cwd TEXT NOT NULL,
  timeout_ms INTEGER NOT NULL,
  visibility TEXT NOT NULL DEFAULT 'summary',
  status TEXT NOT NULL, -- 'pending' | 'running' | 'succeeded' | 'failed' | 'timed_out' | 'skipped'
  exit_code INTEGER,
  duration_ms INTEGER,
  summary TEXT,
  error TEXT,
  log_path TEXT,
  context_path TEXT,
  context_json TEXT,
  artifacts_json TEXT,
  triggered_by TEXT NOT NULL,
  retry_of_run_id TEXT,
  created_at INTEGER NOT NULL,
  started_at INTEGER,
  finished_at INTEGER
);
CREATE INDEX IF NOT EXISTS hook_run_created_id ON hook_run (created_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS hook_run_plan_created_id ON hook_run (plan_id, created_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS hook_run_hook_created_id ON hook_run (hook_id, created_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS hook_run_project_created_id ON hook_run (project_id, created_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS hook_run_status_created_id ON hook_run (status, created_at DESC, id DESC);
`

function tightenDbFilePermissions(path: string): void {
  if (!path || path === ':memory:') return
  for (const candidate of [path, `${path}-wal`, `${path}-shm`]) {
    if (!existsSync(candidate)) continue
    try {
      chmodSync(candidate, 0o600)
    } catch {
      // Best-effort permission hardening (ignore on filesystems without POSIX modes).
    }
  }
}

export function openStore(path: string, opts?: OpenStoreOptions): Db {
  if (opts?.readOnly) {
    const db = new DatabaseSync(path, { readOnly: true })
    db.exec('PRAGMA query_only = ON;')
    return db
  }
  if (path !== ':memory:') {
    mkdirSync(dirname(path), { recursive: true, mode: 0o700 })
  }
  const db = new DatabaseSync(path)
  db.exec('PRAGMA journal_mode = WAL; PRAGMA foreign_keys = ON;')
  db.exec(SCHEMA)
  const missingFts = db
    .prepare(
      'SELECT c.id, c.body FROM conversation c WHERE NOT EXISTS (SELECT 1 FROM conversation_fts f WHERE f.rowid = c.id)',
    )
    .all() as { id: number; body: string }[]
  if (missingFts.length > 0) {
    const insFts = db.prepare(
      'INSERT INTO conversation_fts (rowid, content, author, scope) VALUES (?, ?, ?, ?)',
    )
    for (const row of missingFts) {
      const f = extractConversationFtsFields(row.body)
      insFts.run(row.id, f.content, f.author, f.scope)
    }
  }
  const userCols = db.prepare('PRAGMA table_info(user)').all() as { name: string }[]
  if (!userCols.some((c) => c.name === 'scope')) {
    db.exec("ALTER TABLE user ADD COLUMN scope TEXT NOT NULL DEFAULT 'full'")
  }
  const cols = db.prepare('PRAGMA table_info(ticket)').all() as { name: string }[]
  if (!cols.some((c) => c.name === 'archived')) {
    db.exec('ALTER TABLE ticket ADD COLUMN archived TEXT')
  }
  if (!cols.some((c) => c.name === 'plan_id')) {
    db.exec('ALTER TABLE ticket ADD COLUMN plan_id INTEGER REFERENCES plan(id)')
  }
  if (!cols.some((c) => c.name === 'plan_step_id')) {
    db.exec('ALTER TABLE ticket ADD COLUMN plan_step_id INTEGER REFERENCES plan_step(id)')
  }
  const planCols = db.prepare('PRAGMA table_info(plan)').all() as { name: string }[]
  if (!planCols.some((c) => c.name === 'project_id')) {
    db.exec('ALTER TABLE plan ADD COLUMN project_id TEXT')
  }
  if (!planCols.some((c) => c.name === 'completion_summary')) {
    db.exec('ALTER TABLE plan ADD COLUMN completion_summary TEXT')
  }
  if (!planCols.some((c) => c.name === 'completed_at')) {
    db.exec('ALTER TABLE plan ADD COLUMN completed_at INTEGER')
  }
  if (!planCols.some((c) => c.name === 'orchestrator_role_id')) {
    db.exec('ALTER TABLE plan ADD COLUMN orchestrator_role_id TEXT')
  }
  if (!planCols.some((c) => c.name === 'orchestrator_role')) {
    db.exec('ALTER TABLE plan ADD COLUMN orchestrator_role TEXT')
  }
  if (!planCols.some((c) => c.name === 'session_id')) {
    db.exec('ALTER TABLE plan ADD COLUMN session_id TEXT')
  }
  if (!planCols.some((c) => c.name === 'pending_reapproval_reason')) {
    db.exec('ALTER TABLE plan ADD COLUMN pending_reapproval_reason TEXT')
  }
  const questionCols = db.prepare('PRAGMA table_info(user_question)').all() as { name: string }[]
  if (!questionCols.some((c) => c.name === 'target_kind')) {
    db.exec("ALTER TABLE user_question ADD COLUMN target_kind TEXT NOT NULL DEFAULT 'human'")
  }
  if (!questionCols.some((c) => c.name === 'decline_reason')) {
    db.exec('ALTER TABLE user_question ADD COLUMN decline_reason TEXT')
  }
  if (!questionCols.some((c) => c.name === 'why_blocked')) {
    db.exec('ALTER TABLE user_question ADD COLUMN why_blocked TEXT')
  }
  if (!questionCols.some((c) => c.name === 'context_markdown')) {
    db.exec('ALTER TABLE user_question ADD COLUMN context_markdown TEXT')
  }
  if (!questionCols.some((c) => c.name === 'related_ticket_ids_json')) {
    db.exec('ALTER TABLE user_question ADD COLUMN related_ticket_ids_json TEXT')
  }
  const reportCols = db.prepare('PRAGMA table_info(report)').all() as { name: string }[]
  if (!reportCols.some((c) => c.name === 'origin')) {
    db.exec('ALTER TABLE report ADD COLUMN origin TEXT')
  }
  const inputCols = db.prepare('PRAGMA table_info(input)').all() as { name: string }[]
  if (!inputCols.some((c) => c.name === 'role_claimed_at')) {
    db.exec('ALTER TABLE input ADD COLUMN role_claimed_at INTEGER')
  }
  const decisionCols = db.prepare('PRAGMA table_info(decision)').all() as { name: string }[]
  if (decisionCols.some((c) => c.name === 'candidate')) {
    db.exec(
      "CREATE INDEX IF NOT EXISTS decision_actor_text_ticket ON decision (json_extract(candidate, '$.actor'), json_extract(candidate, '$.text'), id DESC) WHERE ticket_id IS NOT NULL",
    )
  }
  if (inputCols.some((c) => c.name === 'item')) {
    db.exec(
      "CREATE INDEX IF NOT EXISTS input_author_text_ticket ON input (json_extract(item, '$.author'), json_extract(item, '$.text'), id DESC)",
    )
  }
  const artifactCols = db.prepare('PRAGMA table_info(plan_artifact)').all() as { name: string }[]
  if (artifactCols.length > 0 && !artifactCols.some((c) => c.name === 'meta_json')) {
    db.exec('ALTER TABLE plan_artifact ADD COLUMN meta_json TEXT')
  }
  const activityCols = db.prepare('PRAGMA table_info(activity)').all() as { name: string }[]
  if (!activityCols.some((c) => c.name === 'meta')) {
    db.exec('ALTER TABLE activity ADD COLUMN meta TEXT')
  }
  const checkpointCols = db.prepare('PRAGMA table_info(checkpoint)').all() as { name: string }[]
  if (!checkpointCols.some((c) => c.name === 'changed_file_count')) {
    db.exec('ALTER TABLE checkpoint ADD COLUMN changed_file_count INTEGER')
  }
  const effectCols = db.prepare('PRAGMA table_info(effect)').all() as { name: string }[]
  if (!effectCols.some((c) => c.name === 'priority')) {
    db.exec('ALTER TABLE effect ADD COLUMN priority INTEGER NOT NULL DEFAULT 10')
  }
  const memoryCols = db.prepare('PRAGMA table_info(memory)').all() as { name: string }[]
  if (!memoryCols.some((c) => c.name === 'promotion_dismissed_at')) {
    db.exec('ALTER TABLE memory ADD COLUMN promotion_dismissed_at INTEGER')
  }
  if (!effectCols.some((c) => c.name === 'claim_id')) {
    db.exec('ALTER TABLE effect ADD COLUMN claim_id TEXT')
  }
  if (!effectCols.some((c) => c.name === 'claim_lease_until')) {
    db.exec('ALTER TABLE effect ADD COLUMN claim_lease_until INTEGER')
  }
  db.exec('CREATE INDEX IF NOT EXISTS effect_due ON effect (done, next_at, priority, id)')
  db.exec('CREATE INDEX IF NOT EXISTS activity_assignment ON activity (assignment_id, id)')
  const missingSessionPlans = db
    .prepare("SELECT id FROM plan WHERE session_id IS NULL OR trim(session_id) = ''")
    .all() as { id: number }[]
  if (missingSessionPlans.length > 0) {
    const backfillStmt = db.prepare('UPDATE plan SET session_id = ? WHERE id = ?')
    for (const row of missingSessionPlans) {
      backfillStmt.run(`plan_sess_${row.id}_${randomUUID().slice(0, 8)}`, row.id)
    }
  }
  db.exec('CREATE UNIQUE INDEX IF NOT EXISTS plan_session_id ON plan (session_id)')
  db.exec('CREATE INDEX IF NOT EXISTS plan_project_id ON plan (project_id)')
  db.exec('CREATE INDEX IF NOT EXISTS ticket_plan ON ticket (plan_id)')
  db.exec(
    'CREATE INDEX IF NOT EXISTS ticket_unarchived_created_id ON ticket (created_at, id) WHERE archived IS NULL',
  )
  db.exec(
    'CREATE INDEX IF NOT EXISTS ticket_ended_unarchived ON ticket (id, created_at) WHERE ended IS NOT NULL AND archived IS NULL',
  )
  db.exec(
    'CREATE INDEX IF NOT EXISTS ticket_live ON ticket (created_at, id) WHERE ended IS NULL AND archived IS NULL',
  )
  const conversationIndexColAssignments = (bodyExpr: string) => `
    target_to = COALESCE(NULLIF(trim(json_extract(${bodyExpr}, '$.to')), ''), 'main'),
    speaker = NULLIF(json_extract(${bodyExpr}, '$.speaker'), ''),
    ticket_id = NULLIF(json_extract(${bodyExpr}, '$.ticketId'), ''),
    trigger_id = NULLIF(json_extract(${bodyExpr}, '$.triggerId'), '')`
  const convCols = db.prepare('PRAGMA table_info(conversation)').all() as { name: string }[]
  const missingConvCols = [
    !convCols.some((c) => c.name === 'target_to')
      ? "ALTER TABLE conversation ADD COLUMN target_to TEXT NOT NULL DEFAULT 'main'"
      : null,
    !convCols.some((c) => c.name === 'speaker')
      ? 'ALTER TABLE conversation ADD COLUMN speaker TEXT'
      : null,
    !convCols.some((c) => c.name === 'ticket_id')
      ? 'ALTER TABLE conversation ADD COLUMN ticket_id TEXT'
      : null,
    !convCols.some((c) => c.name === 'trigger_id')
      ? 'ALTER TABLE conversation ADD COLUMN trigger_id TEXT'
      : null,
  ].filter((stmt): stmt is string => stmt !== null)
  if (missingConvCols.length > 0) {
    tx(db, () => {
      for (const stmt of missingConvCols) {
        db.exec(stmt)
      }
      db.exec(`
        UPDATE conversation
           SET ${conversationIndexColAssignments('body')}
         WHERE json_valid(body)
      `)
    })
  }
  db.exec('DROP INDEX IF EXISTS conversation_to')
  db.exec('DROP INDEX IF EXISTS conversation_trigger')
  db.exec('CREATE INDEX IF NOT EXISTS conversation_by_to ON conversation (target_to, id)')
  db.exec(
    'CREATE INDEX IF NOT EXISTS conversation_by_speaker_ticket ON conversation (speaker, ticket_id, id)',
  )
  db.exec(
    'CREATE INDEX IF NOT EXISTS conversation_by_trigger_speaker ON conversation (trigger_id, speaker, id)',
  )
  db.exec('DROP INDEX IF EXISTS hook_run_plan')
  db.exec('DROP INDEX IF EXISTS hook_run_hook')
  db.exec('DROP INDEX IF EXISTS hook_run_created')
  db.exec('CREATE INDEX IF NOT EXISTS hook_run_created_id ON hook_run (created_at DESC, id DESC)')
  db.exec(
    'CREATE INDEX IF NOT EXISTS hook_run_plan_created_id ON hook_run (plan_id, created_at DESC, id DESC)',
  )
  db.exec(
    'CREATE INDEX IF NOT EXISTS hook_run_hook_created_id ON hook_run (hook_id, created_at DESC, id DESC)',
  )
  db.exec(
    'CREATE INDEX IF NOT EXISTS hook_run_project_created_id ON hook_run (project_id, created_at DESC, id DESC)',
  )
  db.exec(
    'CREATE INDEX IF NOT EXISTS hook_run_status_created_id ON hook_run (status, created_at DESC, id DESC)',
  )
  db.exec(`
    CREATE TRIGGER IF NOT EXISTS conversation_sync_index_cols_after_insert
    AFTER INSERT ON conversation
    WHEN NEW.speaker IS NULL AND json_valid(NEW.body) AND (
      NULLIF(trim(json_extract(NEW.body, '$.to')), '') IS NOT NULL
      OR NULLIF(json_extract(NEW.body, '$.speaker'), '') IS NOT NULL
      OR NULLIF(json_extract(NEW.body, '$.ticketId'), '') IS NOT NULL
      OR NULLIF(json_extract(NEW.body, '$.triggerId'), '') IS NOT NULL
    )
    BEGIN
      UPDATE conversation
         SET ${conversationIndexColAssignments('NEW.body')}
       WHERE id = NEW.id;
    END;
  `)
  // Normal hub writes only INSERT into `activity` / `assignment` and update non-key columns
  // (`activity.meta`, `assignment.status`/`session_ref`/`accepted`/`ended_reason`/`failure`),
  // which summary queries read live via primary-key joins. The AFTER DELETE and AFTER UPDATE OF
  // key/ordering column triggers below add zero overhead to normal writes while guaranteeing
  // `ticket_summary` cannot drift if rows are ever deleted or reparented/reordered.
  const ticketSummaryTriggersSql = `
    CREATE TRIGGER IF NOT EXISTS ticket_summary_activity_after_insert
    AFTER INSERT ON activity
    BEGIN
      INSERT INTO ticket_summary (ticket_id, activity_count, latest_activity_id)
      VALUES (NEW.ticket_id, 1, NEW.id)
      ON CONFLICT(ticket_id) DO UPDATE SET
        activity_count = ticket_summary.activity_count + 1,
        latest_activity_id = CASE
          WHEN ticket_summary.latest_activity_id IS NULL OR NEW.id >= ticket_summary.latest_activity_id
          THEN NEW.id
          ELSE ticket_summary.latest_activity_id
        END;
    END;
    CREATE TRIGGER IF NOT EXISTS ticket_summary_activity_after_delete
    AFTER DELETE ON activity
    BEGIN
      UPDATE ticket_summary
         SET activity_count = (SELECT COUNT(*) FROM activity WHERE ticket_id = OLD.ticket_id),
             latest_activity_id = (SELECT MAX(id) FROM activity WHERE ticket_id = OLD.ticket_id)
       WHERE ticket_id = OLD.ticket_id;
      DELETE FROM ticket_summary
       WHERE ticket_id = OLD.ticket_id
         AND activity_count = 0
         AND latest_activity_id IS NULL
         AND latest_assignment_id IS NULL
         AND max_journal_at IS NULL
         AND latest_started_journal_seq IS NULL;
    END;
    CREATE TRIGGER IF NOT EXISTS ticket_summary_activity_after_update
    AFTER UPDATE OF ticket_id, id ON activity
    BEGIN
      UPDATE ticket_summary
         SET activity_count = (SELECT COUNT(*) FROM activity WHERE ticket_id = OLD.ticket_id),
             latest_activity_id = (SELECT MAX(id) FROM activity WHERE ticket_id = OLD.ticket_id)
       WHERE ticket_id = OLD.ticket_id;
      DELETE FROM ticket_summary
       WHERE ticket_id = OLD.ticket_id
         AND activity_count = 0
         AND latest_activity_id IS NULL
         AND latest_assignment_id IS NULL
         AND max_journal_at IS NULL
         AND latest_started_journal_seq IS NULL;
      INSERT INTO ticket_summary (ticket_id, activity_count, latest_activity_id)
      SELECT NEW.ticket_id, COUNT(*), MAX(id)
        FROM activity
       WHERE ticket_id = NEW.ticket_id
      ON CONFLICT(ticket_id) DO UPDATE SET
        activity_count = excluded.activity_count,
        latest_activity_id = excluded.latest_activity_id;
    END;
    CREATE TRIGGER IF NOT EXISTS ticket_summary_assignment_after_insert
    AFTER INSERT ON assignment
    BEGIN
      INSERT INTO ticket_summary (
        ticket_id,
        latest_assignment_id,
        latest_assignment_created_at,
        latest_assignment_rowid
      )
      VALUES (NEW.ticket_id, NEW.id, NEW.created_at, NEW.rowid)
      ON CONFLICT(ticket_id) DO UPDATE SET
        latest_assignment_id = excluded.latest_assignment_id,
        latest_assignment_created_at = excluded.latest_assignment_created_at,
        latest_assignment_rowid = excluded.latest_assignment_rowid
      WHERE ticket_summary.latest_assignment_id IS NULL
         OR excluded.latest_assignment_created_at > ticket_summary.latest_assignment_created_at
         OR (
           excluded.latest_assignment_created_at = ticket_summary.latest_assignment_created_at
           AND excluded.latest_assignment_rowid > ticket_summary.latest_assignment_rowid
         );
    END;
    CREATE TRIGGER IF NOT EXISTS ticket_summary_assignment_after_delete
    AFTER DELETE ON assignment
    BEGIN
      UPDATE ticket_summary
         SET (latest_assignment_id, latest_assignment_created_at, latest_assignment_rowid) = (
               SELECT id, created_at, rowid
                 FROM assignment
                WHERE ticket_id = OLD.ticket_id
                ORDER BY created_at DESC, rowid DESC
                LIMIT 1
             )
       WHERE ticket_id = OLD.ticket_id;
      DELETE FROM ticket_summary
       WHERE ticket_id = OLD.ticket_id
         AND activity_count = 0
         AND latest_activity_id IS NULL
         AND latest_assignment_id IS NULL
         AND max_journal_at IS NULL
         AND latest_started_journal_seq IS NULL;
    END;
    CREATE TRIGGER IF NOT EXISTS ticket_summary_assignment_after_update
    AFTER UPDATE OF ticket_id, id, created_at ON assignment
    BEGIN
      UPDATE ticket_summary
         SET (latest_assignment_id, latest_assignment_created_at, latest_assignment_rowid) = (
               SELECT id, created_at, rowid
                 FROM assignment
                WHERE ticket_id = OLD.ticket_id
                ORDER BY created_at DESC, rowid DESC
                LIMIT 1
             )
       WHERE ticket_id = OLD.ticket_id;
      DELETE FROM ticket_summary
       WHERE ticket_id = OLD.ticket_id
         AND activity_count = 0
         AND latest_activity_id IS NULL
         AND latest_assignment_id IS NULL
         AND max_journal_at IS NULL
         AND latest_started_journal_seq IS NULL;
      INSERT INTO ticket_summary (
        ticket_id,
        latest_assignment_id,
        latest_assignment_created_at,
        latest_assignment_rowid
      )
      SELECT NEW.ticket_id, id, created_at, rowid
        FROM assignment
       WHERE ticket_id = NEW.ticket_id
       ORDER BY created_at DESC, rowid DESC
       LIMIT 1
      ON CONFLICT(ticket_id) DO UPDATE SET
        latest_assignment_id = excluded.latest_assignment_id,
        latest_assignment_created_at = excluded.latest_assignment_created_at,
        latest_assignment_rowid = excluded.latest_assignment_rowid;
    END;
    CREATE TRIGGER IF NOT EXISTS ticket_summary_journal_after_insert
    AFTER INSERT ON journal
    WHEN NEW.ticket_id IS NOT NULL
    BEGIN
      INSERT INTO ticket_summary (
        ticket_id,
        max_journal_at,
        latest_started_journal_seq
      )
      VALUES (
        NEW.ticket_id,
        NEW.at,
        CASE
          WHEN NEW.kind = 'assignment.started' AND json_extract(NEW.data, '$.assignee') IS NOT NULL
          THEN NEW.seq
          ELSE NULL
        END
      )
      ON CONFLICT(ticket_id) DO UPDATE SET
        max_journal_at = CASE
          WHEN ticket_summary.max_journal_at IS NULL OR excluded.max_journal_at > ticket_summary.max_journal_at
          THEN excluded.max_journal_at
          ELSE ticket_summary.max_journal_at
        END,
        latest_started_journal_seq = CASE
          WHEN excluded.latest_started_journal_seq IS NOT NULL
               AND (
                 ticket_summary.latest_started_journal_seq IS NULL
                 OR excluded.latest_started_journal_seq > ticket_summary.latest_started_journal_seq
               )
          THEN excluded.latest_started_journal_seq
          ELSE ticket_summary.latest_started_journal_seq
        END;
    END;
    CREATE TRIGGER IF NOT EXISTS ticket_summary_journal_after_delete
    AFTER DELETE ON journal
    WHEN OLD.ticket_id IS NOT NULL
    BEGIN
      UPDATE ticket_summary
         SET max_journal_at = (SELECT MAX(at) FROM journal WHERE ticket_id = OLD.ticket_id),
             latest_started_journal_seq = (
               SELECT MAX(seq)
                 FROM journal
                WHERE kind = 'assignment.started'
                  AND ticket_id = OLD.ticket_id
                  AND json_extract(data, '$.assignee') IS NOT NULL
             )
       WHERE ticket_id = OLD.ticket_id;
      DELETE FROM ticket_summary
       WHERE ticket_id = OLD.ticket_id
         AND activity_count = 0
         AND latest_activity_id IS NULL
         AND latest_assignment_id IS NULL
         AND max_journal_at IS NULL
         AND latest_started_journal_seq IS NULL;
    END;
    CREATE TRIGGER IF NOT EXISTS ticket_summary_journal_after_update
    AFTER UPDATE OF ticket_id, seq, at, kind, data ON journal
    WHEN OLD.ticket_id IS NOT NULL OR NEW.ticket_id IS NOT NULL
    BEGIN
      UPDATE ticket_summary
         SET max_journal_at = (SELECT MAX(at) FROM journal WHERE ticket_id = OLD.ticket_id),
             latest_started_journal_seq = (
               SELECT MAX(seq)
                 FROM journal
                WHERE kind = 'assignment.started'
                  AND ticket_id = OLD.ticket_id
                  AND json_extract(data, '$.assignee') IS NOT NULL
             )
       WHERE OLD.ticket_id IS NOT NULL
         AND ticket_id = OLD.ticket_id;
      DELETE FROM ticket_summary
       WHERE OLD.ticket_id IS NOT NULL
         AND ticket_id = OLD.ticket_id
         AND activity_count = 0
         AND latest_activity_id IS NULL
         AND latest_assignment_id IS NULL
         AND max_journal_at IS NULL
         AND latest_started_journal_seq IS NULL;
      INSERT INTO ticket_summary (
        ticket_id,
        max_journal_at,
        latest_started_journal_seq
      )
      SELECT NEW.ticket_id,
             (SELECT MAX(at) FROM journal WHERE ticket_id = NEW.ticket_id),
             (
               SELECT MAX(seq)
                 FROM journal
                WHERE kind = 'assignment.started'
                  AND ticket_id = NEW.ticket_id
                  AND json_extract(data, '$.assignee') IS NOT NULL
             )
       WHERE NEW.ticket_id IS NOT NULL
      ON CONFLICT(ticket_id) DO UPDATE SET
        max_journal_at = excluded.max_journal_at,
        latest_started_journal_seq = excluded.latest_started_journal_seq;
    END;
  `
  const backfillTicketSummaryJournalSql = `
    INSERT INTO ticket_summary (ticket_id, max_journal_at)
    SELECT ticket_id, MAX(at)
      FROM journal
     WHERE ticket_id IS NOT NULL
     GROUP BY ticket_id
    ON CONFLICT(ticket_id) DO UPDATE SET
      max_journal_at = excluded.max_journal_at;
    INSERT INTO ticket_summary (ticket_id, latest_started_journal_seq)
    SELECT ticket_id, MAX(seq)
      FROM journal
     WHERE kind = 'assignment.started'
       AND ticket_id IS NOT NULL
       AND json_extract(data, '$.assignee') IS NOT NULL
     GROUP BY ticket_id
    ON CONFLICT(ticket_id) DO UPDATE SET
      latest_started_journal_seq = excluded.latest_started_journal_seq;
  `
  const dropTicketSummaryTriggersSql = `
    DROP TRIGGER IF EXISTS ticket_summary_activity_after_insert;
    DROP TRIGGER IF EXISTS ticket_summary_activity_after_delete;
    DROP TRIGGER IF EXISTS ticket_summary_activity_after_update;
    DROP TRIGGER IF EXISTS ticket_summary_assignment_after_insert;
    DROP TRIGGER IF EXISTS ticket_summary_assignment_after_delete;
    DROP TRIGGER IF EXISTS ticket_summary_assignment_after_update;
    DROP TRIGGER IF EXISTS ticket_summary_journal_after_insert;
    DROP TRIGGER IF EXISTS ticket_summary_journal_after_delete;
    DROP TRIGGER IF EXISTS ticket_summary_journal_after_update;
  `
  const hadTicketSummary = Boolean(
    db
      .prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'ticket_summary'")
      .get(),
  )
  if (!hadTicketSummary) {
    tx(db, () => {
      db.exec(`
        CREATE TABLE IF NOT EXISTS ticket_summary (
          ticket_id TEXT PRIMARY KEY,
          activity_count INTEGER NOT NULL DEFAULT 0,
          latest_activity_id INTEGER,
          latest_assignment_id TEXT,
          latest_assignment_created_at INTEGER,
          latest_assignment_rowid INTEGER,
          max_journal_at INTEGER,
          latest_started_journal_seq INTEGER
        );
        INSERT INTO ticket_summary (ticket_id, activity_count, latest_activity_id)
        SELECT ticket_id, COUNT(*), MAX(id)
          FROM activity
         GROUP BY ticket_id
        ON CONFLICT(ticket_id) DO UPDATE SET
          activity_count = excluded.activity_count,
          latest_activity_id = excluded.latest_activity_id;
        INSERT INTO ticket_summary (
          ticket_id,
          latest_assignment_id,
          latest_assignment_created_at,
          latest_assignment_rowid
        )
        SELECT ticket_id, id, created_at, rid
          FROM (
            SELECT ticket_id, id, created_at, rowid AS rid,
                   ROW_NUMBER() OVER (PARTITION BY ticket_id ORDER BY created_at DESC, rowid DESC) AS rn
              FROM assignment
          )
         WHERE rn = 1
        ON CONFLICT(ticket_id) DO UPDATE SET
          latest_assignment_id = excluded.latest_assignment_id,
          latest_assignment_created_at = excluded.latest_assignment_created_at,
          latest_assignment_rowid = excluded.latest_assignment_rowid;
        ${backfillTicketSummaryJournalSql}
        ${ticketSummaryTriggersSql}
      `)
    })
  } else {
    const summaryCols = db.prepare('PRAGMA table_info(ticket_summary)').all() as { name: string }[]
    const missingMaxJournalAt = !summaryCols.some((c) => c.name === 'max_journal_at')
    const missingLatestStartedSeq = !summaryCols.some(
      (c) => c.name === 'latest_started_journal_seq',
    )
    const hasJournalTrigger = Boolean(
      db
        .prepare(
          "SELECT 1 FROM sqlite_master WHERE type = 'trigger' AND name = 'ticket_summary_journal_after_insert'",
        )
        .get(),
    )
    if (missingMaxJournalAt || missingLatestStartedSeq || !hasJournalTrigger) {
      tx(db, () => {
        if (missingMaxJournalAt) {
          db.exec('ALTER TABLE ticket_summary ADD COLUMN max_journal_at INTEGER')
        }
        if (missingLatestStartedSeq) {
          db.exec('ALTER TABLE ticket_summary ADD COLUMN latest_started_journal_seq INTEGER')
        }
        if (missingMaxJournalAt || missingLatestStartedSeq) {
          db.exec(backfillTicketSummaryJournalSql)
        }
        db.exec(`${dropTicketSummaryTriggersSql}${ticketSummaryTriggersSql}`)
      })
    } else {
      db.exec(ticketSummaryTriggersSql)
    }
  }
  tightenDbFilePermissions(path)
  return db
}

const pendingCommitHooks = new WeakMap<Db, (() => void)[]>()

export function onTxCommit(db: Db, fn: () => void): void {
  const hooks = pendingCommitHooks.get(db)
  if (hooks) {
    hooks.push(fn)
  } else {
    try {
      fn()
    } catch {
      // Post-commit hooks must not fail callers.
    }
  }
}

export function tx<T>(db: Db, fn: () => T): T {
  db.exec('BEGIN IMMEDIATE')
  const hooks: (() => void)[] = []
  pendingCommitHooks.set(db, hooks)
  try {
    const out = fn()
    db.exec('COMMIT')
    pendingCommitHooks.delete(db)
    for (const hook of hooks) {
      try {
        hook()
      } catch {
        // Post-commit hooks must not fail a committed transaction.
      }
    }
    return out
  } catch (e) {
    pendingCommitHooks.delete(db)
    db.exec('ROLLBACK')
    throw e
  }
}
