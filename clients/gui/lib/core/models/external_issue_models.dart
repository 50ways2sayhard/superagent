import 'package:equatable/equatable.dart';

/// Validates that an external issue URL uses `https:` and matches the expected
/// provider host (`github.com` or `linear.app`), with no embedded credentials.
bool isAllowedExternalIssueUrl(String rawUrl, {String? provider}) {
  final uri = Uri.tryParse(rawUrl.trim());
  if (uri == null) return false;
  if (uri.scheme.toLowerCase() != 'https') return false;
  if (uri.userInfo.isNotEmpty) return false;
  final host = uri.host.toLowerCase();
  final normalizedProvider = provider?.trim().toLowerCase();
  if (normalizedProvider == 'github') return host == 'github.com';
  if (normalizedProvider == 'linear') return host == 'linear.app';
  return host == 'github.com' || host == 'linear.app';
}

/// Persisted link from a SuperAgent ticket to an external GitHub or Linear issue.
class ExternalIssueRef extends Equatable {
  final String provider; // 'github' | 'linear'
  final String identifier;
  final String url;
  final String? title;

  const ExternalIssueRef({
    required this.provider,
    required this.identifier,
    required this.url,
    this.title,
  });

  bool get isGithub => provider == 'github';
  bool get isLinear => provider == 'linear';

  factory ExternalIssueRef.fromJson(Map<String, dynamic> json) {
    final titleRaw = (json['title'] as String?)?.trim();
    return ExternalIssueRef(
      provider: (json['provider'] as String? ?? '').trim().toLowerCase(),
      identifier: (json['identifier'] as String? ?? '').trim(),
      url: (json['url'] as String? ?? '').trim(),
      title: (titleRaw != null && titleRaw.isNotEmpty) ? titleRaw : null,
    );
  }

  Map<String, dynamic> toJson() => {
    'provider': provider,
    'identifier': identifier,
    'url': url,
    if (title != null && title!.trim().isNotEmpty) 'title': title!.trim(),
  };

  @override
  List<Object?> get props => [provider, identifier, url, title];
}

class ExternalIssueLinkedTicket extends Equatable {
  final String ticketId;
  final String shortName;
  final String phase;
  final String? title;

  const ExternalIssueLinkedTicket({
    required this.ticketId,
    required this.shortName,
    required this.phase,
    this.title,
  });

  factory ExternalIssueLinkedTicket.fromJson(Map<String, dynamic> json) {
    final titleRaw = (json['title'] as String?)?.trim();
    return ExternalIssueLinkedTicket(
      ticketId: (json['ticketId'] as String? ?? '').trim(),
      shortName: (json['shortName'] as String? ?? '').trim(),
      phase: (json['phase'] as String? ?? '').trim(),
      title: (titleRaw != null && titleRaw.isNotEmpty) ? titleRaw : null,
    );
  }

  @override
  List<Object?> get props => [ticketId, shortName, phase, title];
}

class ExternalIssueItem extends Equatable {
  final String provider; // 'github' | 'linear'
  final String identifier;
  final String title;
  final String body;
  final String url;
  final String state;
  final List<String> labels;
  final String? priority;
  final String? teamKey;
  final String? teamName;
  final String? repo;
  final String? author;
  final String? assignee;
  final String? updatedAt;
  final List<ExternalIssueLinkedTicket> linkedTickets;

  const ExternalIssueItem({
    required this.provider,
    required this.identifier,
    required this.title,
    required this.body,
    required this.url,
    required this.state,
    this.labels = const [],
    this.priority,
    this.teamKey,
    this.teamName,
    this.repo,
    this.author,
    this.assignee,
    this.updatedAt,
    this.linkedTickets = const [],
  });

  bool get isGithub => provider == 'github';
  bool get isLinear => provider == 'linear';

  String get uniqueKey =>
      '$provider:${(repo ?? teamKey ?? '').toLowerCase()}:${identifier.toLowerCase()}';

  ExternalIssueRef toRef() => ExternalIssueRef(
    provider: provider,
    identifier: identifier,
    url: url,
    title: title,
  );

  factory ExternalIssueItem.fromJson(Map<String, dynamic> json) {
    String? opt(String key) {
      final raw = (json[key] as String?)?.trim();
      return (raw != null && raw.isNotEmpty) ? raw : null;
    }

    final rawLabels = json['labels'] as List<dynamic>? ?? const [];
    final rawLinked = json['linkedTickets'] as List<dynamic>? ?? const [];
    return ExternalIssueItem(
      provider: (json['provider'] as String? ?? '').trim().toLowerCase(),
      identifier: (json['identifier'] as String? ?? '').trim(),
      title: (json['title'] as String? ?? '').trim(),
      body: json['body'] as String? ?? '',
      url: (json['url'] as String? ?? '').trim(),
      state: (json['state'] as String? ?? '').trim(),
      labels: rawLabels
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList(),
      priority: opt('priority'),
      teamKey: opt('teamKey'),
      teamName: opt('teamName'),
      repo: opt('repo'),
      author: opt('author'),
      assignee: opt('assignee'),
      updatedAt: opt('updatedAt'),
      linkedTickets: rawLinked
          .whereType<Map<String, dynamic>>()
          .map(ExternalIssueLinkedTicket.fromJson)
          .where((t) => t.ticketId.isNotEmpty)
          .toList(),
    );
  }

  @override
  List<Object?> get props => [
    provider,
    identifier,
    title,
    body,
    url,
    state,
    labels,
    priority,
    teamKey,
    teamName,
    repo,
    author,
    assignee,
    updatedAt,
    linkedTickets,
  ];
}

class ExternalIssueProviderStatus extends Equatable {
  final String provider;
  final bool available;
  final bool authenticated;
  final String? notice;

  const ExternalIssueProviderStatus({
    required this.provider,
    required this.available,
    required this.authenticated,
    this.notice,
  });

  factory ExternalIssueProviderStatus.fromJson(Map<String, dynamic> json) {
    final noticeRaw = (json['notice'] as String?)?.trim();
    return ExternalIssueProviderStatus(
      provider: (json['provider'] as String? ?? '').trim().toLowerCase(),
      available: json['available'] == true,
      authenticated: json['authenticated'] == true,
      notice: (noticeRaw != null && noticeRaw.isNotEmpty) ? noticeRaw : null,
    );
  }

  @override
  List<Object?> get props => [provider, available, authenticated, notice];
}

class ExternalIssueListResult extends Equatable {
  final List<ExternalIssueItem> issues;
  final List<ExternalIssueProviderStatus> providers;
  final int cachedAt;
  final bool fromCache;

  const ExternalIssueListResult({
    this.issues = const [],
    this.providers = const [],
    this.cachedAt = 0,
    this.fromCache = false,
  });

  factory ExternalIssueListResult.fromJson(Map<String, dynamic> json) {
    final rawIssues = json['issues'] as List<dynamic>? ?? const [];
    final rawProviders = json['providers'] as List<dynamic>? ?? const [];
    return ExternalIssueListResult(
      issues: rawIssues
          .whereType<Map<String, dynamic>>()
          .map(ExternalIssueItem.fromJson)
          .toList(),
      providers: rawProviders
          .whereType<Map<String, dynamic>>()
          .map(ExternalIssueProviderStatus.fromJson)
          .toList(),
      cachedAt: (json['cachedAt'] as num?)?.toInt() ?? 0,
      fromCache: json['fromCache'] == true,
    );
  }

  @override
  List<Object?> get props => [issues, providers, cachedAt, fromCache];
}
