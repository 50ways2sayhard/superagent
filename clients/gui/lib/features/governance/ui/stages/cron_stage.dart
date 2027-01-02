import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/platform/system_fonts.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/ui_labels.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/app_tooltip.dart';
import '../../../../core/widgets/async_state_widgets.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/list_page_scaffold.dart';
import '../../../../core/widgets/motion_preferences.dart';
import '../../../../core/widgets/search_result_status.dart';
import '../../../../core/widgets/stage_scaffold.dart';
import '../../../../core/widgets/structured_search_bar.dart';
import '../../../connect/state/connection_bloc.dart';
import '../../state/governance_bloc.dart';
import '../../state/governance_search_query.dart';
import '../cron/cron_job_detail_view.dart';
import '../cron/cron_watches_tab.dart';
import '../shared/plan_selector_field.dart';

/// Top-level sub-tabs within [CronStage] (Option A: separate recurring Cron jobs
/// from transient runtime wakeups and active external watches).
enum CronStageTab { jobs, watches }

/// Toast severity emitted by [CronStageFeedbackTracker.reconcile].
enum CronStageToastKind { info, error }

/// Value object describing a confirmed toast produced during cron reconciliation.
class CronStageToast {
  final CronStageToastKind kind;
  final String message;

  const CronStageToast.info(this.message) : kind = CronStageToastKind.info;

  const CronStageToast.error(this.message) : kind = CronStageToastKind.error;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CronStageToast && kind == other.kind && message == other.message;

  @override
  int get hashCode => Object.hash(kind, message);

  @override
  String toString() => 'CronStageToast($kind, $message)';
}

/// Pure-Dart helper reconciling [GovernanceState.saveSuccessNonce] and
/// [GovernanceState.saveErrorNonce] for cron and runtime watch/wakeup mutations.
class CronStageFeedbackTracker {
  int _lastSeenSaveSuccessNonce;
  int _lastSeenSaveErrorNonce;
  int _pendingDisableAllRemaining = 0;

  CronStageFeedbackTracker({int saveSuccessNonce = 0, int saveErrorNonce = 0})
    : _lastSeenSaveSuccessNonce = saveSuccessNonce,
      _lastSeenSaveErrorNonce = saveErrorNonce;

  factory CronStageFeedbackTracker.fromState(GovernanceState gov) {
    return CronStageFeedbackTracker(
      saveSuccessNonce: gov.saveSuccessNonce,
      saveErrorNonce: gov.saveErrorNonce,
    );
  }

  /// Tracks a batch disable-all action so one summary toast fires after all saves.
  void trackDisableAll(int count) {
    if (count > 0) {
      _pendingDisableAllRemaining = count;
    }
  }

  static bool isCronAction(String? action) =>
      action == 'cron.save' ||
      action == 'cron.delete' ||
      action == 'cron.run' ||
      action == 'watch.cancel' ||
      action == 'wakeup.cancel';

  List<CronStageToast> reconcile(
    GovernanceState next, {
    VoidCallback? onCronSaveSuccess,
    VoidCallback? onCronSaveError,
    VoidCallback? onCronDeleteSuccess,
  }) {
    final toasts = <CronStageToast>[];

    if (next.saveErrorNonce != _lastSeenSaveErrorNonce) {
      _lastSeenSaveErrorNonce = next.saveErrorNonce;
      if (isCronAction(next.lastSaveAction)) {
        if (next.lastSaveAction == 'cron.save') {
          _pendingDisableAllRemaining = 0;
          onCronSaveError?.call();
        }
        if (next.saveError != null) {
          toasts.add(CronStageToast.error(next.saveError!));
        }
      }
    }

    if (next.saveSuccessNonce != _lastSeenSaveSuccessNonce) {
      final delta = next.saveSuccessNonce - _lastSeenSaveSuccessNonce;
      _lastSeenSaveSuccessNonce = next.saveSuccessNonce;
      final action = next.lastSaveAction;
      final target = next.lastSaveTargetId;
      switch (action) {
        case 'cron.save':
          if (_pendingDisableAllRemaining > 0) {
            final step = delta > 0 ? delta : 1;
            _pendingDisableAllRemaining = (_pendingDisableAllRemaining - step)
                .clamp(0, 1 << 30);
            if (_pendingDisableAllRemaining == 0) {
              toasts.add(const CronStageToast.info('已停用全部定时任务'));
            }
          } else {
            onCronSaveSuccess?.call();
            toasts.add(
              CronStageToast.info(
                target != null && target.isNotEmpty
                    ? '已保存定时任务：$target'
                    : '已保存定时任务',
              ),
            );
          }
        case 'cron.delete':
          onCronDeleteSuccess?.call();
          toasts.add(
            CronStageToast.info(
              target != null && target.isNotEmpty
                  ? '已删除定时任务：$target'
                  : '已删除定时任务',
            ),
          );
        case 'cron.run':
          toasts.add(
            CronStageToast.info(
              target != null && target.isNotEmpty
                  ? '已触发定时任务：$target'
                  : '已触发定时任务',
            ),
          );
        case 'watch.cancel':
          toasts.add(const CronStageToast.info('已取消外部监听'));
        case 'wakeup.cancel':
          toasts.add(const CronStageToast.info('已取消定时复查'));
      }
    }

    return toasts;
  }
}

/// Paseo-inspired Automation stage featuring two segmented tabs:
/// - `周期任务` (`CronJobView` grouped list + drill-down `CronJobDetailView`)
/// - `临时复查与监听` (pending `ScheduledWakeupView` & active `ExternalWatchView`)
class CronStage extends StatefulWidget {
  final HubConnectionState conn;
  final GovernanceState gov;
  final ScrollController scrollController;
  final CronStageTab initialTab;

  const CronStage({
    super.key,
    required this.conn,
    required this.gov,
    required this.scrollController,
    this.initialTab = CronStageTab.jobs,
  });

  @override
  State<CronStage> createState() => _CronStageState();
}

class _CronStageState extends State<CronStage> {
  static const _requiredSlices = {
    GovernanceSlice.cron,
    GovernanceSlice.watches,
  };
  late CronStageTab _activeTab;
  String _searchQuery = '';
  String _watchSearchQuery = '';
  String? _selectedJobName;
  String? _pendingRenameTarget;
  String? _pendingFormSaveTargetId;
  bool _creatingNew = false;
  late final CronStageFeedbackTracker _feedbackTracker;
  GovernanceBloc? _govBloc;
  bool _slicesActivated = false;

  @override
  void initState() {
    super.initState();
    _activeTab = widget.initialTab;
    _feedbackTracker = CronStageFeedbackTracker.fromState(widget.gov);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bloc = context.read<GovernanceBloc?>();
    _govBloc = bloc;
    if (!_slicesActivated && bloc != null) {
      _slicesActivated = true;
      bloc.add(const GovernanceSlicesActivated(_requiredSlices));
    }
  }

  @override
  void dispose() {
    final bloc = _govBloc;
    if (_slicesActivated && bloc != null && !bloc.isClosed) {
      bloc.add(const GovernanceSlicesDeactivated(_requiredSlices));
    }
    super.dispose();
  }

  void _reconcileGovernance(GovernanceState next) {
    final toasts = _feedbackTracker.reconcile(
      next,
      onCronSaveSuccess: () => _handleCronSaveSuccess(next),
      onCronSaveError: () => _handleCronSaveError(next),
      onCronDeleteSuccess: _handleCronDeleteSuccess,
    );
    _dispatchToasts(toasts);
  }

  @override
  void didUpdateWidget(covariant CronStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _reconcileGovernance(widget.gov);
  }

  void _handleCronSaveError(GovernanceState next) {
    final target = next.lastSaveTargetId;
    if (_pendingFormSaveTargetId != null &&
        (target == null || target == _pendingFormSaveTargetId)) {
      _pendingRenameTarget = null;
      _pendingFormSaveTargetId = null;
    }
  }

  void _handleCronSaveSuccess(GovernanceState next) {
    final target = next.lastSaveTargetId;
    final matchesFormSave =
        _pendingFormSaveTargetId != null &&
        (target == null || target == _pendingFormSaveTargetId);
    if (!matchesFormSave) return;
    _pendingFormSaveTargetId = null;
    if (_pendingRenameTarget != null) {
      final renamed = _pendingRenameTarget!;
      _pendingRenameTarget = null;
      if (mounted) {
        setState(() {
          _selectedJobName = renamed;
        });
      } else {
        _selectedJobName = renamed;
      }
      return;
    }
    if (_creatingNew) {
      if (mounted) {
        setState(() {
          _creatingNew = false;
          _selectedJobName = null;
        });
      } else {
        _creatingNew = false;
        _selectedJobName = null;
      }
    }
  }

  void _handleCronDeleteSuccess() {
    _pendingRenameTarget = null;
    _pendingFormSaveTargetId = null;
    if (mounted) {
      setState(() {
        _selectedJobName = null;
      });
    } else {
      _selectedJobName = null;
    }
  }

  void _dispatchToasts(List<CronStageToast> toasts) {
    for (final toast in toasts) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final scope = ActionToastScope.maybeOf(context);
        switch (toast.kind) {
          case CronStageToastKind.error:
            scope?.showError(toast.message);
          case CronStageToastKind.info:
            scope?.showInfo(toast.message);
        }
      });
    }
  }

  void _selectTab(CronStageTab next) {
    if (_activeTab == next) return;
    setState(() => _activeTab = next);
    if (widget.scrollController.hasClients &&
        widget.scrollController.offset > 0) {
      widget.scrollController.jumpTo(0);
    }
  }

  void _openCreateDetail() {
    if (widget.gov.saveError != null) {
      context.read<GovernanceBloc>().add(const GovernanceSaveErrorCleared());
    }
    setState(() {
      _activeTab = CronStageTab.jobs;
      _creatingNew = true;
      _selectedJobName = null;
      _pendingRenameTarget = null;
      _pendingFormSaveTargetId = null;
    });
  }

  void _openJobDetail(CronJobView job) {
    if (widget.gov.saveError != null) {
      context.read<GovernanceBloc>().add(const GovernanceSaveErrorCleared());
    }
    setState(() {
      _creatingNew = false;
      _selectedJobName = job.job;
      _pendingRenameTarget = null;
      _pendingFormSaveTargetId = null;
    });
  }

  void _closeDetail() {
    if (widget.gov.saveError != null) {
      context.read<GovernanceBloc>().add(const GovernanceSaveErrorCleared());
    }
    setState(() {
      _creatingNew = false;
      _selectedJobName = null;
      _pendingRenameTarget = null;
      _pendingFormSaveTargetId = null;
    });
  }

  void _handleSaveJob(CronJobView draft, {String? renameFrom}) {
    _pendingRenameTarget = renameFrom != null ? draft.job : null;
    _pendingFormSaveTargetId = draft.job;
    context.read<GovernanceBloc>().add(
      GovernanceCronJobSaved(job: draft, renameFrom: renameFrom),
    );
  }

  Future<void> _confirmRunJobNow(String jobName) async {
    if (widget.gov.runningCronJobs.contains(jobName)) return;
    final bloc = context.read<GovernanceBloc>();
    final ok = await showConfirmActionDialog(
      context,
      title: '立即执行定时任务「$jobName」？',
      description: '将立即触发一次「$jobName」任务并生成新的执行工单，不会改变原有定时计划。',
      confirmLabel: '立即执行',
    );
    if (!ok || !mounted) return;
    if (widget.gov.runningCronJobs.contains(jobName)) return;
    bloc.add(GovernanceCronJobRunNow(jobName));
  }

  Future<void> _handleDisableAll(
    BuildContext context,
    List<CronJobView> jobs,
  ) async {
    final confirmedNames = {
      for (final job in jobs)
        if (job.enabled) job.job,
    };
    if (confirmedNames.isEmpty) return;
    final govBloc = context.read<GovernanceBloc>();
    final confirmed = await showConfirmActionDialog(
      context,
      title: '停用全部定时任务？',
      description: '将停用当前已启用的 ${confirmedNames.length} 个定时任务。确认继续？',
      confirmLabel: '确认停用',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    final freshTargets = govBloc.state.cronJobs
        .where((job) => job.enabled && confirmedNames.contains(job.job))
        .toList();
    if (freshTargets.isEmpty) return;
    for (final job in freshTargets) {
      govBloc.add(GovernanceCronJobSaved(job: job.copyWith(enabled: false)));
    }
    _feedbackTracker.trackDisableAll(freshTargets.length);
  }

  Future<void> _confirmDeleteJob(String jobName) async {
    final bloc = context.read<GovernanceBloc>();
    final ok = await showConfirmActionDialog(
      context,
      title: '删除定时任务「$jobName」？',
      description: '删除后将停止该任务的后续定时触发，且无法撤销。',
      confirmLabel: '确认删除',
      destructive: true,
      confirmButtonKey: const Key('shell.cron.confirmDeleteButton'),
    );
    if (!ok || !mounted) return;
    bloc.add(GovernanceCronJobDeleted(jobName));
  }

  Widget _maybeListenGovernance(BuildContext context, Widget child) {
    if (context.read<GovernanceBloc?>() == null) return child;
    return BlocListener<GovernanceBloc, GovernanceState>(
      listener: (_, next) => _reconcileGovernance(next),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final sa = context.saTokens;
    final reducedMotion = !shouldRunRepeatingMotion(context);
    final isAdmin = widget.conn.user?.admin == true;
    final gov = widget.gov;
    final jobs = gov.cronJobs;
    final plans = maybeWatchPlans(context);

    // Resolve drill-down target if editing or creating a cron job.
    CronJobView? selectedJob;
    if (!_creatingNew && _selectedJobName != null) {
      for (final j in jobs) {
        if (j.job == _selectedJobName) {
          selectedJob = j;
          break;
        }
      }
    }
    if (_creatingNew || selectedJob != null) {
      final detailError =
          CronStageFeedbackTracker.isCronAction(gov.lastSaveAction)
          ? gov.saveError
          : null;
      return _maybeListenGovernance(
        context,
        CronJobDetailView(
          job: selectedJob,
          isCreating: _creatingNew,
          isAdmin: isAdmin,
          isBusy: gov.isSaving,
          isRunning:
              selectedJob != null &&
              gov.runningCronJobs.contains(selectedJob.job),
          saveError: detailError,
          lastSaveAction: gov.lastSaveAction,
          lastSaveTargetId: gov.lastSaveTargetId,
          saveSuccessNonce: gov.saveSuccessNonce,
          saveErrorNonce: gov.saveErrorNonce,
          roles: gov.roles,
          projects: gov.projects,
          scrollController: widget.scrollController,
          onBack: _closeDetail,
          onClearSaveError: () => context.read<GovernanceBloc>().add(
            const GovernanceSaveErrorCleared(),
          ),
          onSave: _handleSaveJob,
          onRunNow: _confirmRunJobNow,
          onDelete: _confirmDeleteJob,
        ),
      );
    }

    final pendingWakeups = gov.wakeups
        .where((w) => w.status == 'pending')
        .toList();
    final activeWatches = gov.watches
        .where((w) => w.status == 'active')
        .toList();
    final pendingWakeupCount = pendingWakeups.length;
    final activeWatchCount = activeWatches.length;
    final activeRuntimeCount = pendingWakeupCount + activeWatchCount;
    final enabledCount = jobs.where((j) => j.enabled).length;
    final disabledCount = jobs.length - enabledCount;

    final parsedQuery = parseCronSearchQuery(_searchQuery);
    final filteredJobs = jobs
        .where((j) => matchesCronSearchQuery(parsedQuery, j))
        .toList();
    final parsedWatchQuery = parseWatchWakeupSearchQuery(_watchSearchQuery);
    final filteredWakeupCount = pendingWakeups
        .where(
          (wu) => matchesWakeupSearchQuery(
            parsedWatchQuery,
            wu,
            ownerTitle: wu.ownerKind == 'plan'
                ? resolvePlanTitle(plans, int.tryParse(wu.ownerId))
                : null,
          ),
        )
        .length;
    final filteredWatchCount = activeWatches
        .where(
          (w) => matchesWatchSearchQuery(
            parsedWatchQuery,
            w,
            ownerTitle: w.ownerKind == 'plan'
                ? resolvePlanTitle(plans, int.tryParse(w.ownerId))
                : null,
          ),
        )
        .length;
    final filteredRuntimeCount = filteredWakeupCount + filteredWatchCount;
    final hasAnyEnabled = enabledCount > 0;
    final countLabel = parsedQuery.hasActiveFilters
        ? '已配置 · ${filteredJobs.length} / ${jobs.length}'
        : '已配置 · ${jobs.length}';
    final watchCountLabel = parsedWatchQuery.hasActiveFilters
        ? '活跃中 · $filteredRuntimeCount / $activeRuntimeCount'
        : '活跃中 · $activeRuntimeCount';

    final monoMuted = buildMonoTextStyle(
      fontSize: 11.5,
      height: 1.3,
      color: sa.onSurfaceVariant,
    );

    final overflowMenu =
        isAdmin && _activeTab == CronStageTab.jobs && hasAnyEnabled
        ? SaMenu(
            alignEnd: true,
            popupGap: 6,
            entriesBuilder: (_) => <SaMenuEntry>[
              SaMenuItem(
                key: const Key('shell.cron.menu.disableAll'),
                icon: const Icon(LucideIcons.power, size: 14),
                label: '全部停用',
                onSelected: () => _handleDisableAll(context, jobs),
              ),
            ],
            triggerBuilder: (_, _, toggle) => AppTooltip(
              message: '更多操作',
              child: FocusableInteractiveControl(
                key: const Key('shell.cron.moreMenu'),
                semanticLabel: '更多操作',
                borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
                onTap: toggle,
                builder: (_, hovered, focused) => SaAnimatedSurface(
                  baseColor: sa.surface,
                  color: hovered
                      ? sa.surfaceContainerHigh
                      : sa.surfaceContainer,
                  borderColor: focused ? sa.outline : sa.outlineVariant,
                  borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
                  width: 30,
                  height: 30,
                  child: Center(
                    child: Icon(
                      LucideIcons.ellipsis,
                      size: 14,
                      color: hovered ? sa.onSurface : sa.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ),
          )
        : null;

    final subTabs = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: SegmentedPillControl<CronStageTab>(
        key: const Key('shell.cron.subTabs'),
        selected: _activeTab,
        onSelected: _selectTab,
        items: [
          SegmentedPillItem<CronStageTab>(
            key: const Key('shell.cron.tab.jobs'),
            value: CronStageTab.jobs,
            label: '周期任务',
            trailing: jobs.isNotEmpty
                ? Text(
                    '${jobs.length}',
                    style: buildMonoTextStyle(
                      fontSize: 10.5,
                      color: sa.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  )
                : null,
          ),
          SegmentedPillItem<CronStageTab>(
            key: const Key('shell.cron.tab.watches'),
            value: CronStageTab.watches,
            label: '临时复查与监听',
            trailing: activeRuntimeCount > 0
                ? Container(
                    key: const Key('shell.cron.watchesBadge'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 0.5,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.statusInfoSurface,
                      borderRadius: BorderRadius.circular(SaTokens.radiusFull),
                    ),
                    child: Text(
                      '$activeRuntimeCount',
                      style: buildMonoTextStyle(
                        fontSize: 10,
                        color: tokens.statusInfo,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ).copyWith(fontWeight: FontWeight.w600),
                    ),
                  )
                : null,
          ),
        ],
      ),
    );

    final searchBar = StructuredSearchBar(
      query: _searchQuery,
      schema: kCronSearchSchema,
      facets: buildCronSearchFacets(jobs),
      fieldKey: const Key('shell.cron.search'),
      clearButtonKey: const Key('shell.cron.search.clear'),
      filterToggleKey: const Key('shell.cron.filterToggle'),
      suggestionsKey: const Key('shell.cron.suggestions'),
      activeFiltersKey: const Key('shell.cron.activeFilters'),
      suggestionKeyPrefix: 'shell.cron.suggestion',
      chipKeyPrefix: 'shell.cron.chip',
      hint: '搜索任务，或输入 status: target:…',
      onQueryChanged: (q) => setState(() => _searchQuery = q),
    );

    final watchSearchBar = StructuredSearchBar(
      query: _watchSearchQuery,
      schema: kWatchWakeupSearchSchema,
      facets: buildWatchWakeupSearchFacets(pendingWakeups, activeWatches),
      fieldKey: const Key('shell.cron.watches.search'),
      clearButtonKey: const Key('shell.cron.watches.search.clear'),
      filterToggleKey: const Key('shell.cron.watches.filterToggle'),
      suggestionsKey: const Key('shell.cron.watches.suggestions'),
      activeFiltersKey: const Key('shell.cron.watches.activeFilters'),
      suggestionKeyPrefix: 'shell.cron.watches.suggestion',
      chipKeyPrefix: 'shell.cron.watches.chip',
      hint: '搜索复查或监听，或输入 type: owner:…',
      onQueryChanged: (q) => setState(() => _watchSearchQuery = q),
    );

    final watchRefreshButton = AppTooltip(
      message: '刷新监听与复查',
      child: FocusableInteractiveControl(
        key: const Key('shell.cron.watches.refresh'),
        semanticLabel: '刷新监听与复查',
        borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
        onTap: () => context.read<GovernanceBloc>().add(
          const GovernanceWatchesReloadRequested(),
        ),
        builder: (_, hovered, focused) => SaAnimatedSurface(
          baseColor: sa.surface,
          color: hovered ? sa.surfaceContainerHigh : sa.surfaceContainer,
          borderColor: focused ? sa.outline : sa.outlineVariant,
          borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
          width: 30,
          height: 30,
          child: Center(
            child: Icon(
              LucideIcons.refreshCw,
              size: 13.5,
              color: hovered ? sa.onSurface : sa.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );

    const colScheduleWidth = 148.0;
    const colTargetWidth = 112.0;
    const colLastRunWidth = 128.0;
    const colActionsWidth = 104.0;
    const colGap = 16.0;

    final headerStyle = SaTypography.labelSm.copyWith(
      fontSize: 12,
      color: sa.onSurfaceVariant,
      fontWeight: SaTypography.weightMedium,
    );

    return _maybeListenGovernance(
      context,
      ListPageScaffold(
        header: StageHeader(
          title: '定时任务',
          headingLevel: 1,
          titleStyle: TextStyle(
            fontSize: 24,
            fontWeight: SaTypography.weightSemibold,
            height: 30 / 24,
            letterSpacing: -0.36,
            color: sa.onSurface,
          ),
          subtitle: '按周期调度自动任务，或管理临时复查与外部监听。',
          primaryAction: isAdmin && _activeTab == CronStageTab.jobs
              ? StageHeaderAction(
                  key: const Key('shell.cron.newButton'),
                  label: '新建任务',
                  onPress: _openCreateDetail,
                )
              : null,
          overflowMenu: overflowMenu,
        ),
        metrics: [
          ListPageMetric(
            dotKind: enabledCount > 0
                ? SaStatusKind.running
                : SaStatusKind.idle,
            count: enabledCount,
            label: '已启用',
            countColor: sa.secondary,
          ),
          ListPageMetric(
            count: disabledCount,
            label: '已停用',
            countColor: sa.onSurface,
          ),
          ListPageMetric(
            dotKind: activeRuntimeCount > 0 ? SaStatusKind.pending : null,
            count: activeRuntimeCount,
            label: '复查与监听',
            countColor: sa.tertiary,
          ),
        ],
        summaryTrailing: _activeTab == CronStageTab.jobs
            ? SearchResultStatus(
                message: countLabel,
                textKey: const Key('shell.cron.countPill'),
                style: monoMuted.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              )
            : SearchResultStatus(
                message: watchCountLabel,
                textKey: const Key('shell.cron.watches.countPill'),
                style: monoMuted.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
        searchBar: _activeTab == CronStageTab.jobs ? searchBar : watchSearchBar,
        filterBar: subTabs,
        toolbarTrailing: _activeTab == CronStageTab.watches
            ? watchRefreshButton
            : null,
        tableHeaderBuilder: (_, layout) {
          if (_activeTab != CronStageTab.jobs ||
              gov.isLoading ||
              filteredJobs.isEmpty ||
              !layout.showHeaderAndPrimaryCol) {
            return const SizedBox.shrink();
          }
          return Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: sa.outlineVariant)),
            ),
            child: Row(
              children: [
                Expanded(child: Text('任务', style: headerStyle)),
                const SizedBox(width: colGap),
                SizedBox(
                  width: colScheduleWidth,
                  child: Text('调度', style: headerStyle),
                ),
                if (layout.showSecondaryCol) ...[
                  const SizedBox(width: colGap),
                  SizedBox(
                    width: colTargetWidth,
                    child: Text('目标', style: headerStyle),
                  ),
                ],
                if (layout.showMetaCols) ...[
                  const SizedBox(width: colGap),
                  SizedBox(
                    width: colLastRunWidth,
                    child: Text('上次触发', style: headerStyle),
                  ),
                ],
                const SizedBox(width: colGap),
                SizedBox(
                  width: colActionsWidth,
                  child: Text(
                    '操作',
                    textAlign: TextAlign.right,
                    style: headerStyle,
                  ),
                ),
              ],
            ),
          );
        },
        bodyBuilder: (_, layout) => ListView(
          key: const Key('shell.cronStage'),
          controller: widget.scrollController,
          padding: EdgeInsets.fromLTRB(
            layout.outerPad,
            0,
            layout.outerPad,
            layout.outerPad,
          ),
          children: [
            ListPageScaffold.centered(
              1020,
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_activeTab == CronStageTab.jobs) ...[
                    if (!isAdmin) ...[
                      const StageReadOnlyBanner(
                        message: '当前为只读视图（仅管理员可新建、修改、删除或触发周期任务）',
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (CronStageFeedbackTracker.isCronAction(
                          gov.lastSaveAction,
                        ) &&
                        gov.saveError != null) ...[
                      InlineErrorBanner(
                        key: const Key('shell.cron.saveErrorBanner'),
                        message: gov.saveError!,
                        dismissKey: const Key(
                          'shell.cron.saveErrorBanner.dismiss',
                        ),
                        onDismiss: () => context.read<GovernanceBloc>().add(
                          const GovernanceSaveErrorCleared(),
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    AsyncSliceSection<List<CronJobView>>(
                      slice: gov.cronJobsSlice,
                      isEmpty: (items) => items.isEmpty,
                      errorTitle: '加载定时任务失败',
                      staleErrorTitle: '定时任务刷新失败',
                      errorCardKey: const Key('shell.cron.loadError'),
                      retryButtonKey: const Key('shell.cron.retry'),
                      staleBannerKey: const Key('shell.cron.staleError'),
                      onRetry: () => context.read<GovernanceBloc>().add(
                        const GovernanceCronReloadRequested(),
                      ),
                      skeletonKey: const Key('shell.cron.loading'),
                      emptyBuilder: (_) => ListPageEmptyState(
                        key: const Key('shell.cron.empty'),
                        title: '暂无定时任务',
                        description: isAdmin
                            ? '点击右上角「新建任务」配置周期调度。'
                            : '暂未配置周期调度，请联系管理员新建。',
                      ),
                      contentBuilder: (_, _) => filteredJobs.isEmpty
                          ? ListPageEmptyState(
                              key: const Key('shell.cron.emptyFiltered'),
                              title: '未找到匹配的定时任务',
                              action: SaButton.custom(
                                key: const Key('shell.cron.clearFilters'),
                                variant: SaButtonVariant.outline,
                                size: SaButtonSize.xs,
                                mainAxisSize: MainAxisSize.min,
                                onPressed: () =>
                                    setState(() => _searchQuery = ''),
                                child: const Text('清除筛选'),
                              ),
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (final job in filteredJobs)
                                  Container(
                                    decoration: BoxDecoration(
                                      border: Border(
                                        bottom: BorderSide(
                                          color: sa.outlineVariant,
                                        ),
                                      ),
                                    ),
                                    child: _CronJobRow(
                                      job: job,
                                      plans: plans,
                                      isAdmin: isAdmin,
                                      isBusy: gov.isSaving,
                                      isRunning: gov.runningCronJobs.contains(
                                        job.job,
                                      ),
                                      reducedMotion: reducedMotion,
                                      colScheduleWidth: colScheduleWidth,
                                      colTargetWidth: colTargetWidth,
                                      colLastRunWidth: colLastRunWidth,
                                      colActionsWidth: colActionsWidth,
                                      colGap: colGap,
                                      showSchedule:
                                          layout.showHeaderAndPrimaryCol,
                                      showTarget: layout.showSecondaryCol,
                                      showLastRun: layout.showMetaCols,
                                      onTap: () => _openJobDetail(job),
                                      onRunNow: () =>
                                          _confirmRunJobNow(job.job),
                                      onToggle: (next) =>
                                          context.read<GovernanceBloc>().add(
                                            GovernanceCronJobSaved(
                                              job: job.copyWith(enabled: next),
                                            ),
                                          ),
                                    ),
                                  ),
                              ],
                            ),
                    ),
                  ] else ...[
                    if (CronStageFeedbackTracker.isCronAction(
                          gov.lastSaveAction,
                        ) &&
                        gov.saveError != null) ...[
                      InlineErrorBanner(
                        key: const Key('shell.cron.watches.saveErrorBanner'),
                        message: gov.saveError!,
                        dismissKey: const Key(
                          'shell.cron.watches.saveErrorBanner.dismiss',
                        ),
                        onDismiss: () => context.read<GovernanceBloc>().add(
                          const GovernanceSaveErrorCleared(),
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    CronWatchesTab(
                      wakeups: gov.wakeups,
                      watches: gov.watches,
                      cancellingWatchKeys: gov.cancellingWatchKeys,
                      showToolbar: false,
                      searchQuery: _watchSearchQuery,
                      onClearFilters: () =>
                          setState(() => _watchSearchQuery = ''),
                      onRefresh: () => context.read<GovernanceBloc>().add(
                        const GovernanceWatchesReloadRequested(),
                      ),
                      onCancelWakeup: (id) =>
                          context.read<GovernanceBloc>().add(
                            GovernanceWatchCancelled(id: id, kind: 'wakeup'),
                          ),
                      onCancelWatch: (id) => context.read<GovernanceBloc>().add(
                        GovernanceWatchCancelled(id: id, kind: 'watch'),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CronJobRow extends StatefulWidget {
  final CronJobView job;
  final List<PlanSummary> plans;
  final bool isAdmin;
  final bool isBusy;
  final bool isRunning;
  final bool reducedMotion;
  final double colScheduleWidth;
  final double colTargetWidth;
  final double colLastRunWidth;
  final double colActionsWidth;
  final double colGap;
  final bool showSchedule;
  final bool showTarget;
  final bool showLastRun;
  final VoidCallback onTap;
  final VoidCallback onRunNow;
  final ValueChanged<bool> onToggle;

  const _CronJobRow({
    required this.job,
    required this.plans,
    required this.isAdmin,
    required this.isBusy,
    required this.isRunning,
    required this.reducedMotion,
    required this.colScheduleWidth,
    required this.colTargetWidth,
    required this.colLastRunWidth,
    required this.colActionsWidth,
    required this.colGap,
    required this.showSchedule,
    required this.showTarget,
    required this.showLastRun,
    required this.onTap,
    required this.onRunNow,
    required this.onToggle,
  });

  @override
  State<_CronJobRow> createState() => _CronJobRowState();
}

class _CronJobRowState extends State<_CronJobRow> {
  bool _rowHovered = false;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final job = widget.job;
    final targetLabel = switch (job.targetKind) {
      'main' => '主会话',
      'plan' => resolvePlanTitle(widget.plans, job.targetPlanId),
      _ => '—',
    };
    final metaParts = <String>[
      if (job.role != null && job.role!.isNotEmpty) job.role!,
      if (job.project != null && job.project!.isNotEmpty) '@${job.project!}',
      if (!widget.showSchedule) job.scheduleSummary,
    ];
    final hoverBg = t.isDark ? t.surfaceContainer : t.surfaceContainerLow;
    final dotKind = widget.isRunning
        ? SaStatusKind.running
        : (job.enabled ? SaStatusKind.verified : SaStatusKind.idle);

    return MouseRegion(
      onEnter: (_) => setState(() => _rowHovered = true),
      onExit: (_) => setState(() => _rowHovered = false),
      child: SaAnimatedSurface(
        baseColor: t.surface,
        color: _rowHovered ? hoverBg : t.surface,
        borderWidth: 0,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            // Clickable main area (sibling to action buttons so disabled
            // runNow taps never leak through to open the detail view).
            Expanded(
              child: FocusableInteractiveControl(
                key: Key('shell.cron.item.${job.job}'),
                onTap: widget.onTap,
                borderRadius: BorderRadius.zero,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 12, 0, 12),
                  child: SelectionContainer.disabled(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        // Col 1: Status dot + job name + prompt/meta
                        Expanded(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(top: 6),
                                child: SaStatusDot(
                                  kind: dotKind,
                                  size: 7,
                                  reducedMotionOverride: widget.reducedMotion,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      job.job,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      textHeightBehavior:
                                          SaTypography.textHeightBehavior,
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: SaTypography.weightMedium,
                                        color: t.onSurface,
                                        height: 1.35,
                                      ),
                                    ),
                                    if (job.prompt != null &&
                                        job.prompt!.trim().isNotEmpty) ...[
                                      const SizedBox(height: 2),
                                      Text(
                                        job.prompt!.trim(),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: t.onSurfaceVariant,
                                          height: 1.3,
                                        ),
                                      ),
                                    ],
                                    if (metaParts.isNotEmpty) ...[
                                      const SizedBox(height: 2),
                                      Text(
                                        metaParts.join(' · '),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: buildMonoTextStyle(
                                          fontSize: 11.5,
                                          color: t.onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (widget.showSchedule) ...[
                          SizedBox(width: widget.colGap),
                          SizedBox(
                            width: widget.colScheduleWidth,
                            child: Text(
                              job.scheduleSummary,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: buildMonoTextStyle(
                                fontSize: 11.5,
                                color: t.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                        if (widget.showTarget) ...[
                          SizedBox(width: widget.colGap),
                          SizedBox(
                            width: widget.colTargetWidth,
                            child: Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: SaBadge(
                                label: targetLabel,
                                variant: SaBadgeVariant.neutral,
                              ),
                            ),
                          ),
                        ],
                        if (widget.showLastRun) ...[
                          SizedBox(width: widget.colGap),
                          SizedBox(
                            width: widget.colLastRunWidth,
                            child: job.lastRunAt != null
                                ? Text(
                                    formatTimestampShort(job.lastRunAt!),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: buildMonoTextStyle(
                                      fontSize: 12,
                                      color: t.onSurfaceVariant,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  )
                                : Text(
                                    '—',
                                    style: buildMonoTextStyle(
                                      fontSize: 12,
                                      color: t.onSurfaceVariant,
                                    ),
                                  ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
            // Sibling action column (never bubbles taps to row detail view).
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: SizedBox(
                width: widget.colActionsWidth + widget.colGap,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.isAdmin) ...[
                      AppTooltip(
                        message: widget.isRunning ? '正在执行定时任务' : '立即执行定时任务',
                        child: FocusableInteractiveControl(
                          key: Key('shell.cron.runNow.${job.job}'),
                          semanticLabel: widget.isRunning
                              ? '正在执行定时任务'
                              : '立即执行定时任务',
                          borderRadius: BorderRadius.circular(
                            SaTokens.radiusXs,
                          ),
                          onTap: (widget.isBusy || widget.isRunning)
                              ? null
                              : widget.onRunNow,
                          builder: (_, btnHovered, _) =>
                              SaAnimatedSurface.overlay(
                                active: btnHovered,
                                washColor: t.isDark
                                    ? const Color(0x22FFFFFF)
                                    : const Color(0x14000000),
                                width: 24,
                                height: 24,
                                borderRadius: BorderRadius.circular(
                                  SaTokens.radiusXs,
                                ),
                                child: Center(
                                  child: widget.isRunning
                                      ? const SizedBox(
                                          width: 12,
                                          height: 12,
                                          child: SaSpinner(
                                            size: SaSpinnerSize.sm,
                                          ),
                                        )
                                      : Icon(
                                          LucideIcons.play,
                                          size: 13,
                                          color: btnHovered
                                              ? t.onSurface
                                              : t.onSurfaceVariant,
                                        ),
                                ),
                              ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SaSwitch(
                        key: Key('shell.cron.toggle.${job.job}'),
                        semanticLabel: '启用定时任务 ${job.job}',
                        value: job.enabled,
                        onChanged: widget.isBusy ? null : widget.onToggle,
                      ),
                    ] else
                      SaBadge(
                        label: job.enabled ? '启用' : '已停用',
                        variant: job.enabled
                            ? SaBadgeVariant.success
                            : SaBadgeVariant.neutral,
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
