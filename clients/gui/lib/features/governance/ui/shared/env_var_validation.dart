/// Shared blocked environment variable names and prefixes synced with
/// `src/protocol/assignment.ts` (`isBlockedProfileEnvKey`).
const Set<String> kBlockedEnvVars = {
  'CLAUDECODE',
  'CLAUDE_CODE_ENTRYPOINT',
  'CLAUDE_CODE_SSE_PORT',
  'CODEX_THREAD_ID',
  'PI_SESSION_ID',
  'SUPERAGENT_CONFIG',
  'GITHUB_WEBHOOK_SECRET',
  'PATH',
  'HOME',
  'ELECTRON_RUN_AS_NODE',
  'LD_PRELOAD',
  'NODE_OPTIONS',
  'NODE_PATH',
  'NPM_CONFIG_SCRIPT_SHELL',
  'BASH_ENV',
  'ENV',
  'IFS',
  'CDPATH',
  'ZDOTDIR',
  'SHELLOPTS',
  'BASHOPTS',
  'GIT_SSH_COMMAND',
  'GIT_EXEC_PATH',
  'GIT_ASKPASS',
  'SSH_ASKPASS',
  'GIT_EXTERNAL_DIFF',
  'GIT_PAGER',
  'GIT_CONFIG_GLOBAL',
  'GIT_CONFIG_SYSTEM',
  'GIT_CONFIG_COUNT',
  'PYTHONSTARTUP',
  'PYTHONPATH',
  'RUBYOPT',
  'PERL5OPT',
};

/// Returns true when [key] matches a restricted system/runtime/shell/git
/// environment variable (excluding the `SA_` reserved prefix, which is checked
/// separately for a dedicated error message).
bool isRestrictedEnvKey(String key) {
  final upper = key.toUpperCase();
  if (upper.startsWith('DYLD_')) return true;
  if (upper.startsWith('LD_')) return true;
  if (upper.startsWith('GIT_CONFIG_KEY_')) return true;
  return kBlockedEnvVars.contains(upper);
}
