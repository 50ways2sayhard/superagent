import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/ui_labels.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/app_divider.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/async_state_widgets.dart';
import '../../../../core/widgets/layout_primitives.dart';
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
    final theme = context.theme;
    final tokens = context.visualTokens;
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

    final pendingWakeupCount = gov.wakeups
        .where((w) => w.status == 'pending')
        .length;
    final activeWatchCount = gov.watches
        .where((w) => w.status == 'active')
        .length;
    final activeRuntimeCount = pendingWakeupCount + activeWatchCount;

    final parsedQuery = parseCronSearchQuery(_searchQuery);
    final filteredJobs = jobs
        .where((j) => matchesCronSearchQuery(parsedQuery, j))
        .toList();
    final hasAnyEnabled = jobs.any((j) => j.enabled);
    final countLabel = parsedQuery.hasActiveFilters
        ? '已配置 · ${filteredJobs.length} / ${jobs.length}'
        : '已配置 · ${jobs.length}';

    return _maybeListenGovernance(
      context,
      StageScrollBody(
        scrollKey: const Key('shell.cronStage'),
        controller: widget.scrollController,
        children: [
          StageHeader(
            title: '定时任务',
            primaryAction: isAdmin && _activeTab == CronStageTab.jobs
                ? StageHeaderAction(
                    key: const Key('shell.cron.newButton'),
                    label: '新建任务',
                    onPress: _openCreateDetail,
                  )
                : null,
            overflowMenu:
                isAdmin && _activeTab == CronStageTab.jobs && hasAnyEnabled
                ? FPopoverMenu(
                    menuAnchor: Alignment.topRight,
                    childAnchor: Alignment.bottomRight,
                    spacing: const FPortalSpacing(4),
                    divider: FItemDivider.none,
                    menuBuilder: (menuContext, controller, _) => [
                      FItemGroup(
                        divider: FItemDivider.none,
                        children: [
                          FItem(
                            key: const Key('shell.cron.menu.disableAll'),
                            prefix: const Icon(FLucideIcons.power, size: 14),
                            title: const Text('全部停用'),
                            onPress: () {
                              controller.hide();
                              _handleDisableAll(context, jobs);
                            },
                          ),
                        ],
                      ),
                    ],
                    builder: (ctx, controller, _) => AppIconButton(
                      key: const Key('shell.cron.moreMenu'),
                      semanticLabel: '更多操作',
                      variant: FButtonVariant.ghost,
                      size: FButtonSizeVariant.xs,
                      onPress: controller.toggle,
                      child: const Icon(FLucideIcons.ellipsis, size: 16),
                    ),
                  )
                : null,
          ),
          const SizedBox(height: 12),

          SingleChildScrollView(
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
                  icon: FLucideIcons.calendarClock,
                  trailing: jobs.isNotEmpty
                      ? Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: tokens.softCard,
                            borderRadius: BorderRadius.circular(
                              AppVisualTokens.radiusLg,
                            ),
                          ),
                          child: Text(
                            '${jobs.length}',
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              color: tokens.textSecondary,
                            ),
                          ),
                        )
                      : null,
                ),
                SegmentedPillItem<CronStageTab>(
                  key: const Key('shell.cron.tab.watches'),
                  value: CronStageTab.watches,
                  label: '临时复查与监听',
                  icon: FLucideIcons.bellRing,
                  trailing: activeRuntimeCount > 0
                      ? Container(
                          key: const Key('shell.cron.watchesBadge'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: tokens.statusInfoSurface,
                            borderRadius: BorderRadius.circular(
                              AppVisualTokens.radiusLg,
                            ),
                          ),
                          child: Text(
                            '$activeRuntimeCount',
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: tokens.statusInfo,
                            ),
                          ),
                        )
                      : null,
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),

          if (_activeTab == CronStageTab.jobs) ...[
            if (!isAdmin) ...[
              const StageReadOnlyBanner(
                message: '当前为只读视图（仅管理员可新建、修改、删除或触发周期任务）',
              ),
              const SizedBox(height: 12),
            ],

            // Toolbar: count pill + GitHub-style search bar
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.softCard,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusLg,
                    ),
                  ),
                  child: Text(
                    countLabel,
                    key: const Key('shell.cron.countPill'),
                    style: theme.typography.body.xs.copyWith(
                      fontWeight: FontWeight.w500,
                      color: tokens.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 380),
                      child: StructuredSearchBar(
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
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),

            if (CronStageFeedbackTracker.isCronAction(gov.lastSaveAction) &&
                gov.saveError != null) ...[
              InlineErrorBanner(
                key: const Key('shell.cron.saveErrorBanner'),
                message: gov.saveError!,
                dismissKey: const Key('shell.cron.saveErrorBanner.dismiss'),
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
              emptyBuilder: (_) => StageEmptyCard.roleAware(
                cardKey: const Key('shell.cron.empty'),
                icon: FLucideIcons.calendarClock,
                title: '暂无定时任务',
                isAdmin: isAdmin,
                adminDescription: '点击右上角「新建任务」配置周期调度。',
                readOnlyDescription: '暂未配置周期调度，请联系管理员新建。',
              ),
              contentBuilder: (_, _) => filteredJobs.isEmpty
                  ? Container(
                      key: const Key('shell.cron.emptyFiltered'),
                      width: double.infinity,
                      padding: const EdgeInsets.all(24),
                      decoration: BoxDecoration(
                        color: tokens.softCard,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusLg,
                        ),
                        border: Border.all(color: tokens.borderSubtle),
                      ),
                      child: Column(
                        children: [
                          SearchResultStatus(
                            message: '未找到匹配的定时任务',
                            style: theme.typography.body.xs.copyWith(
                              color: tokens.textTertiary,
                            ),
                          ),
                          const SizedBox(height: 10),
                          FButton(
                            key: const Key('shell.cron.clearFilters'),
                            variant: FButtonVariant.outline,
                            size: FButtonSizeVariant.xs,
                            mainAxisSize: MainAxisSize.min,
                            onPress: () => setState(() => _searchQuery = ''),
                            child: const Text('清除筛选'),
                          ),
                        ],
                      ),
                    )
                  : Container(
                      decoration: BoxDecoration(
                        color: tokens.elevated,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusLg,
                        ),
                        border: Border.all(color: tokens.borderSubtle),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        children: [
                          for (var i = 0; i < filteredJobs.length; i++) ...[
                            if (i > 0) const AppDivider(),
                            _CronJobRow(
                              job: filteredJobs[i],
                              plans: plans,
                              isAdmin: isAdmin,
                              isBusy: gov.isSaving,
                              isRunning: gov.runningCronJobs.contains(
                                filteredJobs[i].job,
                              ),
                              onTap: () => _openJobDetail(filteredJobs[i]),
                              onRunNow: () =>
                                  _confirmRunJobNow(filteredJobs[i].job),
                              onToggle: (next) =>
                                  context.read<GovernanceBloc>().add(
                                    GovernanceCronJobSaved(
                                      job: filteredJobs[i].copyWith(
                                        enabled: next,
                                      ),
                                    ),
                                  ),
                            ),
                          ],
                        ],
                      ),
                    ),
            ),
          ] else ...[
            if (CronStageFeedbackTracker.isCronAction(gov.lastSaveAction) &&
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
              onRefresh: () => context.read<GovernanceBloc>().add(
                const GovernanceWatchesReloadRequested(),
              ),
              onCancelWakeup: (id) => context.read<GovernanceBloc>().add(
                GovernanceWatchCancelled(id: id, kind: 'wakeup'),
              ),
              onCancelWatch: (id) => context.read<GovernanceBloc>().add(
                GovernanceWatchCancelled(id: id, kind: 'watch'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _CronJobRow extends StatelessWidget {
  final CronJobView job;
  final List<PlanSummary> plans;
  final bool isAdmin;
  final bool isBusy;
  final bool isRunning;
  final VoidCallback onTap;
  final VoidCallback onRunNow;
  final ValueChanged<bool> onToggle;

  const _CronJobRow({
    required this.job,
    required this.plans,
    required this.isAdmin,
    required this.isBusy,
    required this.isRunning,
    required this.onTap,
    required this.onRunNow,
    required this.onToggle,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final targetLabel = switch (job.targetKind) {
      'main' => '投递主会话',
      'plan' => '投递至 ${resolvePlanTitle(plans, job.targetPlanId)}',
      _ => null,
    };
    final metaParts = <String>[
      job.scheduleSummary,
      if (job.role != null && job.role!.isNotEmpty) job.role!,
      if (job.project != null && job.project!.isNotEmpty) '@${job.project!}',
      if (job.lastRunAt != null)
        '上次触发：${formatTimestampShort(job.lastRunAt!)}${job.lastTicketId != null ? ' · ${job.lastTicketId}' : ''}',
    ];

    return Row(
      children: [
        Expanded(
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              key: Key('shell.cron.item.${job.job}'),
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
                child: Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: tokens.softCard,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusMd,
                        ),
                      ),
                      alignment: Alignment.center,
                      child: Icon(
                        FLucideIcons.calendarClock,
                        size: 18,
                        color: job.enabled
                            ? tokens.textPrimary
                            : tokens.textTertiary,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  job.job,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.typography.body.sm.copyWith(
                                    fontWeight: FontWeight.w600,
                                    color: tokens.textPrimary,
                                  ),
                                ),
                              ),
                              if (targetLabel != null) ...[
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: tokens.softCard,
                                    borderRadius: BorderRadius.circular(
                                      AppVisualTokens.radiusXs,
                                    ),
                                  ),
                                  child: Text(
                                    targetLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.typography.body.xs.copyWith(
                                      fontSize: 10.5,
                                      color: tokens.textSecondary,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          if (job.prompt != null &&
                              job.prompt!.trim().isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              job.prompt!.trim(),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.typography.body.xs.copyWith(
                                color: tokens.textSecondary,
                              ),
                            ),
                          ],
                          const SizedBox(height: 3),
                          Text(
                            metaParts.join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 11.5,
                              color: tokens.textTertiary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(right: 16),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isAdmin) ...[
                AppIconButton(
                  key: Key('shell.cron.runNow.${job.job}'),
                  semanticLabel: isRunning ? '正在执行定时任务' : '立即执行定时任务',
                  variant: FButtonVariant.ghost,
                  size: FButtonSizeVariant.xs,
                  onPress: (isBusy || isRunning) ? null : onRunNow,
                  child: isRunning
                      ? const SizedBox(
                          width: 12,
                          height: 12,
                          child: FCircularProgress(
                            size: FCircularProgressSizeVariant.xs,
                          ),
                        )
                      : const Icon(FLucideIcons.play, size: 13),
                ),
                const SizedBox(width: 10),
                Transform.scale(
                  scale: 0.68,
                  alignment: Alignment.centerRight,
                  child: FSwitch(
                    key: Key('shell.cron.toggle.${job.job}'),
                    semanticsLabel: '启用定时任务 ${job.job}',
                    value: job.enabled,
                    onChange: isBusy ? null : onToggle,
                  ),
                ),
              ] else
                FBadge(
                  variant: job.enabled
                      ? FBadgeVariant.secondary
                      : FBadgeVariant.outline,
                  child: Text(job.enabled ? '启用' : '已停用'),
                ),
              const SizedBox(width: 6),
              Icon(
                FLucideIcons.chevronRight,
                size: 15,
                color: tokens.textTertiary,
              ),
            ],
          ),
        ),
      ],
    );
  }
}
