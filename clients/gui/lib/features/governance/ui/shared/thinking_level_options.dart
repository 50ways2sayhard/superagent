/// Shared thinking/effort options and Chinese display labels across Main Session,
/// Roles, and Local Executors.
const String kDefaultThinkingSentinel = '';

const List<String> kAllThinkingLevels = <String>[
  'off',
  'minimal',
  'low',
  'medium',
  'high',
  'xhigh',
  'max',
];

const List<String> kClaudeEffortLevels = <String>[
  'low',
  'medium',
  'high',
  'xhigh',
  'max',
];

const Map<String, String> kThinkingLevelLabels = <String, String>{
  'off': '关闭 (off)',
  'minimal': '极简 (minimal)',
  'low': '低 (low)',
  'medium': '中 (medium)',
  'high': '高 (high)',
  'xhigh': '极高 (xhigh)',
  'max': '最大 (max)',
};

List<String> allowedThinkingLevelsForAgent(String agent) =>
    agent == 'claude_code' ? kClaudeEffortLevels : kAllThinkingLevels;

String thinkingLevelLabel(String level) =>
    kThinkingLevelLabels[level.trim()] ?? level;

Map<String, String> thinkingLevelSelectItems({
  required List<String> allowedLevels,
  String? currentValue,
  String defaultLabel = '默认（不指定）',
}) {
  final map = <String, String>{defaultLabel: kDefaultThinkingSentinel};
  for (final level in allowedLevels) {
    map[thinkingLevelLabel(level)] = level;
  }
  final cur = currentValue?.trim() ?? '';
  if (cur.isNotEmpty && !map.containsValue(cur)) {
    map[thinkingLevelLabel(cur)] = cur;
  }
  return map;
}
