import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/platform/system_fonts.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/markdown_message_body.dart';
import '../../../git_diff/state/review_comment.dart';
import '../../../governance/state/governance_bloc.dart';
import '../../../main_session/state/main_session_bloc.dart';
import '../../../plans/state/plans_bloc.dart';
import '../../../shell/state/right_dock_cubit.dart';
import '../../../shell/state/shell_layout_cubit.dart';
import '../../../tickets/state/ticket_board_cubit.dart';
import '../../../tickets/state/ticket_detail_bloc.dart';
import '../../state/code_review_card_parser.dart';

/// Callback triggered when the user clicks "在差异中定位" on a finding.
typedef CodeReviewJumpCallback = void Function({
  required String filePath,
  int? startLine,
  int? endLine,
  String? repoPath,
});

/// Callback triggered when the user clicks "修复此项" or "应用全部修复".
typedef CodeReviewFixCallback = void Function({
  required String prompt,
  required bool applyAll,
  required int findingCount,
});

/// Structured file-grouped Code review card rendered inside [ConversationBubble]
/// when an assistant reply contains a `superagent-code-review` JSON block.
class InlineCodeReviewCard extends StatefulWidget {
  final int messageId;
  final ConversationItemView? item;
  final ParsedCodeReviewCard review;
  final CodeReviewJumpCallback? onJumpToDiff;
  final CodeReviewFixCallback? onRequestFix;

  const InlineCodeReviewCard({
    super.key,
    required this.messageId,
    this.item,
    required this.review,
    this.onJumpToDiff,
    this.onRequestFix,
  });

  @override
  State<InlineCodeReviewCard> createState() => _InlineCodeReviewCardState();
}

class _InlineCodeReviewCardState extends State<InlineCodeReviewCard> {
  String? _focusedFindingId;

  String? _resolveRepoPath(BuildContext context) {
    final explicit = widget.review.repoPath?.trim();
    if (explicit != null && explicit.isNotEmpty) return explicit;
    final dockState = context.read<RightDockCubit?>()?.state;
    if (dockState != null) {
      if (dockState.activeTab?.kind == RightPanelTabKind.diff) {
        final tab = dockState.activeTab!;
        if (tab.diffTargets.isNotEmpty) {
          return tab.diffTargets.first.repoPath.trim();
        }
        if (tab.rootPath?.trim().isNotEmpty == true) {
          return tab.rootPath!.trim();
        }
      }
      for (final tab in dockState.tabs) {
        if (tab.kind != RightPanelTabKind.diff) continue;
        if (tab.diffTargets.isNotEmpty) {
          return tab.diffTargets.first.repoPath.trim();
        }
        if (tab.rootPath?.trim().isNotEmpty == true) {
          return tab.rootPath!.trim();
        }
      }
    }
    final gov = context.read<GovernanceBloc?>()?.state;
    if (gov != null) {
      final selectedTicket = context.read<TicketDetailBloc?>()?.state.ticket;
      final scope = context
          .read<TicketBoardCubit?>()
          ?.state
          .selectedProjectScope;
      final resolved = resolveDefaultDockContext(
        selectedTicket: selectedTicket,
        selectedProjectScope: scope,
        projects: gov.projects,
      );
      return resolved.path?.trim();
    }
    return null;
  }

  void _handleJumpToDiff(BuildContext context, CodeReviewFinding finding) {
    setState(() => _focusedFindingId = finding.id);
    final repoPath = _resolveRepoPath(context);
    final customJump = widget.onJumpToDiff;
    if (customJump != null) {
      customJump(
        filePath: finding.filePath,
        startLine: finding.startLine,
        endLine: finding.endLine,
        repoPath: repoPath,
      );
      return;
    }
    final layoutCubit = context.read<ShellLayoutCubit?>();
    final dockCubit = context.read<RightDockCubit?>();
    final width = MediaQuery.sizeOf(context).width;
    layoutCubit?.openInspector(sizeClass: WindowSizeClass.fromWidth(width));
    dockCubit?.openDiffTab(
      rootPath: repoPath,
      focusFilePath: finding.filePath,
      highlightStartLine: finding.startLine,
      highlightEndLine: finding.endLine,
    );
  }

  void _handleFix(
    BuildContext context,
    List<CodeReviewFinding> findings, {
    required bool applyAll,
  }) {
    if (findings.isEmpty) return;
    final repoPath = _resolveRepoPath(context);
    final prompt = formatCodeReviewFixPrompt(
      repoPath: repoPath,
      applyAll: applyAll,
      findings: [
        for (final f in findings)
          (
            file: f.filePath,
            startLine: f.startLine,
            endLine: f.endLine,
            severityLabel: f.severity.label,
            title: f.title,
            description: f.description,
            suggestion: f.suggestion,
          ),
      ],
    );
    if (prompt.isEmpty) return;

    final customFix = widget.onRequestFix;
    if (customFix != null) {
      customFix(
        prompt: prompt,
        applyAll: applyAll,
        findingCount: findings.length,
      );
      return;
    }

    final plansBloc = context.read<PlansBloc?>();
    final plansState = plansBloc?.state;
    final layoutCubit = context.read<ShellLayoutCubit?>();
    final mainSession = context.read<MainSessionBloc?>();
    final activeTicket = context.read<TicketDetailBloc?>()?.state.ticket;
    final ticketBoard = context.read<TicketBoardCubit?>();
    final itemTicketId = widget.item?.ticketId?.trim();
    final actionLabel = applyAll ? '全部修复请求' : '单项修复请求';

    if (itemTicketId != null && itemTicketId.isNotEmpty) {
      if (mainSession != null) {
        mainSession.add(
          MainSessionReplySubmitted(ticketId: itemTicketId, text: prompt),
        );
        String? resolvedLabel;
        if (activeTicket != null && activeTicket.id == itemTicketId) {
          final shortName = activeTicket.shortName.trim();
          if (shortName.isNotEmpty) resolvedLabel = shortName;
        }
        if (resolvedLabel == null && ticketBoard != null) {
          for (final t in ticketBoard.state.tickets) {
            if (t.id == itemTicketId) {
              final shortName = t.shortName.trim();
              if (shortName.isNotEmpty) resolvedLabel = shortName;
              break;
            }
          }
        }
        final ticketLabel = resolvedLabel ?? itemTicketId;
        ActionToastScope.maybeOf(context)
            ?.showInfo('已发送$actionLabel到任务 $ticketLabel');
      }
      return;
    }

    final viewingPlans =
        layoutCubit?.state.section == NavSection.work &&
        layoutCubit?.state.boardViewMode == 'plans';

    final target = resolveDiffReviewTarget(
      activePlanDetail: plansState?.detail,
      knownPlans: plansState?.plans ?? const [],
      viewingPlans: viewingPlans,
      activeTicket: activeTicket,
    );

    if (target.kind == DiffReviewTargetKind.plan &&
        plansBloc != null &&
        target.planId != null &&
        target.planSlug != null) {
      plansBloc.add(
        PlanMessageSubmitted(
          planId: target.planId!,
          planSlug: target.planSlug!,
          text: prompt,
          project: target.planProject,
        ),
      );
      final planLabel =
          target.planTitle ?? target.planSlug ?? '${target.planId}';
      ActionToastScope.maybeOf(context)
          ?.showInfo('已发送$actionLabel到计划「$planLabel」');
      return;
    }

    if (target.kind == DiffReviewTargetKind.ticket &&
        target.ticketId != null &&
        target.ticketId!.isNotEmpty &&
        mainSession != null) {
      mainSession.add(
        MainSessionReplySubmitted(ticketId: target.ticketId!, text: prompt),
      );
      final ticketLabel = target.ticketLabel ?? target.ticketId!;
      ActionToastScope.maybeOf(context)
          ?.showInfo('已发送$actionLabel到任务 $ticketLabel');
      return;
    }

    if (mainSession != null) {
      final scope = ticketBoard?.state.selectedProjectScope;
      mainSession.add(MainSessionAskSubmitted(text: prompt, scope: scope));
      ActionToastScope.maybeOf(context)?.showInfo('已发送$actionLabel到当前会话');
    }
  }

  String _subtitleText() {
    final parts = <String>['代码评审'];
    final baseRef = widget.review.baseRef?.trim();
    if (baseRef != null && baseRef.isNotEmpty) {
      parts.add('基线 $baseRef');
    } else if (widget.review.scope == 'working') {
      parts.add('工作区变更');
    }
    final count = widget.review.findings.length;
    parts.add(count == 0 ? '无问题发现' : '$count 个发现');
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final review = widget.review;
    final grouped = review.findingsByFile;
    final hasFindings = review.findings.isNotEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (review.leadingText.isNotEmpty) ...[
          MarkdownMessageBody(
            data: review.leadingText,
            style: theme.typography.body.sm.copyWith(
              fontSize: 14,
              height: 1.55,
              color: tokens.textPrimary,
            ),
          ),
          const SizedBox(height: 10),
        ],
        Container(
          key: Key('shell.codeReview.card.${widget.messageId}'),
          decoration: BoxDecoration(
            color: tokens.card,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
            border: Border.all(color: tokens.borderSubtle),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              // Card Header
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: tokens.panel,
                  border: Border(bottom: BorderSide(color: tokens.hairline)),
                ),
                child: Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '代码评审结果',
                          style: theme.typography.body.sm.copyWith(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: tokens.textPrimary,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '·',
                          style: theme.typography.body.xs.copyWith(
                            color: tokens.textTertiary,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            _subtitleText(),
                            overflow: TextOverflow.ellipsis,
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 12,
                              color: tokens.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (hasFindings)
                      FocusableInteractiveControl(
                        key: Key(
                          'shell.codeReview.applyAll.${widget.messageId}',
                        ),
                        semanticLabel: '应用全部修复',
                        onTap: () => _handleFix(
                          context,
                          review.findings,
                          applyAll: true,
                        ),
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusSm,
                        ),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: tokens.actionBg,
                            borderRadius: BorderRadius.circular(
                              AppVisualTokens.radiusSm,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                LucideIcons.sparkles,
                                size: 13,
                                color: tokens.actionFg,
                              ),
                              const SizedBox(width: 5),
                              Text(
                                '应用全部修复',
                                style: theme.typography.body.xs.copyWith(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: tokens.actionFg,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (review.summary.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.canvas,
                    border: Border(bottom: BorderSide(color: tokens.hairline)),
                  ),
                  child: Text(
                    review.summary,
                    style: theme.typography.body.xs.copyWith(
                      fontSize: 12.5,
                      height: 1.45,
                      color: tokens.textSecondary,
                    ),
                  ),
                ),
              if (!hasFindings)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 14,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        LucideIcons.circleCheck,
                        size: 15,
                        color: tokens.statusSuccess,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '本次差异未发现需要修复的问题。',
                          style: theme.typography.body.xs.copyWith(
                            fontSize: 12.5,
                            color: tokens.textPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              else
                ..._buildFileGroups(context, grouped),
            ],
          ),
        ),
        if (review.trailingText.isNotEmpty) ...[
          const SizedBox(height: 10),
          MarkdownMessageBody(
            data: review.trailingText,
            style: theme.typography.body.sm.copyWith(
              fontSize: 14,
              height: 1.55,
              color: tokens.textPrimary,
            ),
          ),
        ],
      ],
    );
  }

  List<Widget> _buildFileGroups(
    BuildContext context,
    Map<String, List<CodeReviewFinding>> grouped,
  ) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final entries = grouped.entries.toList();
    var globalIndex = 0;
    final widgets = <Widget>[];

    for (var gIdx = 0; gIdx < entries.length; gIdx++) {
      final entry = entries[gIdx];
      final filePath = entry.key;
      final findings = entry.value;
      final isLastGroup = gIdx == entries.length - 1;

      widgets.add(
        Container(
          key: Key('shell.codeReview.fileGroup.${widget.messageId}.$gIdx'),
          decoration: BoxDecoration(
            border: isLastGroup
                ? null
                : Border(bottom: BorderSide(color: tokens.borderSubtle)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              // File group header
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: tokens.canvas,
                  border: Border(bottom: BorderSide(color: tokens.hairline)),
                ),
                child: Row(
                  children: [
                    Icon(
                      LucideIcons.code,
                      size: 13.5,
                      color: tokens.textSecondary,
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        filePath,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: buildMonoTextStyle(
                          base: theme.typography.body.xs,
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: tokens.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.hover,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusXs,
                        ),
                      ),
                      child: Text(
                        '${findings.length} 个发现',
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w500,
                          color: tokens.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              // Findings in this file
              for (var fIdx = 0; fIdx < findings.length; fIdx++)
                _buildFindingRow(
                  context,
                  finding: findings[fIdx],
                  globalIndex: globalIndex++,
                  showTopDivider: fIdx > 0,
                ),
            ],
          ),
        ),
      );
    }

    return widgets;
  }

  Widget _buildFindingRow(
    BuildContext context, {
    required CodeReviewFinding finding,
    required int globalIndex,
    required bool showTopDivider,
  }) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final focused = _focusedFindingId == finding.id;
    final lineLabel = finding.lineLabel;

    final (badgeBg, badgeFg) = switch (finding.severity) {
      CodeReviewSeverity.important => (tokens.dangerSurface, tokens.dangerText),
      CodeReviewSeverity.preExisting => (
        tokens.statusWarningSurface,
        tokens.statusWarning,
      ),
      CodeReviewSeverity.nit => (tokens.hover, tokens.textSecondary),
    };

    return Container(
      key: Key('shell.codeReview.finding.${widget.messageId}.$globalIndex'),
      decoration: BoxDecoration(
        color: focused ? tokens.statusInfoSurface : tokens.card,
        border: Border(
          top: showTopDivider
              ? BorderSide(color: tokens.hairline)
              : BorderSide.none,
          left: focused
              ? BorderSide(color: tokens.statusInfo, width: 2.5)
              : BorderSide.none,
        ),
      ),
      padding: EdgeInsets.fromLTRB(focused ? 11.5 : 14, 9, 14, 9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: Wrap(
                  spacing: 7,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: badgeBg,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusXs,
                        ),
                      ),
                      child: Text(
                        finding.severity.label,
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: badgeFg,
                        ),
                      ),
                    ),
                    if (lineLabel != null)
                      Text(
                        lineLabel,
                        style:
                            buildMonoTextStyle(
                              base: theme.typography.body.xs,
                              fontSize: 11.5,
                              color: tokens.textSecondary,
                            ).copyWith(
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                      ),
                    Text(
                      finding.title,
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 12.5,
                        fontWeight: focused ? FontWeight.w600 : FontWeight.w500,
                        color: tokens.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  _FindingActionButton(
                    key: Key(
                      'shell.codeReview.jump.${widget.messageId}.$globalIndex',
                    ),
                    icon: LucideIcons.locateFixed,
                    label: '在差异中定位',
                    onTap: () => _handleJumpToDiff(context, finding),
                  ),
                  _FindingActionButton(
                    key: Key(
                      'shell.codeReview.fixOne.${widget.messageId}.$globalIndex',
                    ),
                    icon: LucideIcons.wrench,
                    label: '修复此项',
                    onTap: () =>
                        _handleFix(context, [finding], applyAll: false),
                  ),
                ],
              ),
            ],
          ),
          if (finding.description.isNotEmpty) ...[
            const SizedBox(height: 5),
            Text(
              finding.description,
              style: theme.typography.body.xs.copyWith(
                fontSize: 12,
                height: 1.45,
                color: tokens.textSecondary,
              ),
            ),
          ],
          if (finding.suggestion.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              '建议：${finding.suggestion}',
              style: theme.typography.body.xs.copyWith(
                fontSize: 11.5,
                height: 1.4,
                color: tokens.textTertiary,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _FindingActionButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _FindingActionButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return FocusableInteractiveControl(
      semanticLabel: label,
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: tokens.canvas,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
          border: Border.all(color: tokens.borderSubtle),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 12.5, color: tokens.textSecondary),
            const SizedBox(width: 4),
            Text(
              label,
              style: theme.typography.body.xs.copyWith(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: tokens.textPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
