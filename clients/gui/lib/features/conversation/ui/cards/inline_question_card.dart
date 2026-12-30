import 'package:equatable/equatable.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/models/hub_models.dart';
import '../../../../core/ui_labels.dart';
import '../../../connect/state/connection_bloc.dart';
import '../../../main_session/state/main_session_bloc.dart';
import '../../../plans/state/plans_bloc.dart';
import '../../../shell/state/shell_layout_cubit.dart';
import '../../../tickets/state/ticket_board_cubit.dart';
import '../../../tickets/state/ticket_detail_bloc.dart';
import '../../../tickets/ui/shared/ticket_actions.dart';
import '../../../../core/widgets/animated_disclosure.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/app_tooltip.dart';
import '../../../../core/widgets/editorial_card_primitives.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/form_error_banner.dart';
import '../../../../core/widgets/formatting.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/quote_intent_scope.dart';
import '../../../../core/widgets/status_indicators.dart';
import 'question_context_block.dart';

/// Neutral positional marker shown on an option (`A`, `B`, …).
///
/// Option keys stay an internal selection id for `questions/answer.selectedKeys`;
/// the card only ever shows this position-based letter, so model-authored keys
/// like `fc4_no_push` never reach the person.
String _optionMarker(int index) => String.fromCharCode(65 + index);

bool _isRecommendedOption(QuestionOptionMeta opt) {
  final text = '${opt.label ?? ''} ${opt.description ?? ''}'.toLowerCase();
  return text.contains('推荐') ||
      text.contains('默认') ||
      text.contains('recommended');
}

class _OptionSelectorIndicator extends StatelessWidget {
  final bool multiSelect;
  final bool selected;

  const _OptionSelectorIndicator({
    required this.multiSelect,
    required this.selected,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    if (multiSelect) {
      return Container(
        width: 17,
        height: 17,
        decoration: BoxDecoration(
          color: selected ? tokens.textPrimary : Colors.transparent,
          borderRadius: BorderRadius.circular(AppVisualTokens.radius2xs),
          border: Border.all(
            color: selected ? tokens.textPrimary : tokens.borderFocus,
            width: 1.5,
          ),
        ),
        child: selected
            ? Icon(FLucideIcons.check, size: 11.5, color: tokens.canvas)
            : null,
      );
    }
    return Container(
      width: 17,
      height: 17,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: selected ? tokens.textPrimary : tokens.borderFocus,
          width: selected ? 1.8 : 1.5,
        ),
      ),
      child: selected
          ? Center(
              child: Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: tokens.textPrimary,
                ),
              ),
            )
          : null,
    );
  }
}

/// Standalone interactive card for `ask_user_question` across Router, Role, and PlanSession.
///
/// Supports 1–5 questions per card, single-select and multi-select options, per-question
/// lightweight free-text input, top-right progress & question switching, and in-place
/// settlement (`questions/answer`) without emitting a duplicate quoted `person` bubble.
class InlineQuestionCard extends StatefulWidget {
  final QuestionCardMeta card;

  const InlineQuestionCard({super.key, required this.card});

  @override
  State<InlineQuestionCard> createState() => _InlineQuestionCardState();
}

class _InlineQuestionCardState extends State<InlineQuestionCard> {
  int _index = 0;
  bool _submitting = false;
  String? _error;
  QuestionCardMeta? _localOverride;

  final Map<String, List<String>> _selectedByQuestion = {};
  final Map<String, TextEditingController> _controllers = {};
  bool _rememberEnabled = false;
  String? _rememberScopeKind;
  final TextEditingController _rememberKeyCtrl = TextEditingController();

  QuestionCardMeta get _card {
    final local = _localOverride;
    if (local != null && local.questionId == widget.card.questionId) {
      return local;
    }
    return widget.card;
  }

  TextEditingController _controllerFor(String qid) {
    return _controllers.putIfAbsent(qid, () {
      final ctrl = TextEditingController();
      ctrl.addListener(() {
        if (mounted) setState(() {});
      });
      return ctrl;
    });
  }

  @override
  void didUpdateWidget(covariant InlineQuestionCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.card.questionId != widget.card.questionId ||
        oldWidget.card.status != widget.card.status) {
      _localOverride = null;
      _error = null;
      if (oldWidget.card.questionId != widget.card.questionId) {
        _index = 0;
        _rememberEnabled = false;
        _rememberScopeKind = null;
        _rememberKeyCtrl.clear();
        _selectedByQuestion.clear();
        for (final c in _controllers.values) {
          c.dispose();
        }
        _controllers.clear();
      }
    }
  }

  @override
  void dispose() {
    _rememberKeyCtrl.dispose();
    for (final c in _controllers.values) {
      c.dispose();
    }
    _controllers.clear();
    super.dispose();
  }

  bool _isQuestionAnsweredDraft(QuestionItemMeta q) {
    final picks = _selectedByQuestion[q.id];
    if (picks != null && picks.isNotEmpty) return true;
    final text = _controllers[q.id]?.text.trim() ?? '';
    return text.isNotEmpty;
  }

  int _answeredDraftCount(List<QuestionItemMeta> questions) {
    var count = 0;
    for (final q in questions) {
      if (_isQuestionAnsweredDraft(q)) count += 1;
    }
    return count;
  }

  int _firstUnansweredIndex(List<QuestionItemMeta> questions) {
    for (var i = 0; i < questions.length; i++) {
      if (!_isQuestionAnsweredDraft(questions[i])) return i;
    }
    return -1;
  }

  void _toggleOption(QuestionItemMeta q, QuestionOptionMeta opt) {
    if (_submitting) return;
    final card = _card;
    // Fast 1-tap path for single-question single-select cards.
    if (card.questions.length == 1 && !q.multiSelect) {
      final freeText = _controllers[q.id]?.text.trim();
      _submitAnswers([
        QuestionAnswerMeta(
          questionId: q.id,
          selectedKeys: [opt.key],
          text: (freeText != null && freeText.isNotEmpty) ? freeText : null,
        ),
      ]);
      return;
    }
    setState(() {
      _error = null;
      final cur = List<String>.from(_selectedByQuestion[q.id] ?? const []);
      if (q.multiSelect) {
        if (cur.contains(opt.key)) {
          cur.remove(opt.key);
        } else {
          cur.add(opt.key);
        }
      } else {
        if (cur.length == 1 && cur.first == opt.key) {
          cur.clear();
        } else {
          cur
            ..clear()
            ..add(opt.key);
        }
      }
      _selectedByQuestion[q.id] = cur;
    });
  }

  List<QuestionAnswerMeta> _collectDraftAnswers(
    List<QuestionItemMeta> questions,
  ) {
    final out = <QuestionAnswerMeta>[];
    for (final q in questions) {
      final picks = List<String>.from(_selectedByQuestion[q.id] ?? const []);
      final text = _controllers[q.id]?.text.trim() ?? '';
      if (picks.isEmpty && text.isEmpty) continue;
      out.add(
        QuestionAnswerMeta(
          questionId: q.id,
          selectedKeys: picks,
          text: text.isNotEmpty ? text : null,
        ),
      );
    }
    return out;
  }

  void _submitSingleFreeText(QuestionItemMeta q) {
    if (_submitting) return;
    final text = _controllers[q.id]?.text.trim() ?? '';
    final picks = List<String>.from(_selectedByQuestion[q.id] ?? const []);
    if (text.isEmpty && picks.isEmpty) return;
    _submitAnswers([
      QuestionAnswerMeta(
        questionId: q.id,
        selectedKeys: picks,
        text: text.isNotEmpty ? text : null,
      ),
    ]);
  }

  void _submitAllDrafts() {
    if (_submitting) return;
    final questions = _card.questions;
    final missing = _firstUnansweredIndex(questions);
    if (missing >= 0) {
      setState(() {
        _index = missing;
        _error = '请先完成第 ${missing + 1} 题的回答';
      });
      return;
    }
    final answers = _collectDraftAnswers(questions);
    if (answers.isEmpty) return;
    _submitAnswers(answers);
  }

  /// Settles a card the person no longer wants to answer. The Hub may already
  /// have settled it (ticket ended, a human reply, a newer question): the
  /// route answers 409 without the settled card, so the owning bloc re-reads
  /// the row that carries it.
  Future<void> _dismiss() async {
    final connBloc = context.read<ConnectionBloc?>();
    final mainSession = context.read<MainSessionBloc?>();
    if (connBloc?.state.isConnected != true ||
        mainSession == null ||
        _submitting) {
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final updated = await mainSession.dismissQuestion(_card.questionId);
      if (!mounted || updated == null) return;
      final merged = _card.copyWith(
        status: updated.status,
        answeredBy: updated.answeredBy,
        answeredAt: updated.answeredAt,
      );
      setState(() {
        _submitting = false;
        _localOverride = merged;
      });
      _publishResolved(merged);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = _isAlreadySettled(e)
            ? '该提问已在服务端结算，正在刷新状态…'
            : formatHubError(e, fallbackPrefix: '关闭提问失败');
      });
      _requestRefresh();
    }
  }

  bool _isAlreadySettled(Object error) =>
      error is SuperAgentApiException && error.status == 409;

  Future<void> _setSnooze(Duration? duration) async {
    final connBloc = context.read<ConnectionBloc?>();
    final mainSession = context.read<MainSessionBloc?>();
    if (connBloc?.state.isConnected != true ||
        mainSession == null ||
        _submitting) {
      return;
    }
    final until = duration == null
        ? null
        : DateTime.now().millisecondsSinceEpoch + duration.inMilliseconds;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await mainSession.setQuestionSnooze(
        questionId: _card.questionId,
        snoozedUntil: until,
      );
      if (!mounted) return;
      final merged = _card.copyWith(
        snoozedUntil: until,
        clearSnoozedUntil: until == null,
      );
      setState(() {
        _submitting = false;
        _localOverride = merged;
      });
      _publishResolved(merged);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = formatHubError(
          e,
          fallbackPrefix: duration == null ? '恢复提醒失败' : '暂缓失败',
        );
      });
    }
  }

  /// Asks the blocs that own the conversation row to re-read the card.
  void _requestRefresh() {
    final card = _card;
    context.read<MainSessionBloc?>()?.add(
      MainSessionQuestionRefreshRequested(questionId: card.questionId),
    );
    final planId = card.planId;
    if (planId != null) {
      context.read<PlansBloc?>()?.add(
        PlanConversationRequested(planId, reset: true),
      );
    }
  }

  void _publishResolved(QuestionCardMeta merged) {
    context.read<MainSessionBloc?>()?.add(MainSessionQuestionResolved(merged));
    context.read<PlansBloc?>()?.add(PlanQuestionResolved(merged));
    context.read<MainSessionBloc?>()?.add(const MainSessionPolled());
  }

  ({String? projectName, String? roleName}) _resolveRememberTargets(
    BuildContext context,
    QuestionCardMeta card,
  ) {
    final roleName = card.role?.trim().isNotEmpty == true
        ? card.role!.trim()
        : null;
    final projectName = _resolveProjectName(context, card);
    return (projectName: projectName, roleName: roleName);
  }

  String _effectiveRememberScopeKind(
    ({String? projectName, String? roleName}) targets,
  ) {
    final chosen = _rememberScopeKind;
    if (chosen == 'project' && targets.projectName != null) return 'project';
    if (chosen == 'role' && targets.roleName != null) return 'role';
    if (chosen == 'global') return 'global';
    if (targets.projectName != null) return 'project';
    if (targets.roleName != null) return 'role';
    return 'global';
  }

  Future<void> _submitAnswers(List<QuestionAnswerMeta> answers) async {
    final connBloc = context.read<ConnectionBloc?>();
    final mainSession = context.read<MainSessionBloc?>();
    if (connBloc?.state.isConnected != true ||
        mainSession == null ||
        _submitting) {
      return;
    }
    QuestionRememberOption? remember;
    if (_rememberEnabled) {
      final roleName = _card.role?.trim().isNotEmpty == true
          ? _card.role!.trim()
          : null;
      final projectName = _readProjectNameWithoutWatch(context, _card);
      final targets = (projectName: projectName, roleName: roleName);
      final kind = _effectiveRememberScopeKind(targets);
      final scopeId = switch (kind) {
        'project' => targets.projectName,
        'role' => targets.roleName,
        _ => null,
      };
      final keyText = _rememberKeyCtrl.text.trim();
      remember = QuestionRememberOption(
        scopeKind: kind,
        scopeId: scopeId,
        key: keyText.isNotEmpty ? keyText : null,
      );
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final updated = await mainSession.answerQuestion(
        questionId: _card.questionId,
        answers: answers,
        remember: remember,
      );
      if (!mounted || updated == null) return;
      final merged = _card.copyWith(
        status: updated.status,
        answers: updated.answers.isNotEmpty ? updated.answers : answers,
        answeredBy: updated.answeredBy,
        answeredAt: updated.answeredAt,
      );
      setState(() {
        _submitting = false;
        _localOverride = merged;
      });
      _publishResolved(merged);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = _isAlreadySettled(e)
            ? '该提问已在服务端结算，正在刷新状态…'
            : formatHubError(e, fallbackPrefix: '提交回答失败');
      });
      if (_isAlreadySettled(e)) _requestRefresh();
    }
  }

  String _formatAnswerLine(QuestionItemMeta q, QuestionAnswerMeta? ans) {
    if (ans == null) return '未作答';
    final parts = <String>[];
    for (final k in ans.selectedKeys) {
      final optionIndex = q.options.indexWhere((o) => o.key == k);
      final label = optionIndex >= 0 ? q.options[optionIndex].label : null;
      parts.add(label != null ? '${_optionMarker(optionIndex)} · $label' : k);
    }
    final text = ans.text?.trim();
    if (text != null && text.isNotEmpty) {
      parts.add(parts.isEmpty ? text : '补充：$text');
    }
    return parts.isEmpty ? '未作答' : parts.join('；');
  }

  String? _readTicketProjectName(
    TicketBoardState? boardState,
    QuestionCardMeta card,
  ) {
    if (boardState != null &&
        card.ticketId != null &&
        card.ticketId!.isNotEmpty) {
      final ticket = boardState.summaryById(card.ticketId);
      if (ticket != null) {
        final scope = realProjectScope(ticket);
        if (scope != null && scope.isNotEmpty) return scope;
      }
    }
    return null;
  }

  String? _readPlanProjectName(PlansState? plansState, QuestionCardMeta card) {
    if (plansState != null) {
      if (card.planId != null && plansState.detail?.id == card.planId) {
        final detailProj = plansState.detail?.project?.trim();
        if (detailProj != null && detailProj.isNotEmpty) return detailProj;
      }
      final matched =
          (card.planId != null ? plansState.plansById[card.planId!] : null) ??
          plansState.planBySlug(card.planSlug);
      final proj = matched?.project?.trim();
      if (proj != null && proj.isNotEmpty) return proj;
    }
    return null;
  }

  String? _readProjectNameFrom(
    TicketBoardState? boardState,
    PlansState? plansState,
    QuestionCardMeta card,
  ) =>
      _readTicketProjectName(boardState, card) ??
      _readPlanProjectName(plansState, card);

  String? _resolveProjectName(BuildContext context, QuestionCardMeta card) {
    final ticketProject = context.select<TicketBoardCubit?, String?>(
      (c) => _readTicketProjectName(c?.state, card),
    );
    final planProject = context.select<PlansBloc?, String?>(
      (b) => _readPlanProjectName(b?.state, card),
    );
    return ticketProject ?? planProject;
  }

  String? _readProjectNameWithoutWatch(
    BuildContext context,
    QuestionCardMeta card,
  ) {
    final boardState = context.read<TicketBoardCubit?>()?.state;
    final plansState = context.read<PlansBloc?>()?.state;
    return _readProjectNameFrom(boardState, plansState, card);
  }

  String? _resolveProjectTag(BuildContext context, QuestionCardMeta card) {
    final name = _resolveProjectName(context, card);
    return name != null ? '#$name' : null;
  }

  String _quoteSummary(QuestionCardMeta card) {
    final title = card.title?.trim().isNotEmpty == true
        ? card.title!.trim()
        : '需要你的确认';
    if (card.questions.isEmpty) return title;
    final safeIdx = _index.clamp(0, card.questions.length - 1);
    final prompt = card.questions[safeIdx].prompt.trim();
    return prompt.isEmpty ? title : '$title\n$prompt';
  }

  Widget _buildHeader(BuildContext context, QuestionCardMeta card) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final questions = card.questions;
    final hasMultiQuestions =
        card.isPending && !card.isAgentTargeted && questions.length > 1;
    final answeredCount = hasMultiQuestions
        ? _answeredDraftCount(questions)
        : 0;
    final canDismiss = card.isPending && !card.isAgentTargeted;

    final (
      StatusTone tone,
      bool liveDot,
      String statusLabel,
      bool statusMuted,
    ) = switch (card.status) {
      'answered' => (
        StatusTone.success,
        false,
        questionStatusLabel(card.status, isAgentTargeted: card.isAgentTargeted),
        false,
      ),
      'declined' => (
        StatusTone.muted,
        false,
        questionStatusLabel(card.status, isAgentTargeted: card.isAgentTargeted),
        true,
      ),
      'dismissed' => (
        StatusTone.muted,
        false,
        questionStatusLabel(card.status, isAgentTargeted: card.isAgentTargeted),
        true,
      ),
      _ => (
        card.isAgentTargeted ? StatusTone.live : StatusTone.attention,
        card.isAgentTargeted,
        questionStatusLabel(card.status, isAgentTargeted: card.isAgentTargeted),
        false,
      ),
    };

    final projectTag = _resolveProjectTag(context, card);
    final elapsed = card.createdAt > 0
        ? formatCompactElapsed(card.createdAt)
        : null;
    final metaParts = <String>[
      if (card.planSlug != null && card.planSlug!.isNotEmpty)
        '@plan:${card.planSlug}',
      ?projectTag,
    ];

    final cardTitle = card.title?.trim().isNotEmpty == true
        ? card.title!.trim()
        : questionDefaultTitle(isAgentTargeted: card.isAgentTargeted);

    final trailing = (hasMultiQuestions || canDismiss)
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (hasMultiQuestions)
                Container(
                  key: Key('shell.questionCard.progress.${card.questionId}'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.hover,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusSm,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      AppIconButton(
                        key: Key('shell.questionCard.prev.${card.questionId}'),
                        semanticLabel: '上一题',
                        variant: FButtonVariant.ghost,
                        size: FButtonSizeVariant.xs,
                        onPress: (_submitting || _index <= 0)
                            ? null
                            : () => setState(() {
                                _error = null;
                                _index -= 1;
                              }),
                        child: const Icon(FLucideIcons.chevronLeft, size: 13),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Text(
                          '${_index + 1} / ${questions.length} · 已答 $answeredCount',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: tokens.textPrimary,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      AppIconButton(
                        key: Key('shell.questionCard.next.${card.questionId}'),
                        semanticLabel: '下一题',
                        variant: FButtonVariant.ghost,
                        size: FButtonSizeVariant.xs,
                        onPress: (_submitting || _index >= questions.length - 1)
                            ? null
                            : () => setState(() {
                                _error = null;
                                _index += 1;
                              }),
                        child: const Icon(FLucideIcons.chevronRight, size: 13),
                      ),
                    ],
                  ),
                ),
              if (canDismiss) ...[
                if (hasMultiQuestions) const SizedBox(width: 4),
                AppIconButton(
                  key: Key('shell.questionCard.dismiss.${card.questionId}'),
                  semanticLabel: '关闭这个提问',
                  variant: FButtonVariant.ghost,
                  size: FButtonSizeVariant.xs,
                  onPress: _submitting ? null : _dismiss,
                  child: Icon(
                    FLucideIcons.x,
                    size: 13.5,
                    color: tokens.textTertiary,
                  ),
                ),
              ],
            ],
          )
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        EditorialMetaHeader(
          leading: StatusIcon(tone: tone, live: liveDot, size: 13.5),
          statusLabel: statusLabel,
          statusKey: Key('shell.questionCard.status.${card.questionId}'),
          statusMuted: statusMuted,
          elapsed: elapsed,
          metaSegments: metaParts,
          extraWidgets: [
            if (card.isPending && !card.isAgentTargeted && card.isSnoozed)
              Text(
                '已暂缓',
                key: Key('shell.questionCard.snoozedBadge.${card.questionId}'),
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                  color: tokens.textTertiary,
                ),
              ),
          ],
          trailing: trailing,
        ),
        const SizedBox(height: 10),
        Text(
          cardTitle,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: theme.typography.body.md.copyWith(
            fontSize: 15.5,
            fontWeight: FontWeight.w600,
            color: tokens.textPrimary,
            height: 1.35,
          ),
        ),
      ],
    );
  }

  void _openTicket(BuildContext context, String ticketId) {
    openTicketInRightPanel(context, ticketId, tab: InspectorTab.tasks);
  }

  Widget _buildSourceChip({
    required BuildContext context,
    required Key chipKey,
    required IconData icon,
    required String label,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    final tokens = context.visualTokens;
    return AppTooltip(
      message: tooltip,
      excludeFromSemantics: true,
      child: FocusableInteractiveControl(
        key: chipKey,
        button: true,
        semanticLabel: tooltip,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
        onTap: onTap,
        builder: (_, hovered, _) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(
            color: hovered ? tokens.hover : null,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
            border: Border.all(color: tokens.borderSubtle),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 12, color: tokens.textTertiary),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                    color: tokens.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget? _buildSourceChips(BuildContext context, QuestionCardMeta card) {
    final plansBloc = context.read<PlansBloc?>();
    final layoutCubit = context.read<ShellLayoutCubit?>();
    final detailBloc = context.read<TicketDetailBloc?>();
    final planId = card.planId;
    final rawPlanSlug = card.planSlug?.trim() ?? '';
    final rawOwnTicketId = card.ticketId?.trim() ?? '';
    final canOpenPlan =
        planId != null &&
        planId > 0 &&
        plansBloc != null &&
        layoutCubit != null;
    final canOpenTickets = detailBloc != null;
    final ticketTitles = context
        .select<TicketBoardCubit?, _QuestionTicketTitles>((c) {
          if (!canOpenTickets || c == null) {
            return const _QuestionTicketTitles();
          }
          final state = c.state;
          final ownTitle = rawOwnTicketId.isNotEmpty
              ? (state.summaryById(rawOwnTicketId)?.displayTitle.trim() ?? '')
              : '';
          if (card.relatedTicketIds.isEmpty) {
            return _QuestionTicketTitles(ownTitle: ownTitle);
          }
          final related = <String, String>{};
          for (final tid in card.relatedTicketIds) {
            if (tid.isEmpty || tid == rawOwnTicketId) continue;
            final title = state.summaryById(tid)?.displayTitle.trim() ?? '';
            if (title.isNotEmpty) {
              related[tid] = title;
            }
          }
          return _QuestionTicketTitles(
            ownTitle: ownTitle,
            relatedTitles: related,
          );
        });

    final chips = <Widget>[];
    if (canOpenPlan) {
      final planLabel = rawPlanSlug.isNotEmpty
          ? '查看计划 · @plan:$rawPlanSlug'
          : '查看计划 #$planId';
      chips.add(
        _buildSourceChip(
          context: context,
          chipKey: Key('shell.questionCard.openPlan.${card.questionId}'),
          icon: FLucideIcons.listChecks,
          label: planLabel,
          tooltip: planLabel,
          onTap: () {
            plansBloc.add(PlanSelected(planId));
            layoutCubit.openWork(mode: 'plans');
          },
        ),
      );
    }
    if (canOpenTickets && rawOwnTicketId.isNotEmpty) {
      final liveTitle = ticketTitles.ownTitle;
      final tooltip = liveTitle.isNotEmpty
          ? '$liveTitle ($rawOwnTicketId)'
          : '查看工单 $rawOwnTicketId';
      chips.add(
        _buildSourceChip(
          context: context,
          chipKey: Key(
            'shell.questionCard.openTicket.${card.questionId}.$rawOwnTicketId',
          ),
          icon: FLucideIcons.squareArrowOutUpRight,
          label: rawOwnTicketId,
          tooltip: tooltip,
          onTap: () => _openTicket(context, rawOwnTicketId),
        ),
      );
    }
    if (canOpenTickets && card.relatedTicketIds.isNotEmpty) {
      for (final tid in card.relatedTicketIds) {
        if (tid.isEmpty || tid == rawOwnTicketId) continue;
        final liveTitle = ticketTitles.relatedTitles[tid] ?? '';
        final tooltip = liveTitle.isNotEmpty
            ? '$liveTitle ($tid)'
            : '查看关联任务 $tid';
        chips.add(
          _buildSourceChip(
            context: context,
            chipKey: Key(
              'shell.questionCard.relatedTicket.${card.questionId}.$tid',
            ),
            icon: FLucideIcons.fileText,
            label: tid,
            tooltip: tooltip,
            onTap: () => _openTicket(context, tid),
          ),
        );
      }
    }
    if (chips.isEmpty) return null;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Wrap(spacing: 6, runSpacing: 6, children: chips),
    );
  }

  Widget _buildPendingFooter(BuildContext context, QuestionCardMeta card) {
    final tokens = context.visualTokens;
    final quoteScope = QuoteIntentScope.maybeOf(context);
    final handleLabel = (card.role != null && card.role!.trim().isNotEmpty)
        ? card.role!.trim()
        : (card.planSlug != null && card.planSlug!.trim().isNotEmpty)
        ? 'plan:${card.planSlug!.trim()}'
        : (card.ticketId != null && card.ticketId!.trim().isNotEmpty)
        ? card.ticketId!.trim()
        : 'router';

    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(
            FLucideIcons.squareTerminal,
            size: 13,
            color: tokens.textTertiary,
          ),
          const SizedBox(width: 5),
          Expanded(
            child: Text(
              '@$handleLabel',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                color: tokens.textTertiary,
                height: 1.25,
              ),
            ),
          ),
          if (quoteScope != null) ...[
            const SizedBox(width: 6),
            EditorialGhostAction(
              key: Key('shell.questionCard.quote.${card.questionId}'),
              icon: FLucideIcons.quote,
              label: '引用',
              tooltip: '引用到输入框',
              onTap: () => quoteScope.handleQuote(_quoteSummary(card)),
            ),
          ],
          const SizedBox(width: 4),
          if (card.isSnoozed)
            EditorialGhostAction(
              key: Key('shell.questionCard.unsnooze.${card.questionId}'),
              icon: FLucideIcons.bellRing,
              label: '恢复提醒',
              foregroundColor: tokens.textPrimary,
              onTap: _submitting ? null : () => _setSnooze(null),
            )
          else
            EditorialSnoozeMenu(
              triggerKey: Key(
                'shell.questionCard.snoozeTrigger.${card.questionId}',
              ),
              key4h: Key('shell.questionCard.snooze.4h.${card.questionId}'),
              key1d: Key('shell.questionCard.snooze.1d.${card.questionId}'),
              key3d: Key('shell.questionCard.snooze.3d.${card.questionId}'),
              disabled: _submitting,
              onSnooze: _setSnooze,
            ),
        ],
      ),
    );
  }

  Widget _buildPendingBody(BuildContext context, QuestionCardMeta card) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final questions = card.questions;
    if (questions.isEmpty) return const SizedBox.shrink();
    final safeIdx = _index.clamp(0, questions.length - 1);
    final q = questions[safeIdx];
    final selectedKeys = _selectedByQuestion[q.id] ?? const <String>[];
    final controller = _controllerFor(q.id);
    final isSingleOneTap = questions.length == 1 && !q.multiSelect;
    final answeredCount = _answeredDraftCount(questions);
    final allAnswered = answeredCount == questions.length;
    final remaining = questions.length - answeredCount;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 6),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(
                questions.length > 1 ? '${safeIdx + 1}. ${q.prompt}' : q.prompt,
                style: theme.typography.body.sm.copyWith(
                  fontSize: 13.5,
                  height: 1.55,
                  fontWeight: FontWeight.w400,
                  color: tokens.textSecondary,
                ),
              ),
            ),
            if (q.multiSelect) ...[
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  '多选',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                    color: tokens.textTertiary,
                  ),
                ),
              ),
            ],
          ],
        ),
        if (q.options.isNotEmpty) ...[
          const SizedBox(height: 14),
          for (final (optIndex, opt) in q.options.indexed) ...[
            () {
              final isSelected = selectedKeys.contains(opt.key);
              final isRecommended = _isRecommendedOption(opt);
              return Material(
                type: MaterialType.transparency,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: Key(
                    'shell.questionCard.option.${card.questionId}.${q.id}.${opt.key}',
                  ),
                  borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
                  hoverColor: tokens.hover,
                  onTap: _submitting ? null : () => _toggleOption(q, opt),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 8,
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 1.5),
                          child: _OptionSelectorIndicator(
                            multiSelect: q.multiSelect,
                            selected: isSelected,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Padding(
                          padding: const EdgeInsets.only(top: 2.5),
                          child: Text(
                            _optionMarker(optIndex),
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w500,
                              color: isSelected
                                  ? tokens.textPrimary
                                  : tokens.textTertiary,
                              height: 1.2,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                opt.label ?? opt.key,
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: isSelected || isRecommended
                                      ? FontWeight.w600
                                      : FontWeight.w400,
                                  color: tokens.textPrimary,
                                  height: 1.4,
                                ),
                              ),
                              if (opt.description != null &&
                                  opt.description!.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  opt.description!,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: tokens.textTertiary,
                                    height: 1.45,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        if (isRecommended)
                          Padding(
                            padding: const EdgeInsets.only(left: 10, top: 2),
                            child: Text(
                              '推荐',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w400,
                                color: tokens.textTertiary,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              );
            }(),
            const SizedBox(height: 2),
          ],
          const SizedBox(height: 2),
        ] else ...[
          const SizedBox(height: 10),
        ],
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              SizedBox(
                width: 17,
                child: Icon(
                  FLucideIcons.pencil,
                  size: 14.5,
                  color: tokens.textTertiary,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: KeyedSubtree(
                  key: Key(
                    'shell.questionCard.input.${card.questionId}.${q.id}',
                  ),
                  child: Semantics(
                    label: q.prompt,
                    child: FTextField(
                      key: ValueKey('q-field-${card.questionId}-${q.id}'),
                      control: FTextFieldControl.managed(
                        controller: controller,
                      ),
                      enabled: !_submitting,
                      textInputAction: isSingleOneTap
                          ? TextInputAction.done
                          : TextInputAction.next,
                      onSubmit: isSingleOneTap
                          ? (_) => _submitSingleFreeText(q)
                          : (_) {
                              if (safeIdx < questions.length - 1) {
                                setState(() => _index = safeIdx + 1);
                              } else if (allAnswered) {
                                _submitAllDrafts();
                              }
                            },
                      hint:
                          q.freeTextPlaceholder ??
                          (q.options.isEmpty ? '输入你的回答…' : '自定义输入…'),
                    ),
                  ),
                ),
              ),
              if (isSingleOneTap) ...[
                const SizedBox(width: 6),
                AppIconButton(
                  key: Key('shell.questionCard.send.${card.questionId}'),
                  semanticLabel: '发送回答',
                  variant: FButtonVariant.ghost,
                  size: FButtonSizeVariant.xs,
                  onPress:
                      (_submitting ||
                          (controller.text.trim().isEmpty &&
                              selectedKeys.isEmpty))
                      ? null
                      : () => _submitSingleFreeText(q),
                  child: const Icon(FLucideIcons.send, size: 13),
                ),
              ],
            ],
          ),
        ),
        if (!isSingleOneTap) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              if (questions.length > 1) ...[
                FButton(
                  variant: FButtonVariant.outline,
                  size: FButtonSizeVariant.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPress: (_submitting || safeIdx <= 0)
                      ? null
                      : () => setState(() {
                          _error = null;
                          _index = safeIdx - 1;
                        }),
                  child: const Text('上一题'),
                ),
                const SizedBox(width: 6),
                if (safeIdx < questions.length - 1)
                  FButton(
                    variant: FButtonVariant.secondary,
                    size: FButtonSizeVariant.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPress: _submitting
                        ? null
                        : () => setState(() {
                            _error = null;
                            _index = safeIdx + 1;
                          }),
                    child: const Text('下一题'),
                  ),
              ],
              const Spacer(),
              if (!allAnswered && questions.length > 1)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: FocusableInteractiveControl(
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusXs,
                    ),
                    onTap: _submitting
                        ? null
                        : () {
                            final missing = _firstUnansweredIndex(questions);
                            if (missing >= 0) {
                              setState(() => _index = missing);
                            }
                          },
                    builder: (context, hovered, _) => DecoratedBox(
                      decoration: BoxDecoration(
                        color: hovered ? tokens.hover : Colors.transparent,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusXs,
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 2,
                        ),
                        child: Text(
                          '还有 $remaining 题未答',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: hovered
                                ? tokens.textSecondary
                                : tokens.textTertiary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              FButton(
                key: Key('shell.questionCard.submit.${card.questionId}'),
                variant: FButtonVariant.primary,
                size: FButtonSizeVariant.xs,
                mainAxisSize: MainAxisSize.min,
                onPress: (_submitting || !allAnswered)
                    ? null
                    : _submitAllDrafts,
                child: Text(_submitting ? '提交中…' : '提交回答'),
              ),
            ],
          ),
        ],
        if (_error != null) ...[
          const SizedBox(height: 8),
          FormErrorBanner.inline(
            message: _error!,
            messageKey: Key('shell.questionCard.error.${card.questionId}'),
            style: theme.typography.body.xs.copyWith(color: tokens.dangerText),
          ),
        ],
        _buildRememberRow(context, card),
        ?_buildSourceChips(context, card),
        _buildPendingFooter(context, card),
      ],
    );
  }

  Widget _buildRememberRow(BuildContext context, QuestionCardMeta card) {
    final tokens = context.visualTokens;
    final targets = _resolveRememberTargets(context, card);
    final selectedKind = _effectiveRememberScopeKind(targets);

    Widget scopeChip(String kind, String label) {
      final active = selectedKind == kind;
      return CompactInteractiveChip(
        key: Key('shell.questionCard.rememberScope.${card.questionId}.$kind'),
        enabled: !_submitting,
        selected: active,
        semanticLabel: label,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
        onTap: _submitting
            ? null
            : () => setState(() => _rememberScopeKind = kind),
        builder: (context, hovered, _) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(
            color: active || hovered ? tokens.hover : Colors.transparent,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
            border: Border.all(
              color: active ? tokens.textSecondary : tokens.borderSubtle,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: active ? FontWeight.w600 : FontWeight.w400,
              color: active ? tokens.textPrimary : tokens.textSecondary,
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              CompactInteractiveChip(
                key: Key(
                  'shell.questionCard.rememberToggle.${card.questionId}',
                ),
                enabled: !_submitting,
                selected: _rememberEnabled,
                semanticLabel: '记住偏好',
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
                onTap: _submitting
                    ? null
                    : () =>
                          setState(() => _rememberEnabled = !_rememberEnabled),
                builder: (context, hovered, _) => Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: _rememberEnabled || hovered
                        ? tokens.hover
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusXs,
                    ),
                    border: Border.all(
                      color: _rememberEnabled
                          ? tokens.textSecondary
                          : tokens.borderSubtle,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _rememberEnabled
                            ? FLucideIcons.bookmarkCheck
                            : FLucideIcons.bookmark,
                        size: 12.5,
                        color: _rememberEnabled
                            ? tokens.textPrimary
                            : tokens.textTertiary,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '记住偏好',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: _rememberEnabled
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: _rememberEnabled
                              ? tokens.textPrimary
                              : tokens.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_rememberEnabled) ...[
                if (targets.projectName != null)
                  scopeChip('project', '本项目 (${targets.projectName})'),
                if (targets.roleName != null)
                  scopeChip('role', '本角色 (${targets.roleName})'),
                scopeChip('global', '全局(长期)'),
              ],
            ],
          ),
          AnimatedDisclosure(
            expanded: _rememberEnabled,
            builder: (_) => Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Semantics(
                label: '记忆偏好键名（可选）',
                child: FTextField(
                  key: Key('shell.questionCard.rememberKey.${card.questionId}'),
                  control: FTextFieldControl.managed(
                    controller: _rememberKeyCtrl,
                  ),
                  enabled: !_submitting,
                  hint: '可选 key（留空自动归类，如 git.push_policy / verify.device）',
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSettledBody(BuildContext context, QuestionCardMeta card) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    if (card.isDismissed) {
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(
          '该提问已关闭',
          key: Key('shell.questionCard.dismissed.${card.questionId}'),
          style: theme.typography.body.xs.copyWith(color: tokens.textTertiary),
        ),
      );
    }

    final ansById = {for (final a in card.answers) a.questionId: a};
    final answeredTime = card.answeredAt != null
        ? formatMessageTime(card.answeredAt!)
        : null;

    return Container(
      key: Key('shell.questionCard.answered.${card.questionId}'),
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.only(left: 12),
      decoration: BoxDecoration(
        border: Border(left: BorderSide(color: tokens.borderSubtle, width: 2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < card.questions.length; i++) ...[
            if (i > 0) const SizedBox(height: 6),
            Text(
              card.questions.length > 1
                  ? '${i + 1}. ${card.questions[i].prompt}'
                  : card.questions[i].prompt,
              style: theme.typography.body.xs.copyWith(
                color: tokens.textSecondary,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              _formatAnswerLine(
                card.questions[i],
                ansById[card.questions[i].id],
              ),
              style: theme.typography.body.sm.copyWith(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: tokens.textPrimary,
                height: 1.4,
              ),
            ),
          ],
          if (card.answeredBy != null || answeredTime != null) ...[
            const SizedBox(height: 6),
            Text(
              [
                if (card.answeredBy != null && card.answeredBy!.isNotEmpty)
                  '答复人：${card.answeredBy}',
                ?answeredTime,
              ].join(' · '),
              style: TextStyle(fontSize: 11, color: tokens.textTertiary),
            ),
          ],
        ],
      ),
    );
  }

  /// A question another agent answers: the person reads it, never answers it here.
  Widget _buildAgentBody(BuildContext context, QuestionCardMeta card) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    if (card.isDismissed || card.isDeclined) {
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(
          card.isDeclined
              ? questionDeclinedSummary(card.declineReason)
              : '该提问已关闭',
          key: Key(
            card.isDeclined
                ? 'shell.questionCard.declined.${card.questionId}'
                : 'shell.questionCard.dismissed.${card.questionId}',
          ),
          style: theme.typography.body.xs.copyWith(
            color: tokens.textSecondary,
            height: 1.5,
          ),
        ),
      );
    }
    if (!card.isPending) return _buildSettledBody(context, card);
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < card.questions.length; i++) ...[
            if (i > 0) const SizedBox(height: 6),
            Text(
              card.questions.length > 1
                  ? '${i + 1}. ${card.questions[i].prompt}'
                  : card.questions[i].prompt,
              style: theme.typography.body.sm.copyWith(
                fontSize: 13.5,
                height: 1.5,
                fontWeight: FontWeight.w500,
                color: tokens.textPrimary,
              ),
            ),
            for (final opt in card.questions[i].options)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  '· ${opt.label ?? opt.key}',
                  style: theme.typography.body.xs.copyWith(
                    color: tokens.textSecondary,
                    height: 1.5,
                  ),
                ),
              ),
          ],
          const SizedBox(height: 8),
          Text(
            questionAgentPendingHint,
            key: Key('shell.questionCard.agentPending.${card.questionId}'),
            style: theme.typography.body.xs.copyWith(
              color: tokens.textTertiary,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final card = _card;
    final isElevated = card.isPending && !card.isAgentTargeted;
    final contextText = card.context?.trim() ?? '';
    final hasContext = contextText.isNotEmpty;
    final nonPendingSourceChips = (!card.isPending || card.isAgentTargeted)
        ? _buildSourceChips(context, card)
        : null;

    return Material(
      type: MaterialType.transparency,
      child: EditorialCardSurface(
        cardKey: Key('shell.conversation.questionCard.${card.questionId}'),
        variant: isElevated
            ? EditorialCardVariant.elevated
            : EditorialCardVariant.soft,
        radius: 16.0,
        padding: isElevated
            ? const EdgeInsets.fromLTRB(20, 18, 20, 15)
            : const EdgeInsets.fromLTRB(18, 16, 18, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildHeader(context, card),
            if (hasContext)
              QuestionContextBlock(
                questionId: card.questionId,
                contextMarkdown: contextText,
                settled: !card.isPending,
              ),
            if (card.isAgentTargeted)
              _buildAgentBody(context, card)
            else if (card.isPending)
              _buildPendingBody(context, card)
            else
              _buildSettledBody(context, card),
            ?nonPendingSourceChips,
          ],
        ),
      ),
    );
  }
}

class _QuestionTicketTitles extends Equatable {
  final String ownTitle;
  final Map<String, String> relatedTitles;

  const _QuestionTicketTitles({
    this.ownTitle = '',
    this.relatedTitles = const {},
  });

  @override
  List<Object?> get props => [ownTitle, relatedTitles];
}
