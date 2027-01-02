import 'package:equatable/equatable.dart';

import '../models/governance_models.dart';

/// Custom URL scheme handled by SuperAgent clients.
const String kSuperAgentDeepLinkScheme = 'superagent';

/// Maximum allowed character length for prefilled prompts arriving via
/// `superagent://new?prompt=...`.
const int kMaxDeepLinkPromptLength = 8000;

/// Maximum allowed character length for single-line metadata fields such as
/// project slug, branch name, or issue reference.
const int kMaxDeepLinkMetadataLength = 256;

/// Structured validation failure codes for [DeepLinkParser.parse].
enum DeepLinkErrorCode {
  invalidUri,
  unsupportedScheme,
  invalidControlCharacters,
  unknownRoute,
  missingIdentifier,
  promptTooLong,
  metadataTooLong,
  unregisteredProject,
}

/// Validation failure returned by [DeepLinkParser.parse].
class DeepLinkParseError extends Equatable {
  final DeepLinkErrorCode code;
  final String message;

  const DeepLinkParseError({required this.code, required this.message});

  @override
  List<Object?> get props => [code, message];
}

/// Parsed, validated target of a `superagent://` deep link.
sealed class DeepLinkTarget extends Equatable {
  final String rawUri;

  const DeepLinkTarget({required this.rawUri});
}

/// Read-only navigation to a ticket detail panel (`superagent://ticket/<id>`).
final class TicketDeepLink extends DeepLinkTarget {
  final String ticketId;

  const TicketDeepLink(this.ticketId, {required super.rawUri});

  @override
  List<Object?> get props => [ticketId, rawUri];
}

/// Read-only navigation to a plan detail view (`superagent://plan/<id|slug>`).
final class PlanDeepLink extends DeepLinkTarget {
  final String planIdOrSlug;
  final String? stepKey;

  const PlanDeepLink(this.planIdOrSlug, {this.stepKey, required super.rawUri});

  @override
  List<Object?> get props => [planIdOrSlug, stepKey, rawUri];
}

/// Read-only navigation to a question card in Main Session
/// (`superagent://question/<id>`).
final class QuestionDeepLink extends DeepLinkTarget {
  final String questionId;

  const QuestionDeepLink(this.questionId, {required super.rawUri});

  @override
  List<Object?> get props => [questionId, rawUri];
}

/// Read-only navigation to a conversation thread (`superagent://thread/<id>`).
final class ThreadDeepLink extends DeepLinkTarget {
  final String threadId;

  const ThreadDeepLink(this.threadId, {required super.rawUri});

  @override
  List<Object?> get props => [threadId, rawUri];
}

/// Read-only navigation to Settings (`superagent://settings[/<section>]`).
final class SettingsDeepLink extends DeepLinkTarget {
  final String? section;

  const SettingsDeepLink({this.section, required super.rawUri});

  @override
  List<Object?> get props => [section, rawUri];
}

/// Confirmation-guarded prefilled task launch route
/// (`superagent://new?project=&branch=&prompt=&issue=&source=`).
final class NewTaskDeepLink extends DeepLinkTarget {
  final String? project;
  final String? branch;
  final String? prompt;
  final String? issue;
  final String? sourceLabel;

  const NewTaskDeepLink({
    this.project,
    this.branch,
    this.prompt,
    this.issue,
    this.sourceLabel,
    required super.rawUri,
  });

  @override
  List<Object?> get props => [
    project,
    branch,
    prompt,
    issue,
    sourceLabel,
    rawUri,
  ];
}

/// Result of parsing a raw URI string with [DeepLinkParser.parse].
class DeepLinkParseResult extends Equatable {
  final DeepLinkTarget? target;
  final DeepLinkParseError? error;

  const DeepLinkParseResult.ok(DeepLinkTarget this.target) : error = null;

  const DeepLinkParseResult.err(DeepLinkParseError this.error) : target = null;

  bool get isOk => target != null && error == null;

  @override
  List<Object?> get props => [target, error];
}

final RegExp _kDisallowedSingleLineControlChars = RegExp(
  r'[\u0000-\u001F\u007F]',
);
final RegExp _kDisallowedMultilineControlChars = RegExp(
  r'[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]',
);
final RegExp _kPercentSequence = RegExp(r'%[0-9A-Fa-f]{2}');

/// Platform-agnostic parser and canonical URI builder for `superagent://`
/// deep links.
abstract final class DeepLinkParser {
  /// Parses and validates [rawUri] into a [DeepLinkTarget].
  static DeepLinkParseResult parse(String rawUri) {
    final trimmed = rawUri.trim();
    if (trimmed.isEmpty) {
      return const DeepLinkParseResult.err(
        DeepLinkParseError(
          code: DeepLinkErrorCode.invalidUri,
          message: '深链接为空',
        ),
      );
    }
    if (_kDisallowedSingleLineControlChars.hasMatch(trimmed)) {
      return const DeepLinkParseResult.err(
        DeepLinkParseError(
          code: DeepLinkErrorCode.invalidControlCharacters,
          message: '深链接包含非法控制字符',
        ),
      );
    }
    if (!_hasValidPercentEncoding(trimmed)) {
      return const DeepLinkParseResult.err(
        DeepLinkParseError(
          code: DeepLinkErrorCode.invalidUri,
          message: '深链接包含无效的 URL 编码或 UTF-8 序列',
        ),
      );
    }

    final Uri uri;
    try {
      uri = Uri.parse(trimmed);
    } on FormatException {
      return const DeepLinkParseResult.err(
        DeepLinkParseError(
          code: DeepLinkErrorCode.invalidUri,
          message: '无法解析深链接格式',
        ),
      );
    }

    if (uri.scheme.toLowerCase() != kSuperAgentDeepLinkScheme) {
      return DeepLinkParseResult.err(
        DeepLinkParseError(
          code: DeepLinkErrorCode.unsupportedScheme,
          message: '不支持的链接协议：${uri.scheme.isEmpty ? '(空)' : uri.scheme}',
        ),
      );
    }

    final List<String> segments;
    final Map<String, String> query;
    try {
      segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
      query = uri.queryParameters;
    } on ArgumentError {
      return const DeepLinkParseResult.err(
        DeepLinkParseError(
          code: DeepLinkErrorCode.invalidUri,
          message: '深链接包含无效的 UTF-8 参数编码',
        ),
      );
    } on FormatException {
      return const DeepLinkParseResult.err(
        DeepLinkParseError(
          code: DeepLinkErrorCode.invalidUri,
          message: '深链接包含无效的参数编码',
        ),
      );
    }

    final host = uri.host.trim().toLowerCase();
    switch (host) {
      case 'ticket':
        final id = _firstSegment(segments);
        if (id == null) {
          return const DeepLinkParseResult.err(
            DeepLinkParseError(
              code: DeepLinkErrorCode.missingIdentifier,
              message: '缺少工单 ID',
            ),
          );
        }
        final idError = _validateSingleLineValue(id, fieldLabel: '工单 ID');
        if (idError != null) return DeepLinkParseResult.err(idError);
        return DeepLinkParseResult.ok(TicketDeepLink(id, rawUri: trimmed));

      case 'plan':
        final id = _firstSegment(segments);
        if (id == null) {
          return const DeepLinkParseResult.err(
            DeepLinkParseError(
              code: DeepLinkErrorCode.missingIdentifier,
              message: '缺少计划 ID 或标识',
            ),
          );
        }
        final idError = _validateSingleLineValue(id, fieldLabel: '计划标识');
        if (idError != null) return DeepLinkParseResult.err(idError);
        final fragment = uri.fragment.trim();
        if (fragment.isNotEmpty) {
          final fragError = _validateSingleLineValue(
            fragment,
            fieldLabel: '计划步骤',
          );
          if (fragError != null) return DeepLinkParseResult.err(fragError);
        }
        return DeepLinkParseResult.ok(
          PlanDeepLink(
            id,
            stepKey: fragment.isEmpty ? null : fragment,
            rawUri: trimmed,
          ),
        );

      case 'question':
        final id = _firstSegment(segments);
        if (id == null) {
          return const DeepLinkParseResult.err(
            DeepLinkParseError(
              code: DeepLinkErrorCode.missingIdentifier,
              message: '缺少问题 ID',
            ),
          );
        }
        final idError = _validateSingleLineValue(id, fieldLabel: '问题 ID');
        if (idError != null) return DeepLinkParseResult.err(idError);
        return DeepLinkParseResult.ok(QuestionDeepLink(id, rawUri: trimmed));

      case 'thread':
        if (segments.isEmpty) {
          return const DeepLinkParseResult.err(
            DeepLinkParseError(
              code: DeepLinkErrorCode.missingIdentifier,
              message: '缺少会话线程 ID',
            ),
          );
        }
        final threadId = segments.join('/').trim();
        final idError = _validateSingleLineValue(threadId, fieldLabel: '线程 ID');
        if (idError != null) return DeepLinkParseResult.err(idError);
        return DeepLinkParseResult.ok(
          ThreadDeepLink(threadId, rawUri: trimmed),
        );

      case 'settings':
        final section = _firstSegment(segments);
        if (section != null) {
          final secError = _validateSingleLineValue(
            section,
            fieldLabel: '设置分区',
          );
          if (secError != null) return DeepLinkParseResult.err(secError);
        }
        return DeepLinkParseResult.ok(
          SettingsDeepLink(section: section, rawUri: trimmed),
        );

      case 'new':
        return _parseNewTask(query, rawUri: trimmed);

      default:
        return DeepLinkParseResult.err(
          DeepLinkParseError(
            code: DeepLinkErrorCode.unknownRoute,
            message: '未知的深链接路径：${host.isEmpty ? '(空)' : host}',
          ),
        );
    }
  }

  static DeepLinkParseResult _parseNewTask(
    Map<String, String> query, {
    required String rawUri,
  }) {
    final rawProject = (query['project'] ?? query['path'])?.trim();
    final rawBranch = query['branch']?.trim();
    final rawPrompt = query['prompt'];
    final rawIssue = (query['issue'] ?? query['linear_id'])?.trim();
    final rawSource = query['source']?.trim();

    if (rawProject != null && rawProject.isNotEmpty) {
      final err = _validateSingleLineValue(rawProject, fieldLabel: '项目');
      if (err != null) return DeepLinkParseResult.err(err);
    }
    if (rawBranch != null && rawBranch.isNotEmpty) {
      final err = _validateSingleLineValue(rawBranch, fieldLabel: '分支');
      if (err != null) return DeepLinkParseResult.err(err);
    }
    if (rawIssue != null && rawIssue.isNotEmpty) {
      final err = _validateSingleLineValue(rawIssue, fieldLabel: '关联工单');
      if (err != null) return DeepLinkParseResult.err(err);
    }
    if (rawSource != null && rawSource.isNotEmpty) {
      final err = _validateSingleLineValue(rawSource, fieldLabel: '来源');
      if (err != null) return DeepLinkParseResult.err(err);
    }

    String? normalizedPrompt;
    if (rawPrompt != null) {
      if (_kDisallowedMultilineControlChars.hasMatch(rawPrompt)) {
        return const DeepLinkParseResult.err(
          DeepLinkParseError(
            code: DeepLinkErrorCode.invalidControlCharacters,
            message: '提示词包含非法控制字符',
          ),
        );
      }
      if (rawPrompt.length > kMaxDeepLinkPromptLength) {
        return const DeepLinkParseResult.err(
          DeepLinkParseError(
            code: DeepLinkErrorCode.promptTooLong,
            message: '提示词超出长度限制（最多 $kMaxDeepLinkPromptLength 个字符）',
          ),
        );
      }
      final trimmedPrompt = rawPrompt.trim();
      normalizedPrompt = trimmedPrompt.isEmpty ? null : trimmedPrompt;
    }

    return DeepLinkParseResult.ok(
      NewTaskDeepLink(
        project: (rawProject != null && rawProject.isNotEmpty)
            ? rawProject
            : null,
        branch: (rawBranch != null && rawBranch.isNotEmpty) ? rawBranch : null,
        prompt: normalizedPrompt,
        issue: (rawIssue != null && rawIssue.isNotEmpty) ? rawIssue : null,
        sourceLabel: (rawSource != null && rawSource.isNotEmpty)
            ? rawSource
            : null,
        rawUri: rawUri,
      ),
    );
  }

  static String? _firstSegment(List<String> segments) {
    if (segments.isEmpty) return null;
    final first = segments.first.trim();
    return first.isEmpty ? null : first;
  }

  static DeepLinkParseError? _validateSingleLineValue(
    String value, {
    required String fieldLabel,
  }) {
    if (_kDisallowedSingleLineControlChars.hasMatch(value)) {
      return DeepLinkParseError(
        code: DeepLinkErrorCode.invalidControlCharacters,
        message: '$fieldLabel包含非法控制字符',
      );
    }
    if (value.length > kMaxDeepLinkMetadataLength) {
      return DeepLinkParseError(
        code: DeepLinkErrorCode.metadataTooLong,
        message: '$fieldLabel超出长度限制',
      );
    }
    return null;
  }

  static bool _hasValidPercentEncoding(String raw) {
    var index = raw.indexOf('%');
    while (index != -1) {
      if (index + 2 >= raw.length) return false;
      final token = raw.substring(index, index + 3);
      if (!_kPercentSequence.hasMatch(token)) return false;
      index = raw.indexOf('%', index + 3);
    }
    // Verify the decoded bytes form valid UTF-8.
    try {
      Uri.decodeFull(raw);
      return true;
    } on Object {
      return false;
    }
  }
}

/// Builds a canonical `superagent://ticket/<id>` URI.
String buildTicketDeepLink(String ticketId) =>
    '$kSuperAgentDeepLinkScheme://ticket/${Uri.encodeComponent(ticketId.trim())}';

/// Builds a canonical `superagent://plan/<id|slug>[#<stepKey>]` URI.
String buildPlanDeepLink(Object planIdOrSlug, {String? stepKey}) {
  final id = planIdOrSlug.toString().trim();
  final base = '$kSuperAgentDeepLinkScheme://plan/${Uri.encodeComponent(id)}';
  final normalizedStep = stepKey?.trim();
  if (normalizedStep != null && normalizedStep.isNotEmpty) {
    return '$base#${Uri.encodeComponent(normalizedStep)}';
  }
  return base;
}

/// Builds a canonical `superagent://question/<id>` URI.
String buildQuestionDeepLink(String questionId) =>
    '$kSuperAgentDeepLinkScheme://question/${Uri.encodeComponent(questionId.trim())}';

/// Builds a canonical `superagent://thread/<id>` URI.
String buildThreadDeepLink(String threadId) {
  final segments = threadId
      .trim()
      .split('/')
      .where((s) => s.isNotEmpty)
      .map(Uri.encodeComponent)
      .join('/');
  return '$kSuperAgentDeepLinkScheme://thread/$segments';
}

/// Builds a canonical `superagent://settings[/<section>]` URI.
String buildSettingsDeepLink([String? section]) {
  final normalized = section?.trim();
  if (normalized == null || normalized.isEmpty) {
    return '$kSuperAgentDeepLinkScheme://settings';
  }
  return '$kSuperAgentDeepLinkScheme://settings/${Uri.encodeComponent(normalized)}';
}

/// Builds a canonical `superagent://new?...` URI for prefilled task creation.
String buildNewTaskDeepLink({
  String? project,
  String? branch,
  String? prompt,
  String? issue,
  String? source,
}) {
  final params = <String, String>{};
  void put(String key, String? value) {
    final trimmed = value?.trim();
    if (trimmed != null && trimmed.isNotEmpty) {
      params[key] = trimmed;
    }
  }

  put('project', project);
  put('branch', branch);
  put('prompt', prompt);
  put('issue', issue);
  put('source', source);

  return Uri(
    scheme: kSuperAgentDeepLinkScheme,
    host: 'new',
    queryParameters: params.isEmpty ? null : params,
  ).toString();
}

String _normalizeFsPath(String raw) {
  var p = raw.trim().replaceAll('\\', '/');
  while (p.length > 1 && p.endsWith('/')) {
    p = p.substring(0, p.length - 1);
  }
  return p;
}

/// Matches [rawProject] strictly against registered workspaces in [projects]
/// (`GovernanceState.projects`). Arbitrary local filesystem paths or unknown
/// slugs are rejected (returns `null`).
ProjectView? matchRegisteredProject(
  String rawProject,
  List<ProjectView> projects,
) {
  final needle = rawProject.trim();
  if (needle.isEmpty) return null;
  final lowered = needle.toLowerCase();

  for (final project in projects) {
    final id = project.id?.trim();
    if (id != null && id.isNotEmpty && id.toLowerCase() == lowered) {
      return project;
    }
  }
  for (final project in projects) {
    if (project.name.trim().toLowerCase() == lowered) {
      return project;
    }
  }
  final normalizedNeedlePath = _normalizeFsPath(needle);
  for (final project in projects) {
    final path = project.path?.trim();
    if (path != null && path.isNotEmpty) {
      if (_normalizeFsPath(path) == normalizedNeedlePath) {
        return project;
      }
    }
  }
  return null;
}
