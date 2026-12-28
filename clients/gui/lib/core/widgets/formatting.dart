import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';

import '../models/hub_models.dart';

BoxDecoration highlightOverlayDecoration(
  BuildContext context, {
  required BorderRadius borderRadius,
  required bool highlighted,
}) {
  final primary = context.theme.colors.primary;
  return BoxDecoration(
    borderRadius: borderRadius,
    border: Border.all(
      color: highlighted ? primary : primary.withValues(alpha: 0),
      width: 1.5,
    ),
  );
}

String? formatMessageTime(int? epochMs) {
  if (epochMs == null || epochMs <= 0) return null;
  final dt = DateTime.fromMillisecondsSinceEpoch(epochMs).toLocal();
  final now = DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  final hhmm = '${two(dt.hour)}:${two(dt.minute)}';
  if (dt.year == now.year && dt.month == now.month && dt.day == now.day) {
    return hhmm;
  }
  if (dt.year == now.year) {
    return '${two(dt.month)}-${two(dt.day)} $hhmm';
  }
  return '${dt.year}-${two(dt.month)}-${two(dt.day)} $hhmm';
}

String? realProjectScope(TicketSummary ticket) {
  final p = ticket.project?.trim();
  if (p != null && p.isNotEmpty) return p;
  final s = ticket.scope?.trim();
  if (s != null && s.isNotEmpty) return s;
  for (final f in ticket.follows) {
    final m = RegExp(r'^https?://[^/]+/([^/]+/[^/]+)/').firstMatch(f.url);
    if (m != null) return m.group(1)!;
  }
  return null;
}

/// Formats an epoch timestamp as a compact elapsed duration (`<1m`, `2m`,
/// `3h`, `4d`) suitable for Kanban card footers.
String? formatCompactElapsed(int? epochMs, {DateTime? now}) {
  if (epochMs == null || epochMs <= 0) return null;
  final current = now ?? DateTime.now();
  final diff = current.difference(DateTime.fromMillisecondsSinceEpoch(epochMs));
  if (diff.isNegative || diff.inSeconds < 60) return '<1m';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m';
  if (diff.inHours < 24) return '${diff.inHours}h';
  if (diff.inDays < 30) return '${diff.inDays}d';
  final months = (diff.inDays / 30).floor();
  return '${months}mo';
}

/// Parsed short reference for a followed PR / MR / Issue link shown on cards.
typedef FollowedLinkRef = ({String ref, String stateLabel, bool isPr});

/// Extracts a concise `#481` / `!42` reference from a [FollowedLink] URL.
FollowedLinkRef? parseFollowedLinkRef(FollowedLink link) {
  final url = link.url.trim();
  if (url.isEmpty) return null;
  final stateLabel = link.closed ? 'closed' : 'open';
  final ghPr = RegExp(r'/pull/(\d+)(?:[/?#]|$)').firstMatch(url);
  if (ghPr != null) {
    return (ref: '#${ghPr.group(1)}', stateLabel: stateLabel, isPr: true);
  }
  final glMr = RegExp(r'/merge_requests/(\d+)(?:[/?#]|$)').firstMatch(url);
  if (glMr != null) {
    return (ref: '!${glMr.group(1)}', stateLabel: stateLabel, isPr: true);
  }
  final issue = RegExp(r'/issues/(\d+)(?:[/?#]|$)').firstMatch(url);
  if (issue != null) {
    return (ref: '#${issue.group(1)}', stateLabel: stateLabel, isPr: false);
  }
  return null;
}

/// Formats a ticket's token and USD usage into a concise pill string.
String formatTicketUsagePill(TicketUsageSummary usage) {
  final tokens = usage.totalTokens;
  final tokenText = tokens >= 1000000
      ? '${(tokens / 1000000).toStringAsFixed(1)}M tokens'
      : tokens >= 1000
      ? '${(tokens / 1000).toStringAsFixed(1)}k tokens'
      : '$tokens tokens';
  final cost = usage.costUsd;
  if (cost != null && cost > 0) {
    final costText = cost < 0.01
        ? '\$${cost.toStringAsFixed(4)}'
        : '\$${cost.toStringAsFixed(2)}';
    return '$tokenText · $costText';
  }
  return tokenText;
}
