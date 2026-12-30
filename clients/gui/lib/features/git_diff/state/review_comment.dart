import 'package:equatable/equatable.dart';

import '../../../core/models/plan_models.dart';
import '../../../core/models/ticket_models.dart';

/// A pending line-level inline review comment drafted in the Git Diff tab.
class ReviewCommentDraft extends Equatable {
  final String id;
  final String targetKey;
  final String? repoLabel;
  final String? repoPath;
  final String? diffContextLabel;
  final String filePath;
  final int startLine;
  final int endLine;

  /// `'new'` for added/context lines or `'old'` for removed lines.
  final String side;
  final String hunkHeader;
  final String codeSnippet;
  final String body;

  const ReviewCommentDraft({
    required this.id,
    this.targetKey = '',
    this.repoLabel,
    this.repoPath,
    this.diffContextLabel,
    required this.filePath,
    required this.startLine,
    required this.endLine,
    this.side = 'new',
    this.hunkHeader = '',
    this.codeSnippet = '',
    required this.body,
  });

  String get lineLabel =>
      startLine == endLine ? 'Line $startLine' : 'Lines $startLine-$endLine';

  String get effectiveRepoGroupKey {
    if (targetKey.trim().isNotEmpty) return targetKey.trim();
    if (repoPath != null && repoPath!.trim().isNotEmpty) {
      return repoPath!.trim();
    }
    return '';
  }

  ReviewCommentDraft copyWith({String? targetKey, String? body}) {
    return ReviewCommentDraft(
      id: id,
      targetKey: targetKey ?? this.targetKey,
      repoLabel: repoLabel,
      repoPath: repoPath,
      diffContextLabel: diffContextLabel,
      filePath: filePath,
      startLine: startLine,
      endLine: endLine,
      side: side,
      hunkHeader: hunkHeader,
      codeSnippet: codeSnippet,
      body: body ?? this.body,
    );
  }

  @override
  List<Object?> get props => [
    id,
    targetKey,
    repoLabel,
    repoPath,
    diffContextLabel,
    filePath,
    startLine,
    endLine,
    side,
    hunkHeader,
    codeSnippet,
    body,
  ];
}

String _fenceForSnippet(String snippet) {
  var maxRun = 0;
  var current = 0;
  for (var i = 0; i < snippet.length; i++) {
    if (snippet.codeUnitAt(i) == 0x60) {
      current++;
      if (current > maxRun) maxRun = current;
    } else {
      current = 0;
    }
  }
  final len = maxRun >= 3 ? maxRun + 1 : 3;
  return '`' * len;
}

/// Formats pending single- or multi-repo inline review comments into a single
/// structured feedback message for the active Plan, Ticket, or composer.
String formatReviewBatchMessage(List<ReviewCommentDraft> drafts) {
  if (drafts.isEmpty) return '';

  final byRepo = <String, List<ReviewCommentDraft>>{};
  final uniqueFiles = <String>{};
  for (final draft in drafts) {
    final repoKey = draft.effectiveRepoGroupKey;
    byRepo.putIfAbsent(repoKey, () => []).add(draft);
    uniqueFiles.add('$repoKey\x00${draft.filePath}');
  }

  final repoCount = byRepo.length;
  final fileCount = uniqueFiles.length;
  final commentLabel = drafts.length == 1 ? 'comment' : 'comments';
  final fileLabel = fileCount == 1 ? 'file' : 'files';
  final repoLabelWord = repoCount == 1 ? 'repo' : 'repos';
  final buf = StringBuffer();

  if (repoCount > 1) {
    buf.writeln(
      'Code review feedback (${drafts.length} $commentLabel across $repoCount $repoLabelWord, $fileCount $fileLabel):',
    );
  } else {
    buf.writeln(
      'Code review feedback (${drafts.length} $commentLabel across $fileCount $fileLabel):',
    );
    final first = drafts.first;
    final hasRepoMeta =
        (first.repoPath?.trim().isNotEmpty ?? false) ||
        (first.diffContextLabel?.trim().isNotEmpty ?? false);
    if (hasRepoMeta) {
      final pathPart = first.repoPath?.trim();
      final labelPart = first.repoLabel?.trim();
      if (pathPart != null && pathPart.isNotEmpty) {
        buf.writeln(
          labelPart != null && labelPart.isNotEmpty
              ? '- **Repo**: `$labelPart` (`$pathPart`)'
              : '- **Repo**: `$pathPart`',
        );
      }
      final diffCtx = first.diffContextLabel?.trim();
      if (diffCtx != null && diffCtx.isNotEmpty) {
        buf.writeln('- **Diff**: `$diffCtx`');
      }
    }
  }

  for (final repoEntry in byRepo.entries) {
    final repoDrafts = repoEntry.value;
    if (repoCount > 1) {
      final sample = repoDrafts.first;
      final label = sample.repoLabel?.trim();
      final path = sample.repoPath?.trim();
      final diffCtx = sample.diffContextLabel?.trim();
      final metaParts = <String>[
        if (path != null && path.isNotEmpty) '`$path`',
        if (diffCtx != null && diffCtx.isNotEmpty) '`$diffCtx`',
      ];
      final headerName = (label != null && label.isNotEmpty)
          ? label
          : (path != null && path.isNotEmpty ? path : 'repository');
      buf
        ..writeln()
        ..writeln(
          metaParts.isNotEmpty
              ? '## Repo: `$headerName` (${metaParts.join(', ')})'
              : '## Repo: `$headerName`',
        );
    }

    final byFile = <String, List<ReviewCommentDraft>>{};
    for (final draft in repoDrafts) {
      byFile.putIfAbsent(draft.filePath, () => []).add(draft);
    }
    for (final entry in byFile.entries) {
      final sorted = List<ReviewCommentDraft>.from(entry.value)
        ..sort((a, b) => a.startLine.compareTo(b.startLine));
      buf
        ..writeln()
        ..writeln('### `${entry.key}`');
      for (final item in sorted) {
        final sideTag = item.side == 'old' ? ' (removed)' : '';
        buf.writeln('- **${item.lineLabel}$sideTag**: ${item.body.trim()}');
        final trimmedSnippet = item.codeSnippet.trimRight();
        if (trimmedSnippet.trim().isNotEmpty) {
          final fence = _fenceForSnippet(trimmedSnippet);
          buf.writeln('  $fence');
          for (final snippetLine in trimmedSnippet.split('\n')) {
            buf.writeln('  $snippetLine');
          }
          buf.writeln('  $fence');
        }
      }
    }
  }
  return buf.toString().trimRight();
}

enum DiffReviewTargetKind { plan, ticket, workbench }

/// Distinguishes prompts dispatched from the Git Diff tab so shell confirmation
/// toasts reflect whether the user submitted code review comments or requested
/// a CI check repair.
enum DiffPromptKind { reviewBatch, ciFixRequest }

/// Resolved destination for submitting batched inline review comments from a
/// Git Diff tab.
class DiffReviewTarget extends Equatable {
  final DiffReviewTargetKind kind;
  final int? planId;
  final String? planSlug;
  final String? planTitle;
  final String? planProject;
  final String? ticketId;
  final String? ticketLabel;

  const DiffReviewTarget._({
    required this.kind,
    this.planId,
    this.planSlug,
    this.planTitle,
    this.planProject,
    this.ticketId,
    this.ticketLabel,
  });

  const DiffReviewTarget.plan({
    required int planId,
    required String planSlug,
    required String planTitle,
    String? planProject,
  }) : this._(
         kind: DiffReviewTargetKind.plan,
         planId: planId,
         planSlug: planSlug,
         planTitle: planTitle,
         planProject: planProject,
       );

  const DiffReviewTarget.ticket({
    required String ticketId,
    required String ticketLabel,
  }) : this._(
         kind: DiffReviewTargetKind.ticket,
         ticketId: ticketId,
         ticketLabel: ticketLabel,
       );

  const DiffReviewTarget.workbench()
    : this._(kind: DiffReviewTargetKind.workbench);

  String get label => switch (kind) {
    DiffReviewTargetKind.plan => '发送到计划「${planTitle ?? planSlug ?? planId}」',
    DiffReviewTargetKind.ticket => '发送到任务 ${ticketLabel ?? ticketId}',
    DiffReviewTargetKind.workbench => '插入工作台输入框',
  };

  @override
  List<Object?> get props => [
    kind,
    planId,
    planSlug,
    planTitle,
    planProject,
    ticketId,
    ticketLabel,
  ];
}

/// Resolves where batched Diff review comments should be sent:
/// 1. Explicit Plan-originated Diff (`diffPlanId`) pointing to an active Plan
/// 2. Currently viewed active Plan in the Plans view
/// 3. Currently selected active Ticket
/// 4. Workbench composer fallback
DiffReviewTarget resolveDiffReviewTarget({
  int? diffPlanId,
  PlanDetailView? activePlanDetail,
  List<PlanSummary> knownPlans = const [],
  required bool viewingPlans,
  TicketSummary? activeTicket,
}) {
  if (diffPlanId != null) {
    final targetPlanId = diffPlanId;
    if (activePlanDetail != null && activePlanDetail.id == targetPlanId) {
      if (activePlanDetail.status.isActive) {
        return DiffReviewTarget.plan(
          planId: activePlanDetail.id,
          planSlug: activePlanDetail.slug,
          planTitle: activePlanDetail.title,
          planProject: activePlanDetail.project,
        );
      }
    } else {
      for (final plan in knownPlans) {
        if (plan.id == targetPlanId) {
          if (plan.status.isActive) {
            return DiffReviewTarget.plan(
              planId: plan.id,
              planSlug: plan.slug,
              planTitle: plan.title,
              planProject: plan.project,
            );
          }
          break;
        }
      }
    }
  }

  if (viewingPlans &&
      activePlanDetail != null &&
      activePlanDetail.status.isActive) {
    return DiffReviewTarget.plan(
      planId: activePlanDetail.id,
      planSlug: activePlanDetail.slug,
      planTitle: activePlanDetail.title,
      planProject: activePlanDetail.project,
    );
  }

  if (activeTicket != null && !activeTicket.phase.isInactive) {
    final shortName = activeTicket.shortName.trim();
    return DiffReviewTarget.ticket(
      ticketId: activeTicket.id,
      ticketLabel: shortName.isNotEmpty ? shortName : activeTicket.id,
    );
  }

  return const DiffReviewTarget.workbench();
}
