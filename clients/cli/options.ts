// Command-line options, declarative command registry, and generated help for `superagent`.
import { parseArgs } from 'node:util'
import { UsageError } from './client.ts'

export type CommandGroup = 'getting_started' | 'agents' | 'inspect' | 'admin' | 'advanced'

export interface OptionDef {
  type: 'string' | 'boolean'
  short?: string
  default?: string | boolean
  multiple?: boolean
  valueHint?: string
  description: string
  group?: string
}

export interface SubcommandDef {
  summary: string
  args?: string
  optionNames?: string[]
  examples?: string[]
}

export interface CommandDef {
  summary: string
  group: CommandGroup
  args?: string
  usageSummary?: string
  options: Record<string, OptionDef>
  subcommands?: Record<string, SubcommandDef>
  defaultSubcommand?: string
  examples?: string[]
  hiddenInUsage?: boolean
}

const GROUP_META: { id: CommandGroup; title: string; advancedOnly?: boolean }[] = [
  { id: 'getting_started', title: 'Getting started' },
  { id: 'agents', title: 'Working with agents' },
  { id: 'inspect', title: 'Projects, roles & status' },
  { id: 'admin', title: 'Admin & diagnostics' },
  { id: 'advanced', title: 'Advanced & policy tools', advancedOnly: true },
]

export const GLOBAL_OPTION_DEFS: Record<string, OptionDef> = {
  hub: {
    type: 'string',
    valueHint: '<url>',
    description: 'Hub base URL (overrides SA_HUB and saved login)',
  },
  token: {
    type: 'string',
    valueHint: '<token>',
    description: 'Bearer token (overrides SA_TOKEN and saved login)',
  },
  json: {
    type: 'boolean',
    default: false,
    description: 'Print machine-readable JSON output',
  },
  help: {
    type: 'boolean',
    short: 'h',
    default: false,
    description: 'Show help for a command or subcommand',
  },
  version: {
    type: 'boolean',
    short: 'v',
    default: false,
    description: 'Show the CLI version',
  },
}

export const COMMAND_REGISTRY: Record<string, CommandDef> = {
  init: {
    summary: 'Set up this machine: hub config, detected agents, git project, daemon, and login',
    group: 'getting_started',
    options: {
      admin: {
        type: 'string',
        valueHint: '<login>',
        description: 'Admin username (defaults to current OS user)',
      },
      port: {
        type: 'string',
        valueHint: '<port>',
        description: 'Hub HTTP port (default: 8787)',
      },
      dir: {
        type: 'string',
        valueHint: '<dir>',
        description: 'Hub data directory (default: ~/.superagent)',
      },
      force: {
        type: 'boolean',
        default: false,
        description:
          'Back up existing configs and regenerate hub.yaml, workers.yaml, and admin token',
      },
      'no-start': {
        type: 'boolean',
        default: false,
        description: 'Skip starting the background Hub daemon',
      },
      'no-project': {
        type: 'boolean',
        default: false,
        description: 'Skip auto-registering the current git repository as a project',
      },
    },
    examples: [
      'superagent init',
      'superagent init --port 8787 --dir ~/.superagent',
      'superagent init --json --no-start --no-project',
    ],
  },
  setup: {
    summary:
      'Configure AI provider credentials and refresh local agent CLIs without rotating tokens',
    group: 'getting_started',
    options: {
      provider: {
        type: 'string',
        valueHint: '<id>',
        description: 'AI provider ID (e.g. anthropic, openai, or custom provider ID)',
      },
      model: {
        type: 'string',
        valueHint: '<model>',
        description: 'Model ID or provider/model (e.g. claude-sonnet-4-5 or openai/gpt-5.6-sol)',
      },
      'api-key': {
        type: 'string',
        valueHint: '<key>',
        description:
          'Provider API key (prefer environment variables, --api-key-stdin, or TTY prompt)',
      },
      'api-key-stdin': {
        type: 'boolean',
        default: false,
        description: 'Read the provider API key from stdin without passing it on the command line',
      },
      'base-url': {
        type: 'string',
        valueHint: '<url>',
        description: 'Custom provider base URL (for OpenAI-compatible gateways or local proxies)',
      },
      api: {
        type: 'string',
        valueHint: '<protocol>',
        description:
          'Provider API protocol (anthropic-messages, openai-responses, or openai-completions)',
      },
      'thinking-level': {
        type: 'string',
        valueHint: '<level>',
        description: 'Optional thinking level for the main session model',
      },
      'skip-agents': {
        type: 'boolean',
        default: false,
        description: 'Skip re-probing local agent CLIs (claude, codex, pi)',
      },
      'agents-only': {
        type: 'boolean',
        default: false,
        description: 'Only re-probe local agent CLIs and update worker profiles',
      },
    },
    examples: [
      'superagent setup',
      'ANTHROPIC_API_KEY=sk-ant-... superagent setup',
      'printf "%s" "$ANTHROPIC_API_KEY" | superagent setup --provider anthropic --api-key-stdin',
      'superagent setup --agents-only',
    ],
  },
  serve: {
    summary: 'Run the Hub in the foreground',
    group: 'advanced',
    options: {
      dir: {
        type: 'string',
        valueHint: '<dir>',
        description: 'Hub data directory (default: ~/.superagent)',
      },
      port: {
        type: 'string',
        valueHint: '<port>',
        description: 'Override the HTTP listen port',
      },
    },
    examples: ['superagent serve', 'superagent serve --dir ~/.superagent --port 8787'],
  },
  daemon: {
    summary: 'Manage the Hub process in the background',
    group: 'getting_started',
    args: '<start|stop|restart|status|logs>',
    options: {
      dir: {
        type: 'string',
        valueHint: '<dir>',
        description: 'Hub data directory (default: ~/.superagent)',
      },
      port: {
        type: 'string',
        valueHint: '<port>',
        description: 'Override the Hub HTTP port',
      },
      tail: {
        type: 'string',
        valueHint: '<lines>',
        description: 'Number of trailing log lines to show for `daemon logs` (default: 100)',
      },
      follow: {
        type: 'boolean',
        default: false,
        description: 'Stream appended log lines until interrupted (Ctrl+C)',
      },
    },
    subcommands: {
      start: {
        summary: 'Start the Hub daemon in the background',
        optionNames: ['dir', 'port'],
        examples: ['superagent daemon start', 'superagent daemon start --port 8787'],
      },
      stop: {
        summary: 'Stop the running Hub daemon',
        optionNames: ['dir'],
        examples: ['superagent daemon stop'],
      },
      restart: {
        summary: 'Restart the Hub daemon',
        optionNames: ['dir', 'port'],
        examples: ['superagent daemon restart'],
      },
      status: {
        summary: 'Check whether the Hub daemon is running and healthy',
        optionNames: ['dir', 'port'],
        examples: ['superagent daemon status --json'],
      },
      logs: {
        summary: 'Show or follow logs from the background Hub daemon (hub.log)',
        optionNames: ['dir', 'tail', 'follow'],
        examples: [
          'superagent daemon logs',
          'superagent daemon logs --tail 200',
          'superagent daemon logs --follow',
          'superagent daemon logs --json',
        ],
      },
    },
    examples: [
      'superagent daemon status',
      'superagent daemon logs --tail 100',
      'superagent daemon restart --dir ~/.superagent',
    ],
  },
  login: {
    summary: 'Remember Hub URL and bearer token for CLI commands',
    group: 'getting_started',
    options: {
      'token-stdin': {
        type: 'boolean',
        default: false,
        description: 'Read the bearer token from stdin instead of prompting or passing --token',
      },
    },
    examples: [
      'superagent login --hub http://localhost:8787 --token <token>',
      'printf "%s" "$SA_TOKEN" | superagent login --hub http://localhost:8787 --token-stdin',
    ],
  },
  whoami: {
    summary: 'Show the authenticated user and Hub URL',
    group: 'advanced',
    options: {},
    examples: ['superagent whoami', 'superagent whoami --json'],
  },
  logout: {
    summary: 'Remove saved CLI credentials',
    group: 'advanced',
    options: {},
    examples: ['superagent logout'],
  },

  ask: {
    summary: 'Send a task or instruction to agents, main session, or a plan',
    group: 'agents',
    args: '<task...>',
    options: {
      wait: {
        type: 'boolean',
        default: false,
        description:
          'Stream replies and wait until the ticket finishes, asks a question, or the plan turn completes',
      },
      timeout: {
        type: 'string',
        default: '3600',
        valueHint: '<duration>',
        description: 'Maximum wait duration when --wait is set (e.g. 5m, 3600; default: 3600)',
      },
      scope: {
        type: 'string',
        valueHint: '<project>',
        description: 'Target project scope for the task',
      },
      'main-session': {
        type: 'boolean',
        default: false,
        description: 'Send the instruction directly to the main session',
      },
      to: {
        type: 'string',
        valueHint: '<target>',
        description: 'Route the instruction to a specific target channel (e.g. plan:<id>)',
      },
      plan: {
        type: 'string',
        valueHint: '<id|slug>',
        description: 'Send a message directly to a plan session by ID or slug',
      },
      file: {
        type: 'string',
        multiple: true,
        valueHint: '<path>',
        description: 'Attach a file path as context (repeatable)',
      },
      role: {
        type: 'string',
        valueHint: '<name>',
        description: 'Target a specific role for the task',
      },
      issue: {
        type: 'string',
        valueHint: '<ref>',
        description:
          'Attach an external GitHub or Linear issue (e.g. ENG-142, owner/repo#418, or issue URL)',
      },
      backlog: {
        type: 'boolean',
        default: false,
        description: 'Add the task to the Backlog instead of launching it immediately',
      },
      branch: {
        type: 'string',
        valueHint: '<name>',
        description: 'Target Git branch when handing off to SuperAgent desktop via --desktop',
      },
      desktop: {
        type: 'boolean',
        default: false,
        description:
          'Open the prefilled task launch modal in SuperAgent desktop instead of submitting via Hub API',
      },
    },
    examples: [
      'superagent ask "fix the failing tests" --wait',
      'superagent ask "add health endpoint" --scope backend --wait --timeout 10m',
      'superagent ask "add health endpoint" --scope backend --branch main --desktop',
      'superagent ask --issue ENG-142 "focus on mobile Safari"',
      'superagent ask "prioritize release blockers" --main-session --wait',
      'superagent ask "split step S2 into two tasks" --plan 12 --wait',
    ],
  },
  issue: {
    summary: 'Browse and start tasks from external GitHub and Linear issues',
    group: 'advanced',
    args: '<list|start>',
    defaultSubcommand: 'list',
    options: {
      source: {
        type: 'string',
        valueHint: '<all|github|linear>',
        group: 'Filters',
        description: 'Filter by issue provider (all, github, or linear; default: all)',
      },
      project: {
        type: 'string',
        valueHint: '<name>',
        group: 'Filters',
        description: 'Filter by bound project name or ID',
      },
      search: {
        type: 'string',
        valueHint: '<text>',
        group: 'Filters',
        description: 'Filter issues by keyword, ID, or label',
      },
      refresh: {
        type: 'boolean',
        default: false,
        group: 'Filters',
        description: 'Bypass short-lived Hub cache and fetch fresh issues from providers',
      },
      limit: {
        type: 'string',
        valueHint: '<n>',
        group: 'Filters',
        description: 'Maximum number of issues to return per provider',
      },
      scope: {
        type: 'string',
        valueHint: '<project>',
        group: 'Launch',
        description: 'Target project scope for the created task',
      },
      role: {
        type: 'string',
        valueHint: '<name>',
        group: 'Launch',
        description: 'Target a specific role for the created task',
      },
      backlog: {
        type: 'boolean',
        default: false,
        group: 'Launch',
        description: 'Add the created task to Backlog instead of launching immediately',
      },
      wait: {
        type: 'boolean',
        default: false,
        group: 'Launch',
        description: 'Stream replies and wait until the created ticket finishes or asks a question',
      },
      timeout: {
        type: 'string',
        default: '3600',
        valueHint: '<duration>',
        group: 'Launch',
        description: 'Maximum wait duration when --wait is set (e.g. 5m, 3600; default: 3600)',
      },
    },
    subcommands: {
      list: {
        summary: 'List open GitHub and Linear issues for bound projects (default)',
        optionNames: ['source', 'project', 'search', 'refresh', 'limit'],
        examples: [
          'superagent issue list',
          'superagent issue list --source github --project web --search auth',
          'superagent issue list --refresh --json',
        ],
      },
      start: {
        summary: 'Fetch an external issue and create a linked SuperAgent task',
        args: '<issue-ref> [instructions...]',
        optionNames: ['project', 'scope', 'role', 'backlog', 'wait', 'timeout'],
        examples: [
          'superagent issue start ENG-142',
          'superagent issue start owner/repo#418 --scope backend --role engineer --wait',
          'superagent issue start https://github.com/org/repo/issues/418 --backlog',
        ],
      },
    },
    examples: [
      'superagent issue list --source linear',
      'superagent issue start ENG-142 --wait',
      'superagent issue start owner/repo#418 --backlog',
    ],
  },
  ticket: {
    summary:
      'List and manage tickets (list, reply, retry, stop, close, archive, reopen, messages, checkpoints, rewind, export)',
    group: 'agents',
    args: '<list|reply|retry|stop|close|archive|unarchive|reopen|messages|checkpoints|rewind|export>',
    defaultSubcommand: 'list',
    options: {
      active: {
        type: 'boolean',
        default: false,
        group: 'Filters',
        description: 'Show only active tickets (exclude ended and archived)',
      },
      all: {
        type: 'boolean',
        default: false,
        group: 'Filters',
        description: 'Include archived tickets',
      },
      project: {
        type: 'string',
        valueHint: '<name>',
        group: 'Filters',
        description: 'Filter tickets by project name, ID, or scope',
      },
      phase: {
        type: 'string',
        valueHint: '<phase>',
        group: 'Filters',
        description: 'Filter tickets by phase (comma-separated, e.g. working,person/answer)',
      },
      search: {
        type: 'string',
        valueHint: '<text>',
        group: 'Filters',
        description: 'Search tickets by ID, title, or short name',
      },
      limit: {
        type: 'string',
        valueHint: '<n>',
        group: 'Filters',
        description: 'Maximum number of tickets to return',
      },
      wait: {
        type: 'boolean',
        default: false,
        group: 'Interaction',
        description: 'Stream subsequent replies until the ticket pauses or ends',
      },
      follow: {
        type: 'boolean',
        default: false,
        group: 'Interaction',
        description: 'Keep streaming new messages until interrupted or timed out',
      },
      timeout: {
        type: 'string',
        default: '3600',
        valueHint: '<duration>',
        group: 'Interaction',
        description: 'Maximum wait/follow duration (default: 3600)',
      },
      file: {
        type: 'string',
        multiple: true,
        valueHint: '<path>',
        group: 'Interaction',
        description: 'Attach a file path as context (repeatable)',
      },
      role: {
        type: 'string',
        valueHint: '<name>',
        group: 'Interaction',
        description: 'Target a specific role for the reply',
      },
      reason: {
        type: 'string',
        valueHint: '<why>',
        group: 'Lifecycle',
        description: 'Optional reason recorded when stopping, closing, or archiving a ticket',
      },
      yes: {
        type: 'boolean',
        short: 'y',
        default: false,
        group: 'Lifecycle',
        description: 'Skip interactive confirmation prompt',
      },
      fresh: {
        type: 'boolean',
        default: false,
        group: 'Lifecycle',
        description: 'Start a fresh session instead of resuming the previous run',
      },
      profile: {
        type: 'string',
        valueHint: '<id>',
        group: 'Lifecycle',
        description: 'Switch to a specific configured executor profile for the retry',
      },
      diff: {
        type: 'string',
        valueHint: '<checkpointId>',
        group: 'Lifecycle',
        description: 'Inspect changed files and unified diff for a checkpoint before rewinding',
      },
      output: {
        type: 'string',
        short: 'o',
        valueHint: '<path>',
        group: 'Export',
        description: 'Write the rendered Markdown transcript to a file instead of stdout',
      },
      'no-timestamps': {
        type: 'boolean',
        default: false,
        group: 'Export',
        description: 'Omit message timestamps from the exported transcript',
      },
      'no-tool-summaries': {
        type: 'boolean',
        default: false,
        group: 'Export',
        description: 'Omit tool and activity summaries from the exported transcript',
      },
      desktop: {
        type: 'boolean',
        default: false,
        group: 'Interaction',
        description: 'Open the target ticket in SuperAgent desktop via superagent:// deep link',
      },
    },
    subcommands: {
      list: {
        summary: 'List tickets with optional filters (default when no subcommand is given)',
        optionNames: ['active', 'all', 'project', 'phase', 'search', 'limit'],
        examples: [
          'superagent ticket list --active --project backend --limit 20',
          'superagent ticket list --phase working,person/answer --json',
          'superagent ticket list --all --json',
        ],
      },
      reply: {
        summary: 'Answer a question or follow up on an existing ticket',
        args: '<ticket> <text...>',
        optionNames: ['wait', 'timeout', 'file', 'role'],
        examples: ['superagent ticket reply T-1234abcd "use Python 3 and add unit tests" --wait'],
      },
      retry: {
        summary: 'Retry a failed, stopped, or unplaced ticket',
        args: '<ticket>',
        optionNames: ['fresh', 'profile', 'wait', 'timeout'],
        examples: [
          'superagent ticket retry T-1234abcd',
          'superagent ticket retry T-1234abcd --fresh --wait',
          'superagent ticket retry T-1234abcd --profile codex-default --wait',
        ],
      },
      stop: {
        summary: 'Stop active work on a ticket without closing it',
        args: '<ticket>',
        optionNames: ['reason', 'yes'],
        examples: ['superagent ticket stop T-1234abcd --reason "changing approach" --yes'],
      },
      close: {
        summary: 'End a ticket and stop its active work',
        args: '<ticket>',
        optionNames: ['reason', 'yes'],
        examples: ['superagent ticket close T-1234abcd --reason "superseded" --yes'],
      },
      archive: {
        summary: 'Archive a ticket',
        args: '<ticket>',
        optionNames: ['reason'],
        examples: ['superagent ticket archive T-1234abcd'],
      },
      checkpoints: {
        summary: 'List automatic Git checkpoints captured for a ticket',
        args: '<ticket>',
        optionNames: ['diff'],
        examples: [
          'superagent ticket checkpoints T-1234abcd',
          'superagent ticket checkpoints T-1234abcd --diff cp_123456',
        ],
      },
      rewind: {
        summary: 'Restore a ticket Git workspace to a prior turn checkpoint',
        args: '<ticket> [checkpointId]',
        optionNames: ['yes'],
        examples: [
          'superagent ticket rewind T-1234abcd',
          'superagent ticket rewind T-1234abcd cp_123456 --yes',
        ],
      },
      unarchive: {
        summary: 'Restore an archived ticket',
        args: '<ticket>',
        optionNames: [],
        examples: ['superagent ticket unarchive T-1234abcd'],
      },
      reopen: {
        summary: 'Reopen an ended or archived ticket with a new message',
        args: '<ticket> <text...>',
        optionNames: ['wait', 'timeout'],
        examples: ['superagent ticket reopen T-1234abcd "also handle empty input" --wait'],
      },
      messages: {
        summary: 'Show or follow messages on a ticket',
        args: '<ticket>',
        optionNames: ['follow', 'timeout', 'desktop'],
        examples: [
          'superagent ticket messages T-1234abcd',
          'superagent ticket messages T-1234abcd --follow',
          'superagent ticket messages T-1234abcd --desktop',
        ],
      },
      export: {
        summary: 'Export a ticket transcript as Markdown',
        args: '<ticket>',
        optionNames: ['output', 'no-timestamps', 'no-tool-summaries'],
        examples: [
          'superagent ticket export T-1234abcd',
          'superagent ticket export T-1234abcd --output ./ticket-transcript.md',
          'superagent ticket export T-1234abcd --json',
        ],
      },
      open: {
        summary: 'Open a ticket in SuperAgent desktop via superagent:// deep link',
        args: '<ticket>',
        optionNames: ['desktop'],
        examples: ['superagent ticket open T-1234abcd'],
      },
    },
    examples: [
      'superagent ticket list --active --limit 20',
      'superagent ticket reply T-1234abcd "looks good" --wait',
      'superagent ticket close T-1234abcd --yes',
    ],
  },
  checkpoints: {
    summary:
      'List automatic Git checkpoints captured for a ticket (alias for `ticket checkpoints`)',
    group: 'agents',
    hiddenInUsage: true,
    args: '<ticket>',
    options: {
      diff: {
        type: 'string',
        valueHint: '<checkpointId>',
        description: 'Inspect changed files and unified diff for a checkpoint before rewinding',
      },
    },
    examples: [
      'superagent checkpoints T-1234abcd',
      'superagent checkpoints T-1234abcd --diff cp_123456',
      'superagent checkpoints T-1234abcd --json',
    ],
  },
  rewind: {
    summary:
      'Restore a ticket Git workspace to a prior turn checkpoint (alias for `ticket rewind`)',
    group: 'agents',
    hiddenInUsage: true,
    args: '<ticket> [checkpointId]',
    options: {
      yes: {
        type: 'boolean',
        short: 'y',
        default: false,
        description: 'Skip interactive confirmation prompt when uncommitted changes exist',
      },
    },
    examples: ['superagent rewind T-1234abcd', 'superagent rewind T-1234abcd cp_123456 --yes'],
  },
  plan: {
    summary:
      'Inspect and manage plans (list, show, activity, execute, start-backlog, accept, cancel, archive, unarchive, delete, export)',
    group: 'agents',
    args: '<list|show|activity|execute|start-backlog|accept|cancel|archive|unarchive|delete|export>',
    defaultSubcommand: 'list',
    options: {
      project: {
        type: 'string',
        valueHint: '<name>',
        group: 'Filters',
        description: 'Filter plans by project name',
      },
      status: {
        type: 'string',
        valueHint: '<status>',
        group: 'Filters',
        description: 'Filter plans by status (e.g. pending_review, executing, completed)',
      },
      all: {
        type: 'boolean',
        default: false,
        group: 'Filters',
        description: 'Include archived plans when listing',
      },
      limit: {
        type: 'string',
        valueHint: '<n>',
        group: 'Filters',
        description: 'Maximum number of plans to return',
      },
      follow: {
        type: 'boolean',
        default: false,
        group: 'Activity',
        description: 'Keep streaming new plan activity until interrupted or timed out',
      },
      after: {
        type: 'string',
        valueHint: '<cursor>',
        group: 'Activity',
        description: 'Only show activity entries with ID greater than <cursor>',
      },
      timeout: {
        type: 'string',
        default: '3600',
        valueHint: '<duration>',
        group: 'Activity',
        description: 'Maximum follow duration for `plan activity --follow` (default: 3600)',
      },
      mode: {
        type: 'string',
        valueHint: '<auto|backlog>',
        group: 'Execution',
        description: 'Execution mode for `plan execute` (auto or backlog; default: auto)',
      },
      steps: {
        type: 'string',
        valueHint: '<k1,k2>',
        group: 'Execution',
        description: 'Comma-separated step keys to expand during `plan execute`',
      },
      tickets: {
        type: 'string',
        valueHint: '<t1,t2>',
        group: 'Execution',
        description: 'Comma-separated backlog ticket IDs to start in `plan start-backlog`',
      },
      reason: {
        type: 'string',
        valueHint: '<why>',
        group: 'Lifecycle',
        description: 'Optional reason recorded when cancelling a plan',
      },
      'stop-running': {
        type: 'boolean',
        default: false,
        group: 'Lifecycle',
        description: 'Also stop running execution tickets when cancelling a plan',
      },
      yes: {
        type: 'boolean',
        short: 'y',
        default: false,
        group: 'Lifecycle',
        description: 'Skip interactive confirmation prompt',
      },
      force: {
        type: 'boolean',
        default: false,
        group: 'Lifecycle',
        description: 'Force delete without interactive confirmation',
      },
      'write-to-project': {
        type: 'boolean',
        default: false,
        group: 'Lifecycle',
        description: 'Write exported Markdown to .superagent/plans/<slug>.md in the bound project',
      },
      desktop: {
        type: 'boolean',
        default: false,
        group: 'Lifecycle',
        description: 'Open the target plan in SuperAgent desktop via superagent:// deep link',
      },
    },
    subcommands: {
      list: {
        summary: 'List plans (default when no subcommand is given)',
        optionNames: ['project', 'status', 'all', 'limit'],
        examples: ['superagent plan list', 'superagent plan list --status pending_review --json'],
      },
      show: {
        summary: 'Show plan details, steps, and task progress',
        args: '<id|slug>',
        optionNames: ['desktop'],
        examples: [
          'superagent plan show 12',
          'superagent plan show auth-refactor --json',
          'superagent plan show 12 --desktop',
        ],
      },
      activity: {
        summary: 'Show or follow plan session activity events',
        args: '<id|slug>',
        optionNames: ['follow', 'after', 'timeout'],
        examples: [
          'superagent plan activity 12',
          'superagent plan activity 12 --follow',
          'superagent plan activity 12 --follow --after 10 --timeout 5m',
        ],
      },
      execute: {
        summary: 'Approve and expand a plan into execution tickets',
        args: '<id|slug>',
        optionNames: ['mode', 'steps'],
        examples: [
          'superagent plan execute 12',
          'superagent plan execute 12 --mode backlog --steps S1,S2',
        ],
      },
      'start-backlog': {
        summary: 'Start deferred backlog tickets in a plan',
        args: '<id|slug>',
        optionNames: ['tickets'],
        examples: [
          'superagent plan start-backlog 12',
          'superagent plan start-backlog 12 --tickets T-1234abcd',
        ],
      },
      accept: {
        summary: 'Accept and complete a finished plan',
        args: '<id|slug>',
        optionNames: [],
        examples: ['superagent plan accept 12'],
      },
      cancel: {
        summary: 'Cancel a plan and optionally stop its running tickets',
        args: '<id|slug>',
        optionNames: ['reason', 'stop-running', 'yes'],
        examples: ['superagent plan cancel 12 --reason "superseded" --stop-running --yes'],
      },
      archive: {
        summary: 'Archive a plan to hide it from default listings',
        args: '<id|slug>',
        optionNames: [],
        examples: ['superagent plan archive 12'],
      },
      unarchive: {
        summary: 'Restore an archived plan',
        args: '<id|slug>',
        optionNames: [],
        examples: ['superagent plan unarchive 12'],
      },
      delete: {
        summary: 'Permanently delete a plan',
        args: '<id|slug>',
        optionNames: ['yes', 'force'],
        examples: ['superagent plan delete 12', 'superagent plan delete 12 --yes'],
      },
      export: {
        summary: 'Export a plan as Markdown or write it to the project directory',
        args: '<id|slug>',
        optionNames: ['write-to-project'],
        examples: ['superagent plan export 12', 'superagent plan export 12 --write-to-project'],
      },
      open: {
        summary: 'Open a plan in SuperAgent desktop via superagent:// deep link',
        args: '<id|slug>',
        optionNames: ['desktop'],
        examples: ['superagent plan open 12', 'superagent plan open auth-refactor'],
      },
    },
    examples: [
      'superagent plan list',
      'superagent plan show 12',
      'superagent plan activity 12 --follow',
      'superagent plan execute 12',
      'superagent plan archive 12',
      'superagent plan export 12 --write-to-project',
    ],
  },
  question: {
    summary: 'List, answer, or dismiss blocking agent questions',
    group: 'agents',
    args: '<list|answer|dismiss>',
    defaultSubcommand: 'list',
    options: {
      status: {
        type: 'string',
        valueHint: '<status>',
        group: 'Filters',
        description: 'Filter questions by status (pending, answered, dismissed, declined)',
      },
      ticket: {
        type: 'string',
        valueHint: '<id>',
        group: 'Filters',
        description: 'Filter questions by ticket ID',
      },
      plan: {
        type: 'string',
        valueHint: '<id>',
        group: 'Filters',
        description: 'Filter questions by plan ID',
      },
      limit: {
        type: 'string',
        valueHint: '<n>',
        group: 'Filters',
        description: 'Maximum number of questions to return',
      },
      option: {
        type: 'string',
        valueHint: '<k1,k2>',
        group: 'Answering',
        description: 'Comma-separated option key(s) to select non-interactively',
      },
      text: {
        type: 'string',
        valueHint: '<text>',
        group: 'Answering',
        description: 'Free-text answer for a question item',
      },
      item: {
        type: 'string',
        valueHint: '<subId>',
        group: 'Answering',
        description: 'Sub-question ID when answering with --option or --text',
      },
      answers: {
        type: 'string',
        valueHint: '<json>',
        group: 'Answering',
        description: 'JSON array of answer objects for multi-question cards',
      },
    },
    subcommands: {
      list: {
        summary: 'List agent questions (default when no subcommand is given)',
        optionNames: ['status', 'ticket', 'plan', 'limit'],
        examples: [
          'superagent question list --status pending',
          'superagent question list --ticket T-1234abcd --json',
        ],
      },
      answer: {
        summary: 'Answer a pending question interactively or via flags',
        args: '<id>',
        optionNames: ['option', 'text', 'item', 'answers'],
        examples: [
          'superagent question answer Q-1234abcd',
          'superagent question answer Q-1234abcd --option a',
          'superagent question answer Q-1234abcd --answers \'[{"questionId":"q1","selectedKeys":["a"]}]\'',
        ],
      },
      dismiss: {
        summary: 'Dismiss a pending question without answering',
        args: '<id>',
        optionNames: [],
        examples: ['superagent question dismiss Q-1234abcd'],
      },
    },
    examples: [
      'superagent question list --status pending',
      'superagent question answer Q-1234abcd --option a',
      'superagent question dismiss Q-1234abcd',
    ],
  },
  proposal: {
    summary: 'List, confirm, or cancel pending control proposals',
    group: 'agents',
    args: '<list|confirm|cancel>',
    defaultSubcommand: 'list',
    options: {
      status: {
        type: 'string',
        valueHint: '<status>',
        description: 'Filter proposals by status (pending, applied, rejected, expired, stale)',
      },
      limit: {
        type: 'string',
        valueHint: '<n>',
        description: 'Maximum number of proposals to return',
      },
    },
    subcommands: {
      list: {
        summary: 'List control proposals (default when no subcommand is given)',
        optionNames: ['status', 'limit'],
        examples: [
          'superagent proposal list --status pending',
          'superagent proposal list --limit 10 --json',
        ],
      },
      confirm: {
        summary: 'Confirm and apply a pending control proposal',
        args: '<id>',
        optionNames: [],
        examples: ['superagent proposal confirm P-1234abcd'],
      },
      cancel: {
        summary: 'Cancel a pending control proposal',
        args: '<id>',
        optionNames: [],
        examples: ['superagent proposal cancel P-1234abcd'],
      },
    },
    examples: [
      'superagent proposal list --status pending',
      'superagent proposal confirm P-1234abcd',
      'superagent proposal cancel P-1234abcd',
    ],
  },

  instruct: {
    summary: 'Send an instruction to the main session (alias for `ask --main-session`)',
    group: 'agents',
    hiddenInUsage: true,
    args: '<text...>',
    options: {
      wait: {
        type: 'boolean',
        default: false,
        description: 'Wait for the main session response',
      },
      timeout: {
        type: 'string',
        default: '3600',
        valueHint: '<duration>',
        description: 'Maximum wait duration when --wait is set (default: 3600)',
      },
      scope: {
        type: 'string',
        valueHint: '<project>',
        description: 'Associate the instruction with a project scope',
      },
    },
    examples: ['superagent instruct "prioritize release blockers" --wait'],
  },
  reply: {
    summary: 'Answer a question or follow up on an existing ticket (alias for `ticket reply`)',
    group: 'agents',
    hiddenInUsage: true,
    args: '<ticket> <text...>',
    options: {
      wait: {
        type: 'boolean',
        default: false,
        description: 'Stream subsequent replies until the ticket pauses or ends',
      },
      timeout: {
        type: 'string',
        default: '3600',
        valueHint: '<duration>',
        description: 'Maximum wait duration when --wait is set (default: 3600)',
      },
      file: {
        type: 'string',
        multiple: true,
        valueHint: '<path>',
        description: 'Attach a file path as context (repeatable)',
      },
      role: {
        type: 'string',
        valueHint: '<name>',
        description: 'Target a specific role for the reply',
      },
    },
    examples: ['superagent reply T-1234abcd "use Python 3 and add unit tests" --wait'],
  },
  retry: {
    summary: 'Retry a failed, stopped, or unplaced ticket (alias for `ticket retry`)',
    group: 'agents',
    hiddenInUsage: true,
    args: '<ticket>',
    options: {
      fresh: {
        type: 'boolean',
        default: false,
        description: 'Start a fresh session instead of resuming the previous run',
      },
      profile: {
        type: 'string',
        valueHint: '<id>',
        description: 'Switch to a specific configured executor profile for the retry',
      },
      wait: {
        type: 'boolean',
        default: false,
        description: 'Stream subsequent replies until the ticket pauses or ends',
      },
      timeout: {
        type: 'string',
        default: '3600',
        valueHint: '<duration>',
        description: 'Maximum wait duration when --wait is set (default: 3600)',
      },
    },
    examples: [
      'superagent retry T-1234abcd',
      'superagent retry T-1234abcd --fresh --wait',
      'superagent retry T-1234abcd --profile codex-default --wait',
    ],
  },
  stop: {
    summary: 'Stop active work on a ticket without closing it (alias for `ticket stop`)',
    group: 'agents',
    hiddenInUsage: true,
    args: '<ticket>',
    options: {
      reason: {
        type: 'string',
        valueHint: '<why>',
        description: 'Optional reason recorded when stopping work',
      },
      yes: {
        type: 'boolean',
        short: 'y',
        default: false,
        description: 'Skip interactive confirmation prompt',
      },
    },
    examples: ['superagent stop T-1234abcd --reason "changing approach" --yes'],
  },
  close: {
    summary: 'End a ticket and stop its active work (alias for `ticket close`)',
    group: 'agents',
    hiddenInUsage: true,
    args: '<ticket>',
    options: {
      reason: {
        type: 'string',
        valueHint: '<why>',
        description: 'Optional reason recorded when closing the ticket',
      },
      yes: {
        type: 'boolean',
        short: 'y',
        default: false,
        description: 'Skip interactive confirmation prompt',
      },
    },
    examples: ['superagent close T-1234abcd --reason "superseded" --yes'],
  },
  archive: {
    summary: 'Archive a ticket (alias for `ticket archive`)',
    group: 'agents',
    hiddenInUsage: true,
    args: '<ticket>',
    options: {
      reason: {
        type: 'string',
        valueHint: '<why>',
        description: 'Optional reason recorded when archiving the ticket',
      },
    },
    examples: ['superagent archive T-1234abcd'],
  },
  unarchive: {
    summary: 'Restore an archived ticket (alias for `ticket unarchive`)',
    group: 'agents',
    hiddenInUsage: true,
    args: '<ticket>',
    options: {},
    examples: ['superagent unarchive T-1234abcd'],
  },
  reopen: {
    summary: 'Reopen an ended or archived ticket with a new message (alias for `ticket reopen`)',
    group: 'agents',
    hiddenInUsage: true,
    args: '<ticket> <text...>',
    options: {
      wait: {
        type: 'boolean',
        default: false,
        description: 'Wait for replies after reopening the ticket',
      },
      timeout: {
        type: 'string',
        default: '3600',
        valueHint: '<duration>',
        description: 'Maximum wait duration when --wait is set (default: 3600)',
      },
    },
    examples: ['superagent reopen T-1234abcd "also handle empty input" --wait'],
  },
  messages: {
    summary: 'Show or follow messages on a ticket (alias for `ticket messages`)',
    group: 'agents',
    hiddenInUsage: true,
    args: '<ticket>',
    options: {
      follow: {
        type: 'boolean',
        default: false,
        description: 'Keep streaming new messages until interrupted or timed out',
      },
      timeout: {
        type: 'string',
        default: '3600',
        valueHint: '<duration>',
        description: 'Maximum follow duration when --follow is set (default: 3600)',
      },
    },
    examples: ['superagent messages T-1234abcd', 'superagent messages T-1234abcd --follow'],
  },
  conversation: {
    summary: 'Show, stream, or export the main session conversation',
    group: 'advanced',
    options: {
      follow: {
        type: 'boolean',
        default: false,
        description: 'Keep streaming new main-session messages',
      },
      timeout: {
        type: 'string',
        default: '3600',
        valueHint: '<duration>',
        description: 'Maximum follow duration when --follow is set (default: 3600)',
      },
      output: {
        type: 'string',
        short: 'o',
        valueHint: '<path>',
        description: 'Write the rendered Markdown transcript to a file instead of stdout',
      },
      'no-timestamps': {
        type: 'boolean',
        default: false,
        description: 'Omit message timestamps from the exported transcript',
      },
      'no-tool-summaries': {
        type: 'boolean',
        default: false,
        description: 'Omit tool and activity summaries from the exported transcript',
      },
      to: {
        type: 'string',
        valueHint: '<scope>',
        description: 'Optional conversation scope filter (e.g. main or plan:<id>)',
      },
    },
    subcommands: {
      export: {
        summary: 'Export the main session conversation transcript as Markdown',
        optionNames: ['output', 'no-timestamps', 'no-tool-summaries', 'to'],
        examples: [
          'superagent conversation export',
          'superagent conversation export --output ./conversation.md',
          'superagent conversation export --json',
        ],
      },
    },
    examples: [
      'superagent conversation',
      'superagent conversation --follow',
      'superagent conversation export --output ./conversation.md',
    ],
  },

  tickets: {
    summary: 'List tickets on the Hub (alias for `ticket list`)',
    group: 'inspect',
    hiddenInUsage: true,
    options: {
      active: {
        type: 'boolean',
        default: false,
        description: 'Show only active tickets (exclude ended and archived)',
      },
      all: {
        type: 'boolean',
        default: false,
        description: 'Include archived tickets',
      },
      project: {
        type: 'string',
        valueHint: '<name>',
        description: 'Filter tickets by project name, ID, or scope',
      },
      phase: {
        type: 'string',
        valueHint: '<phase>',
        description: 'Filter tickets by phase (comma-separated, e.g. working,person/answer)',
      },
      search: {
        type: 'string',
        valueHint: '<text>',
        description: 'Search tickets by ID, title, or short name',
      },
      limit: {
        type: 'string',
        valueHint: '<n>',
        description: 'Maximum number of tickets to return',
      },
    },
    examples: ['superagent tickets', 'superagent tickets --active --limit 20 --json'],
  },
  deliverables: {
    summary: 'List deliverables produced by tickets or plans',
    group: 'advanced',
    args: '[ticket]',
    options: {
      project: {
        type: 'string',
        valueHint: '<name>',
        description: 'Filter deliverables by project name or ID',
      },
      role: {
        type: 'string',
        valueHint: '<name>',
        description: 'Filter deliverables by role name',
      },
      kind: {
        type: 'string',
        valueHint: '<kind>',
        description:
          'Filter deliverables by kind (summary, plan_doc, pr, document, report, handoff, file, link)',
      },
      query: {
        type: 'string',
        valueHint: '<text>',
        description: 'Search deliverables by title, body, file, or link',
      },
      limit: {
        type: 'string',
        valueHint: '<n>',
        description: 'Maximum number of deliverables to return',
      },
    },
    examples: [
      'superagent deliverables',
      'superagent deliverables T-1234abcd',
      'superagent deliverables --project backend --kind pr --limit 10 --json',
    ],
  },
  status: {
    summary: 'Check Hub health and component status',
    group: 'inspect',
    options: {},
    examples: ['superagent status', 'superagent status --json'],
  },
  projects: {
    summary: 'List, add, or remove configured projects',
    group: 'inspect',
    args: '[list|add|remove]',
    options: {
      name: {
        type: 'string',
        valueHint: '<name>',
        description: 'Project name (defaults to directory or repository basename)',
      },
      kind: {
        type: 'string',
        valueHint: '<local|git>',
        description: 'Project kind (inferred from path or URL when omitted)',
      },
      'git-url': {
        type: 'string',
        valueHint: '<url>',
        description: 'Git remote URL for a git project',
      },
      branch: {
        type: 'string',
        valueHint: '<branch>',
        description: 'Default branch for a git project',
      },
      'owner-role': {
        type: 'string',
        valueHint: '<role>',
        description: 'Role that owns this project by default',
      },
      description: {
        type: 'string',
        valueHint: '<text>',
        description: 'Short description of the project',
      },
      yes: {
        type: 'boolean',
        short: 'y',
        default: false,
        description: 'Skip interactive confirmation prompt',
      },
    },
    defaultSubcommand: 'list',
    subcommands: {
      list: {
        summary: 'List configured projects (default when no subcommand is given)',
        optionNames: [],
        examples: ['superagent projects', 'superagent projects list --json'],
      },
      add: {
        summary: 'Register or replace a local or git project on the live Hub (admin)',
        args: '[<path|git-url>]',
        optionNames: ['name', 'kind', 'git-url', 'branch', 'owner-role', 'description'],
        examples: [
          'superagent projects add /path/to/repo',
          'superagent projects add . --name backend --owner-role eng',
          'superagent projects add --git-url https://github.com/org/repo.git --branch main',
        ],
      },
      remove: {
        summary: 'Remove a configured project by name or ID (admin)',
        args: '<name|id>',
        optionNames: ['yes'],
        examples: ['superagent projects remove backend --yes'],
      },
    },
    examples: [
      'superagent projects',
      'superagent projects add /path/to/repo',
      'superagent projects remove backend',
    ],
  },
  roles: {
    summary: 'List, add, or remove configured roles',
    group: 'inspect',
    args: '[list|add|remove]',
    defaultSubcommand: 'list',
    options: {
      prompt: {
        type: 'string',
        valueHint: '<text>',
        description: 'System prompt for the role',
      },
      'prompt-file': {
        type: 'string',
        valueHint: '<path>',
        description: 'Read the role system prompt from a file',
      },
      model: {
        type: 'string',
        valueHint: '<provider/model>',
        description:
          'Model identifier (e.g. anthropic/claude-sonnet-4-5; uses Hub default if omitted)',
      },
      workers: {
        type: 'string',
        valueHint: '<id1,id2>',
        description: 'Comma-separated worker profile IDs assigned to the role',
      },
      collaboration: {
        type: 'string',
        valueHint: '<solo|delegate|review>',
        description: 'Collaboration mode (default: solo)',
      },
      'thinking-level': {
        type: 'string',
        valueHint: '<level>',
        description: 'Optional thinking level for the role model',
      },
      skills: {
        type: 'string',
        valueHint: '<s1,s2>',
        description: 'Comma-separated skill names granted to the role (pass "" to clear)',
      },
      force: {
        type: 'boolean',
        default: false,
        description: 'Force removing a role even if referenced by open tickets',
      },
      yes: {
        type: 'boolean',
        short: 'y',
        default: false,
        description: 'Skip interactive confirmation prompt',
      },
    },
    subcommands: {
      list: {
        summary: 'List configured roles (default when no subcommand is given)',
        optionNames: [],
        examples: ['superagent roles', 'superagent roles list --json'],
      },
      add: {
        summary: 'Create or replace a role on the live Hub (admin)',
        args: '<name>',
        optionNames: [
          'prompt',
          'prompt-file',
          'model',
          'workers',
          'collaboration',
          'thinking-level',
          'skills',
        ],
        examples: [
          'superagent roles add reviewer --prompt "Review PRs carefully" --model anthropic/claude-sonnet-4-5',
          'superagent roles add eng --prompt-file ./eng.md --workers claude --collaboration delegate',
        ],
      },
      remove: {
        summary: 'Remove a configured role by name (admin)',
        args: '<name>',
        optionNames: ['force', 'yes'],
        examples: [
          'superagent roles remove reviewer --yes',
          'superagent roles remove reviewer --force --yes',
        ],
      },
    },
    examples: [
      'superagent roles',
      'superagent roles add reviewer --prompt "Review PRs carefully" --model anthropic/claude-sonnet-4-5',
      'superagent roles remove reviewer',
    ],
  },
  usage: {
    summary: 'Show token and cost usage overall or for a ticket',
    group: 'advanced',
    args: '[ticket]',
    options: {},
    examples: ['superagent usage', 'superagent usage T-1234abcd --json'],
  },
  metrics: {
    summary: 'Show Hub operational metrics',
    group: 'advanced',
    options: {},
    examples: ['superagent metrics', 'superagent metrics --json'],
  },
  trace: {
    summary: 'Inspect the causal event trace for a ticket, trigger, or link',
    group: 'advanced',
    args: '<ticket|trigger|link>',
    options: {},
    examples: ['superagent trace T-1234abcd'],
  },
  why: {
    summary: 'Explain why a trigger, ticket, or link was handled or ignored',
    group: 'advanced',
    args: '<trigger|ticket|link>',
    options: {},
    examples: ['superagent why T-1234abcd'],
  },
  run: {
    summary: 'Inspect a worker assignment run archive',
    group: 'advanced',
    args: '<assignment>',
    options: {},
    examples: ['superagent run A-1234abcd'],
  },

  doctor: {
    summary: 'Run Hub invariant and health checks (online or --offline)',
    group: 'admin',
    options: {
      offline: {
        type: 'boolean',
        default: false,
        description: 'Inspect the local SQLite database read-only without a running Hub',
      },
      dir: {
        type: 'string',
        valueHint: '<dir>',
        description: 'Hub data directory when using --offline',
      },
      db: {
        type: 'string',
        valueHint: '<path>',
        description: 'Explicit SQLite database path when using --offline',
      },
    },
    examples: ['superagent doctor', 'superagent doctor --offline --dir ~/.superagent --json'],
  },
  debug: {
    summary: 'Read-only diagnostic views (journal, triggers, queues, state, bundles)',
    group: 'admin',
    args: '<journal|triggers|queues|ticket|assignment|state|bundle>',
    options: {
      offline: {
        type: 'boolean',
        default: false,
        group: 'Connection & offline',
        description: 'Read local SQLite directly in read-only mode when the Hub is stopped',
      },
      dir: {
        type: 'string',
        valueHint: '<dir>',
        group: 'Connection & offline',
        description: 'Hub data directory when using --offline',
      },
      db: {
        type: 'string',
        valueHint: '<path>',
        group: 'Connection & offline',
        description: 'Explicit SQLite database path when using --offline',
      },
      kind: {
        type: 'string',
        valueHint: '<kind>',
        group: 'Filters',
        description: 'Filter journal or queue entries by exact event/effect kind',
      },
      'kind-prefix': {
        type: 'string',
        valueHint: '<prefix>',
        group: 'Filters',
        description: 'Filter journal entries whose kind starts with this prefix',
      },
      ticket: {
        type: 'string',
        valueHint: '<id>',
        group: 'Filters',
        description: 'Filter by ticket ID (journal, queues, ticket, or bundle)',
      },
      trigger: {
        type: 'string',
        valueHint: '<id>',
        group: 'Filters',
        description: 'Filter journal entries by trigger ID',
      },
      assignment: {
        type: 'string',
        valueHint: '<id>',
        group: 'Filters',
        description: 'Filter by assignment ID (journal or assignment)',
      },
      since: {
        type: 'string',
        valueHint: '<dur|time>',
        group: 'Filters',
        description:
          'Include entries since duration/time (e.g. 30m, 2h, 1d, ISO timestamp, epoch ms)',
      },
      limit: {
        type: 'string',
        valueHint: '<n>',
        group: 'Filters',
        description: 'Maximum number of records to return',
      },
      disposition: {
        type: 'string',
        valueHint: '<disp>',
        group: 'Filters',
        description: 'Filter triggers by disposition (e.g. accepted, dropped, ignored)',
      },
      source: {
        type: 'string',
        valueHint: '<source>',
        group: 'Filters',
        description: 'Filter triggers by source name (e.g. cli, github, cron)',
      },
      queue: {
        type: 'string',
        valueHint: '<effect|outbox>',
        group: 'Filters',
        description: 'Restrict `debug queues` to a specific queue',
      },
      state: {
        type: 'string',
        valueHint: '<state>',
        group: 'Filters',
        description: 'Filter `debug queues` items by state (e.g. pending, retrying, dead)',
      },
      status: {
        type: 'string',
        valueHint: '<status>',
        group: 'Filters',
        description: 'Filter `debug state` items by status',
      },
      logs: {
        type: 'string',
        valueHint: '<file>',
        group: 'Archive & bundle',
        description:
          'Read a specific archive file in `debug assignment` (e.g. stderr.log, stream.jsonl)',
      },
      tail: {
        type: 'string',
        valueHint: '<n>',
        group: 'Archive & bundle',
        description: 'Show only the last N lines when reading assignment --logs',
      },
      scope: {
        type: 'string',
        valueHint: '<scope>',
        group: 'Archive & bundle',
        description: 'Scope for `debug bundle` (e.g. hub, ticket)',
      },
      ref: {
        type: 'string',
        valueHint: '<ref>',
        group: 'Archive & bundle',
        description: 'Target reference (ticket, trigger, or link) for `debug bundle`',
      },
      format: {
        type: 'string',
        valueHint: '<markdown|json>',
        group: 'Archive & bundle',
        description: 'Output format for `debug bundle`',
      },
      out: {
        type: 'string',
        valueHint: '<path>',
        group: 'Archive & bundle',
        description: 'Write `debug bundle` output to a file path',
      },
    },
    subcommands: {
      journal: {
        summary: 'Query Hub journal events with filters',
        optionNames: [
          'kind',
          'kind-prefix',
          'ticket',
          'trigger',
          'assignment',
          'since',
          'limit',
          'offline',
          'dir',
          'db',
        ],
        examples: [
          'superagent debug journal --since 1h --limit 50',
          'superagent debug journal --ticket T-1234abcd --kind-prefix assignment.',
        ],
      },
      triggers: {
        summary: 'List recent triggers and routing dispositions',
        optionNames: ['disposition', 'source', 'since', 'limit', 'offline', 'dir', 'db'],
        examples: ['superagent debug triggers --source github --since 2h --limit 20'],
      },
      queues: {
        summary: 'Inspect pending, retrying, and dead effect/outbox queue items',
        optionNames: ['queue', 'state', 'kind', 'ticket', 'limit', 'offline', 'dir', 'db'],
        examples: [
          'superagent debug queues --state dead',
          'superagent debug queues --queue outbox',
        ],
      },
      ticket: {
        summary: 'Inspect full diagnostic snapshot of a ticket',
        args: '<ticketId>',
        optionNames: ['ticket', 'offline', 'dir', 'db'],
        examples: ['superagent debug ticket T-1234abcd --json'],
      },
      assignment: {
        summary: 'Inspect an assignment or read its archive log files',
        args: '<assignmentId>',
        optionNames: ['assignment', 'logs', 'tail', 'offline', 'dir', 'db'],
        examples: [
          'superagent debug assignment A-1234abcd',
          'superagent debug assignment A-1234abcd --logs stderr.log --tail 50',
        ],
      },
      state: {
        summary: 'Inspect Hub state tables (plans, questions, proposals, deps, kv, cron)',
        args: '<plans|questions|proposals|deps|kv|cron>',
        optionNames: ['status', 'limit', 'offline', 'dir', 'db'],
        examples: ['superagent debug state plans --limit 10'],
      },
      bundle: {
        summary: 'Generate a shareable diagnostic bundle in Markdown or JSON',
        args: '[ref]',
        optionNames: ['scope', 'ref', 'ticket', 'since', 'format', 'out', 'offline', 'dir', 'db'],
        examples: [
          'superagent debug bundle T-1234abcd --since 2h --out /tmp/debug.md',
          'superagent debug bundle --format json',
        ],
      },
    },
    examples: [
      'superagent debug journal --since 1h --limit 50',
      'superagent debug queues --state retrying',
      'superagent debug assignment A-1234abcd --logs stderr.log --tail 40',
    ],
  },
  mcp: {
    summary: 'Start read-only stdio MCP server for external coding agents',
    group: 'advanced',
    options: {
      offline: {
        type: 'boolean',
        default: false,
        description: 'Serve diagnostic tools directly from local SQLite in read-only mode',
      },
      dir: {
        type: 'string',
        valueHint: '<dir>',
        description: 'Hub data directory when using --offline',
      },
      db: {
        type: 'string',
        valueHint: '<path>',
        description: 'Explicit SQLite database path when using --offline',
      },
    },
    examples: ['superagent mcp --hub http://localhost:8787 --token <readonly-token>'],
  },
  plugin: {
    summary: 'Manage, authenticate, and self-check sa-ext/v1 plugins',
    group: 'admin',
    args: '<list|install|setup|update|remove|reload|logs|test|auth>',
    options: {
      local: {
        type: 'boolean',
        default: false,
        group: 'Paths & installation',
        description:
          'Operate on local disk plugins directory instead of routing through the configured Hub',
      },
      dir: {
        type: 'string',
        valueHint: '<dir>',
        group: 'Paths & installation',
        description:
          'Local Hub data directory whose plugins/ folder is managed (implies local mode; default: ~/.superagent)',
      },
      link: {
        type: 'boolean',
        default: false,
        group: 'Paths & installation',
        description: 'Install a local directory plugin as a live link pointer instead of copying',
      },
      force: {
        type: 'boolean',
        default: false,
        group: 'Paths & installation',
        description: 'Overwrite an existing installation or force removal',
      },
      ref: {
        type: 'string',
        valueHint: '<ref>',
        group: 'Paths & installation',
        description: 'Git branch, tag, or version ref when installing or updating',
      },
      source: {
        type: 'string',
        valueHint: '<src>',
        group: 'Paths & installation',
        description: 'Override the package source URL or path during `plugin update`',
      },
      yes: {
        type: 'boolean',
        short: 'y',
        default: false,
        group: 'Setup & execution',
        description: 'Approve and execute declared prerequisite/setup commands without prompting',
      },
      'run-prerequisites': {
        type: 'boolean',
        default: false,
        group: 'Setup & execution',
        description: 'Run declared prerequisite installation commands during install/setup/update',
      },
      'skip-setup': {
        type: 'boolean',
        default: false,
        group: 'Setup & execution',
        description: 'Skip running declared setup steps during install/setup/update',
      },
      tail: {
        type: 'string',
        valueHint: '<bytes>',
        group: 'Setup & execution',
        description: 'Show only the trailing N bytes of install logs in `plugin logs`',
      },
      timeout: {
        type: 'string',
        valueHint: '<dur>',
        group: 'Setup & execution',
        description: 'Timeout duration for `plugin test` or `plugin auth` (e.g. 15s, 5m)',
      },
      mode: {
        type: 'string',
        valueHint: '<mode>',
        group: 'Authentication',
        description: 'Preferred auth mode (device_code, browser_redirect, external_cli)',
      },
      session: {
        type: 'string',
        valueHint: '<sessionId>',
        group: 'Authentication',
        description:
          'Resume polling an existing authorization session instead of starting a new one (always polls until completion)',
      },
      logout: {
        type: 'boolean',
        default: false,
        group: 'Authentication',
        description: 'Clear stored authentication credentials for the integration',
      },
      wait: {
        type: 'boolean',
        default: false,
        group: 'Authentication',
        description: 'Poll until authorization completes even when --json is set',
      },
    },
    subcommands: {
      list: {
        summary: 'List installed plugins and prerequisite status',
        optionNames: ['local', 'dir'],
        examples: [
          'superagent plugin list',
          'superagent plugin list --local --dir ~/.superagent',
          'superagent plugin list --json',
        ],
      },
      install: {
        summary: 'Install a plugin from a local directory, .tgz, github:, or npm: source',
        args: '<src>',
        optionNames: [
          'local',
          'dir',
          'link',
          'force',
          'yes',
          'run-prerequisites',
          'skip-setup',
          'ref',
        ],
        examples: [
          'superagent plugin install github:org/repo --ref v1.0.0 --yes',
          'superagent plugin install ./plugins/github --link --local --yes',
        ],
      },
      setup: {
        summary: 'Run declared setup steps and prerequisites for an installed plugin',
        args: '<id>',
        optionNames: ['local', 'dir', 'yes', 'run-prerequisites', 'skip-setup'],
        examples: ['superagent plugin setup github --yes'],
      },
      update: {
        summary: 'Update an installed plugin',
        args: '<id>',
        optionNames: ['source', 'ref', 'local', 'dir', 'yes', 'run-prerequisites', 'skip-setup'],
        examples: ['superagent plugin update github --ref v1.2.0 --yes'],
      },
      remove: {
        summary: 'Uninstall a plugin',
        args: '<id>',
        optionNames: ['local', 'dir', 'force', 'yes'],
        examples: ['superagent plugin remove github --yes'],
      },
      reload: {
        summary: 'Hot-reload a plugin on the running Hub',
        args: '<id>',
        optionNames: [],
        examples: ['superagent plugin reload github'],
      },
      logs: {
        summary: 'Read install/setup logs for a plugin',
        args: '<id>',
        optionNames: ['local', 'dir', 'tail'],
        examples: ['superagent plugin logs github --tail 4096'],
      },
      test: {
        summary: 'Run sa-ext/v1 initialize and health/check conformance test against a plugin',
        args: '<dirOrId>',
        optionNames: ['dir', 'timeout'],
        examples: ['superagent plugin test ./plugins/github --timeout 15s'],
      },
      auth: {
        summary: 'Authenticate or log out a plugin integration on the Hub',
        args: '<integrationId>',
        optionNames: ['mode', 'session', 'logout', 'wait', 'timeout'],
        examples: [
          'superagent plugin auth github-main',
          'superagent plugin auth github-main --session <sessionId> --wait',
          'superagent plugin auth github-main --logout',
        ],
      },
    },
    examples: [
      'superagent plugin list',
      'superagent plugin install github:org/repo --yes',
      'superagent plugin install ./plugins/github --link --local --yes',
      'superagent plugin auth github-main',
    ],
  },
  integrations: {
    summary: 'Manage Hub integrations (list, save, delete, test, sync, auth)',
    group: 'admin',
    args: '[list|save|delete|test|sync|auth]',
    defaultSubcommand: 'list',
    options: {
      file: {
        type: 'string',
        valueHint: '<path>',
        group: 'Configuration',
        description: 'Path to a JSON or YAML file containing an integration config object',
      },
      kind: {
        type: 'string',
        valueHint: '<plugin|mcp>',
        group: 'Configuration',
        description: 'Integration kind (e.g. plugin or mcp)',
      },
      name: {
        type: 'string',
        valueHint: '<name>',
        group: 'Configuration',
        description: 'Human-readable display name for the integration',
      },
      settings: {
        type: 'string',
        valueHint: '<json>',
        group: 'Configuration',
        description: 'JSON object for integration settings',
      },
      enabled: {
        type: 'boolean',
        default: false,
        group: 'Configuration',
        description: 'Enable the integration when saving',
      },
      disabled: {
        type: 'boolean',
        default: false,
        group: 'Configuration',
        description: 'Disable the integration when saving',
      },
      'rename-from': {
        type: 'string',
        valueHint: '<id>',
        group: 'Configuration',
        description: 'Existing integration ID to rename from when saving',
      },
      'clear-secrets': {
        type: 'string',
        valueHint: '<k1,k2>',
        group: 'Configuration',
        description: 'Comma-separated secret keys to clear when saving or testing',
      },
      force: {
        type: 'boolean',
        default: false,
        group: 'Configuration',
        description: 'Force deleting an integration even if active watches reference it',
      },
      yes: {
        type: 'boolean',
        short: 'y',
        default: false,
        group: 'Configuration',
        description: 'Skip interactive confirmation prompt',
      },
      mode: {
        type: 'string',
        valueHint: '<mode>',
        group: 'Authentication',
        description: 'Preferred auth mode (device_code, browser_redirect, external_cli)',
      },
      session: {
        type: 'string',
        valueHint: '<sessionId>',
        group: 'Authentication',
        description:
          'Resume polling an existing authorization session instead of starting a new one',
      },
      logout: {
        type: 'boolean',
        default: false,
        group: 'Authentication',
        description: 'Clear stored authentication credentials for the integration',
      },
      wait: {
        type: 'boolean',
        default: false,
        group: 'Authentication',
        description: 'Poll until authorization completes even when --json is set',
      },
      timeout: {
        type: 'string',
        valueHint: '<dur>',
        group: 'Authentication',
        description: 'Timeout duration for `integrations auth` (e.g. 60s, 5m)',
      },
    },
    subcommands: {
      list: {
        summary: 'List configured Hub integrations and runtime status (default)',
        optionNames: [],
        examples: ['superagent integrations', 'superagent integrations list --json'],
      },
      save: {
        summary: 'Create or update a Hub integration (admin)',
        args: '[<id>]',
        optionNames: [
          'file',
          'kind',
          'name',
          'settings',
          'enabled',
          'disabled',
          'rename-from',
          'clear-secrets',
        ],
        examples: [
          'superagent integrations save github-main --kind plugin --settings \'{"command":"node","args":["./index.mjs"]}\'',
          'superagent integrations save --file ./integration.yaml',
        ],
      },
      delete: {
        summary: 'Delete a Hub integration by ID (admin)',
        args: '<id>',
        optionNames: ['force', 'yes'],
        examples: [
          'superagent integrations delete github-main',
          'superagent integrations delete github-main --yes',
        ],
      },
      test: {
        summary: 'Run a connection/health test for a saved or candidate integration (admin)',
        args: '[<id>]',
        optionNames: ['file', 'clear-secrets'],
        examples: [
          'superagent integrations test github-main',
          'superagent integrations test --file ./integration.yaml',
        ],
      },
      sync: {
        summary: 'Refresh integration state and poll watches on the Hub (admin)',
        args: '[<id>]',
        optionNames: [],
        examples: ['superagent integrations sync', 'superagent integrations sync github-main'],
      },
      auth: {
        summary: 'Authenticate or log out an integration on the Hub (admin)',
        args: '<integrationId>',
        optionNames: ['mode', 'session', 'logout', 'wait', 'timeout'],
        examples: [
          'superagent integrations auth github-main',
          'superagent integrations auth github-main --logout',
        ],
      },
    },
    examples: [
      'superagent integrations list',
      'superagent integrations test github-main',
      'superagent integrations sync',
      'superagent integrations auth github-main',
    ],
  },
  cron: {
    summary: 'Manage scheduled Hub cron jobs (list, save, delete, run)',
    group: 'admin',
    args: '[list|save|delete|run]',
    defaultSubcommand: 'list',
    options: {
      file: {
        type: 'string',
        valueHint: '<path>',
        group: 'Job configuration',
        description: 'Path to a JSON or YAML file containing a cron job definition',
      },
      cron: {
        type: 'string',
        valueHint: '<expr>',
        group: 'Schedule',
        description: '5-field cron expression (e.g. "0 9 * * 1-5")',
      },
      at: {
        type: 'string',
        valueHint: '<HH:MM,...>',
        group: 'Schedule',
        description: 'Comma-separated daily HH:MM trigger times',
      },
      every: {
        type: 'string',
        valueHint: '<dur>',
        group: 'Schedule',
        description: 'Fixed repeat interval (e.g. 30s, 5m, 1h, or milliseconds)',
      },
      weekdays: {
        type: 'string',
        valueHint: '<0-6,...>',
        group: 'Schedule',
        description: 'Comma-separated weekday numbers (0=Sun..6=Sat)',
      },
      timezone: {
        type: 'string',
        valueHint: '<tz>',
        group: 'Schedule',
        description: 'IANA timezone for schedule evaluation (e.g. UTC, America/Los_Angeles)',
      },
      prompt: {
        type: 'string',
        valueHint: '<text>',
        group: 'Job configuration',
        description: 'Prompt text sent when the cron job triggers',
      },
      role: {
        type: 'string',
        valueHint: '<role>',
        group: 'Job configuration',
        description: 'Optional role name assigned to the cron job',
      },
      project: {
        type: 'string',
        valueHint: '<name>',
        group: 'Job configuration',
        description: 'Optional project name for the cron job',
      },
      'ticket-mode': {
        type: 'string',
        valueHint: '<per_run|long_lived>',
        group: 'Job configuration',
        description: 'Whether each run creates a new ticket (per_run) or reuses one (long_lived)',
      },
      target: {
        type: 'string',
        valueHint: '<ticket|main|plan>',
        group: 'Job configuration',
        description: 'Target session kind when the cron job fires',
      },
      plan: {
        type: 'string',
        valueHint: '<id>',
        group: 'Job configuration',
        description: 'Plan ID (e.g. 1 or P-1) when --target plan is used',
      },
      enabled: {
        type: 'boolean',
        default: false,
        group: 'Job configuration',
        description: 'Enable the cron job when saving',
      },
      disabled: {
        type: 'boolean',
        default: false,
        group: 'Job configuration',
        description: 'Disable the cron job when saving',
      },
      'rename-from': {
        type: 'string',
        valueHint: '<job>',
        group: 'Job configuration',
        description: 'Existing cron job name to rename from when saving',
      },
      yes: {
        type: 'boolean',
        short: 'y',
        default: false,
        group: 'Job configuration',
        description: 'Skip interactive confirmation prompt',
      },
    },
    subcommands: {
      list: {
        summary: 'List configured cron jobs and next scheduled runs (default)',
        optionNames: [],
        examples: ['superagent cron', 'superagent cron list --json'],
      },
      save: {
        summary: 'Create or update a scheduled cron job on the Hub (admin)',
        args: '[<job>]',
        optionNames: [
          'file',
          'cron',
          'at',
          'every',
          'weekdays',
          'timezone',
          'prompt',
          'role',
          'project',
          'ticket-mode',
          'target',
          'plan',
          'enabled',
          'disabled',
          'rename-from',
        ],
        examples: [
          'superagent cron save nightly-check --cron "0 2 * * *" --prompt "Run nightly checks"',
          'superagent cron save --file ./cron-job.yaml',
        ],
      },
      delete: {
        summary: 'Delete a cron job by name (admin)',
        args: '<job>',
        optionNames: ['yes'],
        examples: [
          'superagent cron delete nightly-check',
          'superagent cron delete nightly-check --yes',
        ],
      },
      run: {
        summary: 'Trigger a configured cron job immediately (admin)',
        args: '<job>',
        optionNames: [],
        examples: ['superagent cron run nightly-check'],
      },
    },
    examples: [
      'superagent cron list',
      'superagent cron save nightly-check --cron "0 2 * * *" --prompt "Run nightly checks"',
      'superagent cron run nightly-check',
    ],
  },
  hooks: {
    summary: 'Manage lifecycle hooks and inspect or retry hook runs',
    group: 'admin',
    args: '[list|save|delete|runs|logs|retry]',
    defaultSubcommand: 'list',
    options: {
      file: {
        type: 'string',
        valueHint: '<path>',
        group: 'Hook configuration',
        description: 'Path to a JSON or YAML file containing a hook definition',
      },
      name: {
        type: 'string',
        valueHint: '<name>',
        group: 'Hook configuration',
        description: 'Human-readable display name for the hook',
      },
      scope: {
        type: 'string',
        valueHint: '<global|project>',
        group: 'Hook configuration',
        description: 'Hook scope (global or project)',
      },
      project: {
        type: 'string',
        valueHint: '<name>',
        group: 'Hook configuration',
        description: 'Project name or ID to bind or filter by',
      },
      on: {
        type: 'string',
        valueHint: '<e1,e2>',
        group: 'Hook configuration',
        description: 'Comma-separated lifecycle events (e.g. plan.completed,plan.cancelled)',
      },
      command: {
        type: 'string',
        valueHint: '<cmd>',
        group: 'Hook configuration',
        description: 'Shell command executed when the hook triggers',
      },
      cwd: {
        type: 'string',
        valueHint: '<dir>',
        group: 'Hook configuration',
        description: 'Working directory for the command (project, hub_dir, or absolute path)',
      },
      timeout: {
        type: 'string',
        valueHint: '<dur>',
        group: 'Hook configuration',
        description: 'Command execution timeout (e.g. 30s, 2m)',
      },
      priority: {
        type: 'string',
        valueHint: '<n>',
        group: 'Hook configuration',
        description: 'Execution priority integer (lower runs earlier; default: 100)',
      },
      visibility: {
        type: 'string',
        valueHint: '<silent|summary|on_failure>',
        group: 'Hook configuration',
        description: 'How hook output is reported in the timeline',
      },
      enabled: {
        type: 'boolean',
        default: false,
        group: 'Hook configuration',
        description: 'Enable the hook when saving',
      },
      disabled: {
        type: 'boolean',
        default: false,
        group: 'Hook configuration',
        description: 'Disable the hook when saving',
      },
      'rename-from': {
        type: 'string',
        valueHint: '<id>',
        group: 'Hook configuration',
        description: 'Existing hook ID to rename from when saving',
      },
      yes: {
        type: 'boolean',
        short: 'y',
        default: false,
        group: 'Hook configuration',
        description: 'Skip interactive confirmation prompt',
      },
      plan: {
        type: 'string',
        valueHint: '<id>',
        group: 'Runs & logs',
        description: 'Filter hook runs by plan ID (e.g. 1 or P-1)',
      },
      hook: {
        type: 'string',
        valueHint: '<id>',
        group: 'Runs & logs',
        description: 'Filter hook runs by hook ID',
      },
      status: {
        type: 'string',
        valueHint: '<status>',
        group: 'Runs & logs',
        description:
          'Filter hook runs by status (pending, running, succeeded, failed, timed_out, skipped)',
      },
      limit: {
        type: 'string',
        valueHint: '<n>',
        group: 'Runs & logs',
        description: 'Maximum number of hook runs to return',
      },
      tail: {
        type: 'string',
        valueHint: '<bytes>',
        group: 'Runs & logs',
        description: 'Show only the trailing N bytes of hook run logs',
      },
    },
    subcommands: {
      list: {
        summary: 'List configured lifecycle hooks (default)',
        optionNames: ['project'],
        examples: ['superagent hooks', 'superagent hooks list --project demo --json'],
      },
      save: {
        summary: 'Create or update a lifecycle hook on the Hub (admin)',
        args: '[<id>]',
        optionNames: [
          'file',
          'name',
          'scope',
          'project',
          'on',
          'command',
          'cwd',
          'timeout',
          'priority',
          'visibility',
          'enabled',
          'disabled',
          'rename-from',
        ],
        examples: [
          'superagent hooks save notify-done --scope global --on plan.completed --command "echo done"',
          'superagent hooks save --file ./hook.yaml',
        ],
      },
      delete: {
        summary: 'Delete a configured hook by ID (admin)',
        args: '<id>',
        optionNames: ['yes'],
        examples: [
          'superagent hooks delete notify-done',
          'superagent hooks delete notify-done --yes',
        ],
      },
      runs: {
        summary: 'List recent lifecycle hook execution runs',
        optionNames: ['plan', 'hook', 'project', 'status', 'limit'],
        examples: ['superagent hooks runs --status failed --limit 20'],
      },
      logs: {
        summary: 'Read captured output logs for a hook run',
        args: '<runId>',
        optionNames: ['tail'],
        examples: ['superagent hooks logs HR-1234abcd --tail 4096'],
      },
      retry: {
        summary: 'Retry a finished lifecycle hook run',
        args: '<runId>',
        optionNames: [],
        examples: ['superagent hooks retry HR-1234abcd'],
      },
    },
    examples: [
      'superagent hooks list',
      'superagent hooks runs --limit 20',
      'superagent hooks logs HR-1234abcd',
      'superagent hooks retry HR-1234abcd',
    ],
  },
  pause: {
    summary: 'Pause Hub execution for all users (admin)',
    group: 'advanced',
    options: {
      reason: {
        type: 'string',
        valueHint: '<why>',
        description: 'Optional reason recorded for pausing the Hub',
      },
      yes: {
        type: 'boolean',
        short: 'y',
        default: false,
        description: 'Skip interactive confirmation prompt',
      },
    },
    examples: ['superagent pause --reason "maintenance" --yes'],
  },
  resume: {
    summary: 'Resume paused Hub execution (admin)',
    group: 'advanced',
    options: {},
    examples: ['superagent resume'],
  },
  user: {
    summary: 'Add a Hub user or rotate an existing token (admin)',
    group: 'advanced',
    args: 'add <login>',
    options: {
      admin: {
        type: 'boolean',
        default: false,
        description: 'Grant admin privileges to the user',
      },
      'readonly-debug': {
        type: 'boolean',
        default: false,
        description: 'Issue a read-only diagnostic token restricted to debug/status endpoints',
      },
      rotate: {
        type: 'boolean',
        default: false,
        description: 'Rotate the token if the user already exists',
      },
    },
    subcommands: {
      add: {
        summary: 'Create a user or rotate their bearer token (admin)',
        args: '<login>',
        optionNames: ['admin', 'readonly-debug', 'rotate'],
        examples: [
          'superagent user add alice --admin',
          'superagent user add ci-bot --readonly-debug',
        ],
      },
    },
    examples: ['superagent user add alice --admin', 'superagent user add ci --readonly-debug'],
  },

  feedback: {
    summary: 'Label a routing decision for policy evaluation',
    group: 'advanced',
    args: '<ref> <correct|false_wake|missed_wake|bad_output>',
    options: {
      reason: {
        type: 'string',
        valueHint: '<why>',
        description: 'Optional note explaining the feedback label',
      },
    },
    examples: ['superagent feedback T-1234abcd false_wake --reason "bot comment"'],
  },
  replay: {
    summary: 'Replay past decisions against a policy and check regressions',
    group: 'advanced',
    options: {
      policy: {
        type: 'string',
        valueHint: '<rules.yaml>',
        description: 'Path to a candidate rules.yaml policy file',
      },
    },
    examples: ['superagent replay --policy ./rules.yaml'],
  },
  decide: {
    summary: 'Record a standing human ruling in the decision log',
    group: 'advanced',
    args: '<topic> <quote...>',
    options: {
      kind: {
        type: 'string',
        valueHint: '<decided|wont_do>',
        description: 'Ruling kind (decided or wont_do)',
      },
      scope: {
        type: 'string',
        valueHint: '<scope>',
        description: 'Optional project or scope this ruling applies to',
      },
      ticket: {
        type: 'string',
        valueHint: '<id>',
        description: 'Optional ticket ID linked to this ruling',
      },
    },
    examples: ['superagent decide auth "always use short-lived tokens" --kind decided'],
  },
  decisions: {
    summary: 'List recorded standing rulings',
    group: 'advanced',
    options: {
      scope: {
        type: 'string',
        valueHint: '<scope>',
        description: 'Filter rulings by scope',
      },
      topic: {
        type: 'string',
        valueHint: '<query>',
        description: 'Filter rulings by topic',
      },
    },
    examples: ['superagent decisions --scope backend'],
  },
  open: {
    summary:
      'Open a ticket, plan, question, thread, settings page, or new-task dialog in SuperAgent desktop',
    group: 'advanced',
    args: '<superagent://...|ticket <id>|plan <id|slug>|question <id>|thread <id>|settings [section]|new [prompt...]>',
    options: {
      project: {
        type: 'string',
        valueHint: '<name>',
        description: 'Target registered project when opening `new`',
      },
      scope: {
        type: 'string',
        valueHint: '<project>',
        description: 'Alias for --project when opening `new`',
      },
      branch: {
        type: 'string',
        valueHint: '<name>',
        description: 'Target Git branch when opening `new`',
      },
      prompt: {
        type: 'string',
        valueHint: '<text>',
        description: 'Prefilled task prompt when opening `new`',
      },
      issue: {
        type: 'string',
        valueHint: '<ref>',
        description: 'External issue reference when opening `new`',
      },
    },
    examples: [
      'superagent open ticket T-1234abcd',
      'superagent open plan 12',
      'superagent open settings providers',
      'superagent open new --project web --branch main --prompt "Fix failing tests"',
      'superagent open superagent://ticket/T-1234abcd',
    ],
  },
  help: {
    summary: 'Show CLI help for all commands or a specific command',
    group: 'getting_started',
    args: '[command] [subcommand]',
    hiddenInUsage: true,
    options: {
      all: {
        type: 'boolean',
        default: false,
        description: 'Include advanced and policy commands in the top-level listing',
      },
    },
    examples: ['superagent help', 'superagent help --all', 'superagent help debug journal'],
  },
}

function formatOptionLabel(name: string, def: OptionDef): string {
  const flag = def.short ? `--${name}, -${def.short}` : `--${name}`
  if (def.type === 'string') return `${flag} ${def.valueHint ?? `<${name}>`}`
  return flag
}

function formatAlignedRows(rows: [string, string][], indent = '  ', minPad = 24): string[] {
  const maxLeft = rows.reduce((m, [l]) => Math.max(m, l.length), 0)
  const width = Math.min(Math.max(maxLeft + 2, minPad), 36)
  return rows.flatMap(([left, right]) => {
    if (left.length + 2 <= width) {
      return [`${indent}${left.padEnd(width)}${right}`]
    }
    return [`${indent}${left}`, `${indent}${' '.repeat(width)}${right}`]
  })
}

function buildTopLevelUsage(includeAdvanced: boolean): string {
  const lines: string[] = ['usage: superagent <command> [options]']
  for (const group of GROUP_META) {
    if (group.advancedOnly && !includeAdvanced) continue
    const entries = Object.entries(COMMAND_REGISTRY).filter(
      ([, def]) => def.group === group.id && !def.hiddenInUsage,
    )
    if (entries.length === 0) continue
    lines.push('')
    lines.push(`${group.title}:`)
    const rows: [string, string][] = entries.map(([name, def]) => [
      def.args ? `${name} ${def.args}` : name,
      def.usageSummary ?? def.summary,
    ])
    lines.push(...formatAlignedRows(rows, '  ', 26))
  }
  lines.push('')
  if (!includeAdvanced) {
    lines.push(
      'Run `superagent help --all` for diagnostic/policy commands, or `superagent <cmd> --help`.',
    )
  } else {
    lines.push('Run `superagent <cmd> [subcommand] --help` for detailed options and examples.')
  }
  lines.push('Global flags: --hub <url> --token <token> --json --version --help')
  return lines.join('\n')
}

export const USAGE = buildTopLevelUsage(false)
export const USAGE_ALL = buildTopLevelUsage(true)

function renderOptionSections(optionEntries: [string, OptionDef][]): string[] {
  if (optionEntries.length === 0) return []
  const grouped = new Map<string, [string, OptionDef][]>()
  for (const entry of optionEntries) {
    const key = entry[1].group ?? 'Options'
    const bucket = grouped.get(key) ?? []
    bucket.push(entry)
    grouped.set(key, bucket)
  }
  const lines: string[] = []
  for (const [title, entries] of grouped) {
    lines.push('')
    lines.push(`${title}:`)
    const rows: [string, string][] = entries.map(([name, def]) => [
      formatOptionLabel(name, def),
      def.description,
    ])
    lines.push(...formatAlignedRows(rows, '  ', 24))
  }
  return lines
}

function renderGlobalOptions(): string[] {
  const rows: [string, string][] = Object.entries(GLOBAL_OPTION_DEFS).map(([name, def]) => [
    formatOptionLabel(name, def),
    def.description,
  ])
  return ['', 'Global options:', ...formatAlignedRows(rows, '  ', 24)]
}

export function commandUsage(cmd?: string, subcmd?: string): string {
  if (!cmd || !(cmd in COMMAND_REGISTRY)) return USAGE
  const def = COMMAND_REGISTRY[cmd]
  const sub = subcmd && def.subcommands ? def.subcommands[subcmd] : undefined

  if (sub && subcmd) {
    const synopsisParts = ['usage: superagent', cmd, subcmd]
    if (sub.args) synopsisParts.push(sub.args)
    synopsisParts.push('[options]')
    const lines: string[] = [synopsisParts.join(' '), '', sub.summary]
    const allowed = sub.optionNames ?? Object.keys(def.options)
    const optionEntries = allowed
      .filter((name) => name in def.options)
      .map((name): [string, OptionDef] => [name, def.options[name]])
    lines.push(...renderOptionSections(optionEntries))
    lines.push(...renderGlobalOptions())
    if (sub.examples?.length) {
      lines.push('')
      lines.push('Examples:')
      for (const ex of sub.examples) lines.push(`  ${ex}`)
    }
    return lines.join('\n')
  }

  const synopsisParts = ['usage: superagent', cmd]
  if (def.args) synopsisParts.push(def.args)
  if (Object.keys(def.options).length > 0 || cmd !== 'help') synopsisParts.push('[options]')
  const lines: string[] = [synopsisParts.join(' '), '', def.summary]

  if (def.subcommands && Object.keys(def.subcommands).length > 0) {
    lines.push('')
    lines.push('Subcommands:')
    const subRows: [string, string][] = Object.entries(def.subcommands).map(([name, s]) => [
      s.args ? `${name} ${s.args}` : name,
      s.summary,
    ])
    lines.push(...formatAlignedRows(subRows, '  ', 24))
  }

  lines.push(...renderOptionSections(Object.entries(def.options)))
  lines.push(...renderGlobalOptions())

  if (def.examples?.length) {
    lines.push('')
    lines.push('Examples:')
    for (const ex of def.examples) lines.push(`  ${ex}`)
  }
  return lines.join('\n')
}

type ParseOptionSpec = {
  type: 'string' | 'boolean'
  short?: string
  default?: string | boolean
  multiple?: boolean
}

function toParseOptions(defs: Record<string, OptionDef>): Record<string, ParseOptionSpec> {
  const out: Record<string, ParseOptionSpec> = {}
  for (const [name, def] of Object.entries(defs)) {
    out[name] = {
      type: def.type,
      ...(def.short !== undefined ? { short: def.short } : {}),
      ...(def.default !== undefined ? { default: def.default } : {}),
      ...(def.multiple ? { multiple: true } : {}),
    }
  }
  return out
}

const GLOBAL_PARSE_OPTIONS = toParseOptions(GLOBAL_OPTION_DEFS)

const VALUE_FLAGS_BEFORE_CMD = new Set(['--hub', '--token', '--dir', '--port'])

function normalizeTokenArgs(argv: string[]): string[] {
  // Tokens and API keys may start with '-', which parseArgs would refuse as the value of
  // `--token <value>` or `--api-key <value>`; the next argument is always the secret value.
  // Stop at `--` so positional arguments after the end-of-options marker are never rewritten.
  const secretFlags = new Set(['--token', '--api-key'])
  const out: string[] = []
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    if (a === '--') {
      out.push(...argv.slice(i))
      break
    }
    if (secretFlags.has(a) && i + 1 < argv.length) {
      out.push(`${a}=${argv[i + 1]}`)
      i++
      continue
    }
    out.push(a)
  }
  return out
}

function peekCommandNormalized(args: string[]): { cmd?: string; subcmd?: string } {
  let cmd: string | undefined
  let cmdValueFlags = VALUE_FLAGS_BEFORE_CMD
  for (let i = 0; i < args.length; i++) {
    const a = args[i]
    if (a === '--') {
      if (!cmd) return { cmd: args[i + 1], subcmd: args[i + 2] }
      return { cmd, subcmd: args[i + 1] }
    }
    if (a.startsWith('-')) {
      const eq = a.indexOf('=')
      const flag = eq >= 0 ? a.slice(0, eq) : a
      if (eq < 0 && cmdValueFlags.has(flag)) i++
      continue
    }
    if (!cmd) {
      cmd = a
      if (cmd in COMMAND_REGISTRY) {
        const def = COMMAND_REGISTRY[cmd]
        const flags = new Set<string>(['--hub', '--token'])
        for (const [optName, optDef] of Object.entries(def.options)) {
          if (optDef.type === 'string') {
            flags.add(`--${optName}`)
            if (optDef.short) flags.add(`-${optDef.short}`)
          }
        }
        cmdValueFlags = flags
      }
      continue
    }
    return { cmd, subcmd: a }
  }
  return { cmd }
}

export function peekCommand(argv: string[]): { cmd?: string; subcmd?: string } {
  return peekCommandNormalized(normalizeTokenArgs(argv))
}

export interface Opts {
  hub?: string
  token?: string
  json: boolean
  help: boolean
  version: boolean
  wait: boolean
  follow: boolean
  timeout?: string
  reason?: string
  policy?: string
  kind?: string
  scope?: string
  ticket?: string
  topic?: string
  admin?: string | boolean
  rotate: boolean
  dir?: string
  port?: string
  force: boolean
  'no-start': boolean
  'no-project': boolean
  link: boolean
  yes: boolean
  'run-prerequisites': boolean
  'skip-setup': boolean
  all: boolean
  'token-stdin': boolean
  'readonly-debug': boolean
  'kind-prefix'?: string
  trigger?: string
  assignment?: string
  since?: string
  limit?: string
  disposition?: string
  source?: string
  queue?: string
  state?: string
  status?: string
  logs?: string
  tail?: string
  ref?: string
  mode?: string
  session?: string
  logout: boolean
  format?: string
  out?: string
  offline: boolean
  db?: string
  // projects add
  name?: string
  'git-url'?: string
  branch?: string
  'owner-role'?: string
  description?: string
  // ask / reply targeting & attachments
  to?: string
  plan?: string
  'main-session': boolean
  file?: string[]
  role?: string
  // ticket & deliverable filtering
  phase?: string
  project?: string
  search?: string
  query?: string
  active: boolean
  // ticket retry
  fresh: boolean
  profile?: string
  // ticket checkpoints diff
  diff?: string
  // plan execution / lifecycle
  after?: string
  steps?: string
  tickets?: string
  'stop-running': boolean
  'write-to-project': boolean
  // question answering
  option?: string
  text?: string
  item?: string
  answers?: string
  // roles add
  prompt?: string
  'prompt-file'?: string
  model?: string
  workers?: string
  collaboration?: string
  'thinking-level'?: string
  skills?: string
  // internal metadata: option names explicitly passed on the command line (not defaults)
  explicitOptions?: ReadonlySet<string>
  // setup
  provider?: string
  'api-key'?: string
  'api-key-stdin': boolean
  'base-url'?: string
  api?: string
  'skip-agents': boolean
  'agents-only': boolean
  // plugin local override & automation commands (integrations, cron, hooks)
  local: boolean
  enabled: boolean
  disabled: boolean
  settings?: string
  'rename-from'?: string
  'clear-secrets'?: string
  cron?: string
  at?: string
  every?: string
  weekdays?: string
  timezone?: string
  'ticket-mode'?: string
  target?: string
  on?: string
  command?: string
  cwd?: string
  priority?: string
  visibility?: string
  hook?: string
  // external issues
  issue?: string
  refresh: boolean
  backlog: boolean
  // transcript export
  output?: string
  'no-timestamps': boolean
  'no-tool-summaries': boolean
  // desktop deep-link handoff
  desktop: boolean
}

export function parse(argv: string[]): { values: Opts; positionals: string[]; cmd?: string } {
  const args = normalizeTokenArgs(argv)
  const { cmd, subcmd } = peekCommandNormalized(args)
  let cmdOpts: Record<string, ParseOptionSpec> = {}
  if (cmd && cmd in COMMAND_REGISTRY) {
    const def = COMMAND_REGISTRY[cmd]
    const effectiveSubcmd = subcmd ?? def.defaultSubcommand
    const sub = effectiveSubcmd && def.subcommands ? def.subcommands[effectiveSubcmd] : undefined
    if (sub?.optionNames) {
      const allowedDefs: Record<string, OptionDef> = {}
      for (const name of sub.optionNames) {
        if (name in def.options) allowedDefs[name] = def.options[name]
      }
      cmdOpts = toParseOptions(allowedDefs)
    } else {
      cmdOpts = toParseOptions(def.options)
    }
  }
  const options = { ...GLOBAL_PARSE_OPTIONS, ...cmdOpts }
  try {
    const parsed = parseArgs({
      args,
      options,
      allowPositionals: true,
      tokens: true,
    })
    const explicitOptions = new Set<string>()
    for (const tok of parsed.tokens) {
      if (tok.kind === 'option') explicitOptions.add(tok.name)
    }
    const v = parsed.values as Record<string, unknown>
    return {
      cmd,
      positionals: parsed.positionals,
      values: {
        hub: typeof v.hub === 'string' ? v.hub : undefined,
        token: typeof v.token === 'string' ? v.token : undefined,
        json: Boolean(v.json),
        help: Boolean(v.help),
        version: Boolean(v.version),
        wait: Boolean(v.wait),
        follow: Boolean(v.follow),
        timeout: typeof v.timeout === 'string' ? v.timeout : undefined,
        reason: typeof v.reason === 'string' ? v.reason : undefined,
        policy: typeof v.policy === 'string' ? v.policy : undefined,
        kind: typeof v.kind === 'string' ? v.kind : undefined,
        scope: typeof v.scope === 'string' ? v.scope : undefined,
        ticket: typeof v.ticket === 'string' ? v.ticket : undefined,
        topic: typeof v.topic === 'string' ? v.topic : undefined,
        admin: typeof v.admin === 'string' || typeof v.admin === 'boolean' ? v.admin : undefined,
        rotate: Boolean(v.rotate),
        dir: typeof v.dir === 'string' ? v.dir : undefined,
        port: typeof v.port === 'string' ? v.port : undefined,
        force: Boolean(v.force),
        'no-start': Boolean(v['no-start']),
        'no-project': Boolean(v['no-project']),
        link: Boolean(v.link),
        yes: Boolean(v.yes),
        'run-prerequisites': Boolean(v['run-prerequisites']),
        'skip-setup': Boolean(v['skip-setup']),
        all: Boolean(v.all),
        'token-stdin': Boolean(v['token-stdin']),
        'readonly-debug': Boolean(v['readonly-debug']),
        'kind-prefix': typeof v['kind-prefix'] === 'string' ? v['kind-prefix'] : undefined,
        trigger: typeof v.trigger === 'string' ? v.trigger : undefined,
        assignment: typeof v.assignment === 'string' ? v.assignment : undefined,
        since: typeof v.since === 'string' ? v.since : undefined,
        limit: typeof v.limit === 'string' ? v.limit : undefined,
        disposition: typeof v.disposition === 'string' ? v.disposition : undefined,
        source: typeof v.source === 'string' ? v.source : undefined,
        queue: typeof v.queue === 'string' ? v.queue : undefined,
        state: typeof v.state === 'string' ? v.state : undefined,
        status: typeof v.status === 'string' ? v.status : undefined,
        logs: typeof v.logs === 'string' ? v.logs : undefined,
        tail: typeof v.tail === 'string' ? v.tail : undefined,
        ref: typeof v.ref === 'string' ? v.ref : undefined,
        mode: typeof v.mode === 'string' ? v.mode : undefined,
        session: typeof v.session === 'string' ? v.session : undefined,
        logout: Boolean(v.logout),
        format: typeof v.format === 'string' ? v.format : undefined,
        out: typeof v.out === 'string' ? v.out : undefined,
        offline: Boolean(v.offline),
        db: typeof v.db === 'string' ? v.db : undefined,
        name: typeof v.name === 'string' ? v.name : undefined,
        'git-url': typeof v['git-url'] === 'string' ? v['git-url'] : undefined,
        branch: typeof v.branch === 'string' ? v.branch : undefined,
        'owner-role': typeof v['owner-role'] === 'string' ? v['owner-role'] : undefined,
        description: typeof v.description === 'string' ? v.description : undefined,
        to: typeof v.to === 'string' ? v.to : undefined,
        plan: typeof v.plan === 'string' ? v.plan : undefined,
        'main-session': Boolean(v['main-session']),
        file: Array.isArray(v.file)
          ? v.file.filter((x): x is string => typeof x === 'string')
          : typeof v.file === 'string'
            ? [v.file]
            : undefined,
        role: typeof v.role === 'string' ? v.role : undefined,
        phase: typeof v.phase === 'string' ? v.phase : undefined,
        project: typeof v.project === 'string' ? v.project : undefined,
        search: typeof v.search === 'string' ? v.search : undefined,
        query: typeof v.query === 'string' ? v.query : undefined,
        active: Boolean(v.active),
        fresh: Boolean(v.fresh),
        profile: typeof v.profile === 'string' ? v.profile : undefined,
        diff: typeof v.diff === 'string' ? v.diff : undefined,
        after: typeof v.after === 'string' ? v.after : undefined,
        steps: typeof v.steps === 'string' ? v.steps : undefined,
        tickets: typeof v.tickets === 'string' ? v.tickets : undefined,
        'stop-running': Boolean(v['stop-running']),
        'write-to-project': Boolean(v['write-to-project']),
        option: typeof v.option === 'string' ? v.option : undefined,
        text: typeof v.text === 'string' ? v.text : undefined,
        item: typeof v.item === 'string' ? v.item : undefined,
        answers: typeof v.answers === 'string' ? v.answers : undefined,
        prompt: typeof v.prompt === 'string' ? v.prompt : undefined,
        'prompt-file': typeof v['prompt-file'] === 'string' ? v['prompt-file'] : undefined,
        model: typeof v.model === 'string' ? v.model : undefined,
        workers: typeof v.workers === 'string' ? v.workers : undefined,
        collaboration: typeof v.collaboration === 'string' ? v.collaboration : undefined,
        'thinking-level': typeof v['thinking-level'] === 'string' ? v['thinking-level'] : undefined,
        skills: typeof v.skills === 'string' ? v.skills : undefined,
        explicitOptions,
        provider: typeof v.provider === 'string' ? v.provider : undefined,
        'api-key': typeof v['api-key'] === 'string' ? v['api-key'] : undefined,
        'api-key-stdin': Boolean(v['api-key-stdin']),
        'base-url': typeof v['base-url'] === 'string' ? v['base-url'] : undefined,
        api: typeof v.api === 'string' ? v.api : undefined,
        'skip-agents': Boolean(v['skip-agents']),
        'agents-only': Boolean(v['agents-only']),
        local: Boolean(v.local),
        enabled: Boolean(v.enabled),
        disabled: Boolean(v.disabled),
        settings: typeof v.settings === 'string' ? v.settings : undefined,
        'rename-from': typeof v['rename-from'] === 'string' ? v['rename-from'] : undefined,
        'clear-secrets': typeof v['clear-secrets'] === 'string' ? v['clear-secrets'] : undefined,
        cron: typeof v.cron === 'string' ? v.cron : undefined,
        at: typeof v.at === 'string' ? v.at : undefined,
        every: typeof v.every === 'string' ? v.every : undefined,
        weekdays: typeof v.weekdays === 'string' ? v.weekdays : undefined,
        timezone: typeof v.timezone === 'string' ? v.timezone : undefined,
        'ticket-mode': typeof v['ticket-mode'] === 'string' ? v['ticket-mode'] : undefined,
        target: typeof v.target === 'string' ? v.target : undefined,
        on: typeof v.on === 'string' ? v.on : undefined,
        command: typeof v.command === 'string' ? v.command : undefined,
        cwd: typeof v.cwd === 'string' ? v.cwd : undefined,
        priority: typeof v.priority === 'string' ? v.priority : undefined,
        visibility: typeof v.visibility === 'string' ? v.visibility : undefined,
        hook: typeof v.hook === 'string' ? v.hook : undefined,
        issue: typeof v.issue === 'string' ? v.issue : undefined,
        refresh: Boolean(v.refresh),
        backlog: Boolean(v.backlog),
        output: typeof v.output === 'string' ? v.output : undefined,
        'no-timestamps': Boolean(v['no-timestamps']),
        'no-tool-summaries': Boolean(v['no-tool-summaries']),
        desktop: Boolean(v.desktop),
      },
    }
  } catch (e) {
    // parseArgs throws TypeError for unknown options / missing values; the caller prints usage.
    throw new UsageError(e instanceof Error ? e.message : String(e))
  }
}
