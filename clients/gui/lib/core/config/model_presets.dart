/// Fallback model catalogs used when the Hub's dynamic `models` catalog is
/// unavailable or lacks a specific provider/agent entry.
abstract final class ModelPresets {
  static const String defaultMainSessionProvider = 'anthropic';
  static const String defaultMainSessionModelId = 'claude-sonnet-5-5';
  static const String defaultRoleModelId = 'claude-opus-5-5';

  static const Map<String, List<String>> defaultMainSessionModelsByProvider = {
    'anthropic': [
      'claude-fable-5',
      'claude-opus-5-5',
      'claude-sonnet-5-5',
      'claude-haiku-4-5',
    ],
    'openai': ['gpt-5.6-sol', 'gpt-5.6-luna', 'gpt-5.5'],
    'google': ['gemini-3-pro', 'gemini-3-flash'],
    'ollama': ['qwen3:32b', 'deepseek-r1:32b'],
  };

  static const Map<String, List<String>> defaultRoleModelsByProvider = {
    'anthropic': [
      'claude-fable-5',
      'claude-opus-5-5',
      'claude-sonnet-5-5',
      'claude-haiku-4-5',
    ],
    'openai': ['gpt-5.6-sol', 'gpt-5.6-luna', 'gpt-5.5', 'gpt-5.4-codex'],
    'google': ['gemini-3-pro', 'gemini-3-flash'],
    'ollama': ['qwen3:32b', 'deepseek-r1:32b'],
  };

  static const Map<String, List<String>> defaultExecutorModelsByAgent = {
    'claude_code': ['sonnet', 'opus', 'haiku'],
    'codex': ['gpt-5.4', 'gpt-5.4-mini', 'o3', 'codex-mini-latest'],
    'pi': [],
  };
}
