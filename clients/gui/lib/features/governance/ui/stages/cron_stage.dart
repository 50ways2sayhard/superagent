import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/models/hub_models.dart';
import '../../../../core/ui_labels.dart';
import '../../../connect/state/connection_bloc.dart';
import '../../state/governance_bloc.dart';
import '../../state/governance_search_query.dart';
import '../shared/governance_unsaved_guard.dart';
import '../shared/plan_selector_field.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/app_tooltip.dart';
import '../../../../core/widgets/async_state_widgets.dart';
import '../../../../core/widgets/search_result_status.dart';
import '../../../../core/widgets/stage_scaffold.dart';
import '../../../../core/widgets/structured_search_bar.dart';

enum _CronScheduleMode { daily, weekly, interval, expression }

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
/// [GovernanceState.saveErrorNonce] for cron mutations (`cron.save`,
/// `cron.delete`, `cron.run`).
class CronStageFeedbackTracker {
  int _lastSeenSaveSuccessNonce;
  int _lastSeenSaveErrorNonce;

  CronStageFeedbackTracker({int saveSuccessNonce = 0, int saveErrorNonce = 0})
    : _lastSeenSaveSuccessNonce = saveSuccessNonce,
      _lastSeenSaveErrorNonce = saveErrorNonce;

  factory CronStageFeedbackTracker.fromState(GovernanceState gov) {
    return CronStageFeedbackTracker(
      saveSuccessNonce: gov.saveSuccessNonce,
      saveErrorNonce: gov.saveErrorNonce,
    );
  }

  static bool isCronAction(String? action) =>
      action == 'cron.save' || action == 'cron.delete' || action == 'cron.run';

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
          onCronSaveError?.call();
        }
        if (next.saveError != null) {
          toasts.add(CronStageToast.error(next.saveError!));
        }
      }
    }

    if (next.saveSuccessNonce != _lastSeenSaveSuccessNonce) {
      _lastSeenSaveSuccessNonce = next.saveSuccessNonce;
      final action = next.lastSaveAction;
      final target = next.lastSaveTargetId;
      switch (action) {
        case 'cron.save':
          onCronSaveSuccess?.call();
          toasts.add(
            CronStageToast.info(
              target != null && target.isNotEmpty
                  ? '已保存定时任务：$target'
                  : '已保存定时任务',
            ),
          );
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
      }
    }

    return toasts;
  }
}

/// Visual Master-Detail Cron job management & live next-runs preview (E7).
class CronStage extends StatefulWidget {
  final HubConnectionState conn;
  final GovernanceState gov;
  final ScrollController scrollController;

  const CronStage({
    super.key,
    required this.conn,
    required this.gov,
    required this.scrollController,
  });

  @override
  State<CronStage> createState() => _CronStageState();
}

class _CronStageState extends State<CronStage> {
  String _searchQuery = '';
  String? _selectedJobName;
  String? _pendingRenameTarget;
  String? _pendingFormSaveTargetId;
  bool _creatingNew = false;
  bool _awaitingFormSave = false;
  late _CronFormSnapshot _baselineSnapshot;
  late final CronStageFeedbackTracker _feedbackTracker;
  GovernanceEditorDirtyRegistry? _dirtyRegistry;

  final _nameCtrl = TextEditingController();
  final _promptCtrl = TextEditingController();
  final _timesCtrl = TextEditingController(text: '09:00');
  final _intervalMinsCtrl = TextEditingController(text: '60');
  final _cronExprCtrl = TextEditingController(text: '0 9 * * 1-5');
  final _tzCtrl = TextEditingController();

  bool _enabled = true;
  String? _role;
  String? _project;
  String _ticketMode = 'per_run';
  String _targetKind = 'ticket';
  int? _targetPlanId;
  _CronScheduleMode _mode = _CronScheduleMode.daily;
  Set<int> _weekdays = {1, 2, 3, 4, 5};
  String? _localError;

  static const _kWeekdayLabels = ['日', '一', '二', '三', '四', '五', '六'];

  bool _checkDirty() => _isDirty;

  @override
  void initState() {
    super.initState();
    _feedbackTracker = CronStageFeedbackTracker.fromState(widget.gov);
    if (widget.gov.cronJobs.isNotEmpty) {
      _loadJobIntoForm(widget.gov.cronJobs.first);
    } else {
      _startCreateNew(notify: false);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextRegistry = GovernanceEditorGuardScope.maybeOf(context);
    if (!identical(_dirtyRegistry, nextRegistry)) {
      _dirtyRegistry?.unregister(_checkDirty);
      _dirtyRegistry = nextRegistry;
      _dirtyRegistry?.register(
        _checkDirty,
        title: '放弃未保存的定时任务修改？',
        description: '当前定时任务表单有尚未保存的更改，离开后将丢失。',
      );
    }
  }

  @override
  void didUpdateWidget(covariant CronStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final toasts = _feedbackTracker.reconcile(
      widget.gov,
      onCronSaveSuccess: _handleCronSaveSuccess,
      onCronSaveError: _handleCronSaveError,
      onCronDeleteSuccess: _handleCronDeleteSuccess,
    );
    _dispatchToasts(toasts);
    if (!_creatingNew &&
        _selectedJobName == null &&
        widget.gov.cronJobs.isNotEmpty) {
      _loadJobIntoForm(widget.gov.cronJobs.first);
    }
  }

  void _handleCronSaveError() {
    final targetId = widget.gov.lastSaveTargetId;
    final matchesFormSave =
        _awaitingFormSave &&
        (_pendingFormSaveTargetId == null ||
            targetId == null ||
            targetId == _pendingFormSaveTargetId);
    if (matchesFormSave) {
      _pendingRenameTarget = null;
      _pendingFormSaveTargetId = null;
      _awaitingFormSave = false;
    }
  }

  void _handleCronSaveSuccess() {
    final targetId = widget.gov.lastSaveTargetId;
    final isExpectedFormSave =
        _awaitingFormSave &&
        (_pendingFormSaveTargetId == null ||
            targetId == _pendingFormSaveTargetId);
    if (isExpectedFormSave) {
      _awaitingFormSave = false;
      _pendingFormSaveTargetId = null;
      if (_pendingRenameTarget != null) {
        final renamed = _pendingRenameTarget!;
        _pendingRenameTarget = null;
        final match = widget.gov.cronJobs
            .where((j) => j.job == renamed)
            .firstOrNull;
        if (match != null) {
          _loadJobIntoForm(match);
        } else if (targetId == renamed) {
          _selectedJobName = renamed;
          _baselineSnapshot = _currentSnapshot();
        }
        return;
      }
      if (_creatingNew) {
        final createdName = _nameCtrl.text.trim();
        final match = widget.gov.cronJobs
            .where((j) => j.job == createdName)
            .firstOrNull;
        if (match != null) {
          _creatingNew = false;
          _loadJobIntoForm(match);
        } else {
          _baselineSnapshot = _currentSnapshot();
        }
        return;
      }
      if (_selectedJobName != null) {
        final updated = widget.gov.cronJobs
            .where((j) => j.job == _selectedJobName)
            .firstOrNull;
        if (updated != null) {
          _loadJobIntoForm(updated);
        } else {
          _baselineSnapshot = _currentSnapshot();
        }
      }
      _ensureSelectedJobExists();
      return;
    }

    // Unrelated or quick-toggle cron.save: never clobber an active create draft
    // or consume an in-flight form save for a different job.
    if (_creatingNew) {
      return;
    }
    if (_selectedJobName != null && targetId == _selectedJobName) {
      final updated = widget.gov.cronJobs
          .where((j) => j.job == _selectedJobName)
          .firstOrNull;
      if (updated != null) {
        _enabled = updated.enabled;
        _baselineSnapshot = _baselineSnapshot.copyWith(
          enabled: updated.enabled,
        );
      }
    }
    _ensureSelectedJobExists();
  }

  void _handleCronDeleteSuccess() {
    _pendingRenameTarget = null;
    _ensureSelectedJobExists();
  }

  void _ensureSelectedJobExists() {
    if (_selectedJobName == null) return;
    final updated = widget.gov.cronJobs
        .where((j) => j.job == _selectedJobName)
        .firstOrNull;
    if (updated == null) {
      if (widget.gov.cronJobs.isNotEmpty) {
        _loadJobIntoForm(widget.gov.cronJobs.first);
      } else {
        _startCreateNew(notify: false);
      }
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

  @override
  void dispose() {
    _dirtyRegistry?.unregister(_checkDirty);
    _nameCtrl.dispose();
    _promptCtrl.dispose();
    _timesCtrl.dispose();
    _intervalMinsCtrl.dispose();
    _cronExprCtrl.dispose();
    _tzCtrl.dispose();
    super.dispose();
  }

  void _loadJobIntoForm(CronJobView job) {
    _selectedJobName = job.job;
    _pendingRenameTarget = null;
    _awaitingFormSave = false;
    _pendingFormSaveTargetId = null;
    _creatingNew = false;
    _localError = null;
    _nameCtrl.text = job.job;
    _promptCtrl.text = job.prompt ?? '';
    _enabled = job.enabled;
    _role = job.role;
    _project = job.project;
    _ticketMode = job.ticketMode;
    _targetKind = job.targetKind;
    _targetPlanId = job.targetPlanId;
    _tzCtrl.text = job.timezone ?? '';
    if (job.cron != null && job.cron!.trim().isNotEmpty) {
      _mode = _CronScheduleMode.expression;
      _cronExprCtrl.text = job.cron!;
    } else if (job.everyMs != null && job.everyMs! > 0) {
      _mode = _CronScheduleMode.interval;
      final mins = (job.everyMs! / 60000).round().clamp(1, 10080);
      _intervalMinsCtrl.text = '$mins';
    } else if (job.weekdays.isNotEmpty) {
      _mode = _CronScheduleMode.weekly;
      _weekdays = job.weekdays.toSet();
      _timesCtrl.text = job.at.isNotEmpty ? job.at.join(', ') : '09:00';
    } else {
      _mode = _CronScheduleMode.daily;
      _timesCtrl.text = job.at.isNotEmpty ? job.at.join(', ') : '09:00';
    }
    _baselineSnapshot = _currentSnapshot();
  }

  void _startCreateNew({bool notify = true}) {
    void reset() {
      _selectedJobName = null;
      _pendingRenameTarget = null;
      _awaitingFormSave = false;
      _pendingFormSaveTargetId = null;
      _creatingNew = true;
      _localError = null;
      _nameCtrl.clear();
      _promptCtrl.clear();
      _enabled = true;
      _role = null;
      _project = null;
      _ticketMode = 'per_run';
      _targetKind = 'ticket';
      _targetPlanId = null;
      _mode = _CronScheduleMode.daily;
      _timesCtrl.text = '09:00';
      _intervalMinsCtrl.text = '60';
      _cronExprCtrl.text = '0 9 * * 1-5';
      _weekdays = {1, 2, 3, 4, 5};
      _tzCtrl.clear();
      _baselineSnapshot = _currentSnapshot();
    }

    if (notify) {
      setState(reset);
    } else {
      reset();
    }
  }

  _CronFormSnapshot _currentSnapshot() {
    final times =
        (_mode == _CronScheduleMode.daily || _mode == _CronScheduleMode.weekly)
        ? _timesCtrl.text
              .split(RegExp(r'[,，\s]+'))
              .map((e) => e.trim())
              .where((e) => e.isNotEmpty)
              .toList()
        : const <String>[];
    return _CronFormSnapshot(
      name: _nameCtrl.text.trim(),
      prompt: _promptCtrl.text.trim(),
      enabled: _enabled,
      role: _role,
      project: _project,
      ticketMode: _ticketMode,
      targetKind: _targetKind,
      targetPlanId: _targetKind == 'plan' ? _targetPlanId : null,
      mode: _mode,
      weekdays: _mode == _CronScheduleMode.weekly
          ? (_weekdays.toList()..sort())
          : const <int>[],
      times: times,
      intervalMins: _mode == _CronScheduleMode.interval
          ? _intervalMinsCtrl.text.trim()
          : '',
      cronExpr: _mode == _CronScheduleMode.expression
          ? _cronExprCtrl.text.trim()
          : '',
      timezone: _tzCtrl.text.trim(),
    );
  }

  bool get _isDirty => _currentSnapshot() != _baselineSnapshot;

  bool _confirmingDiscard = false;

  Future<bool> _confirmDiscardInternal({required String description}) async {
    if (!_isDirty) return true;
    final registry = _dirtyRegistry;
    if (registry != null) {
      return registry.confirmDiscardIfDirty(
        context,
        title: '放弃未保存的定时任务修改？',
        description: description,
      );
    }
    if (_confirmingDiscard) return false;
    _confirmingDiscard = true;
    try {
      return await confirmDiscardGovernanceChanges(
        context,
        title: '放弃未保存的定时任务修改？',
        description: description,
      );
    } finally {
      _confirmingDiscard = false;
    }
  }

  Future<void> _handleSelectJob(CronJobView job) async {
    if (!_creatingNew && _selectedJobName == job.job) return;
    final discard = await _confirmDiscardInternal(
      description: '当前定时任务表单有尚未保存的更改，切换任务后将丢失。',
    );
    if (!discard || !mounted) return;
    final latest =
        widget.gov.cronJobs.where((j) => j.job == job.job).firstOrNull ?? job;
    setState(() => _loadJobIntoForm(latest));
  }

  Future<void> _handleStartCreateNew() async {
    final discard = await _confirmDiscardInternal(
      description: '当前定时任务表单有尚未保存的更改，新建任务后将丢失。',
    );
    if (!discard || !mounted) return;
    _startCreateNew();
  }

  CronJobView _draftFromForm() {
    final times = _timesCtrl.text
        .split(RegExp(r'[,，\s]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    final mins = int.tryParse(_intervalMinsCtrl.text.trim());
    final tz = _tzCtrl.text.trim();
    return CronJobView(
      job: _nameCtrl.text.trim(),
      enabled: _enabled,
      prompt: _promptCtrl.text.trim().isEmpty ? null : _promptCtrl.text.trim(),
      role: _role,
      project: _project,
      ticketMode: _ticketMode,
      targetKind: _targetKind,
      targetPlanId: _targetKind == 'plan' ? _targetPlanId : null,
      at:
          (_mode == _CronScheduleMode.daily ||
              _mode == _CronScheduleMode.weekly)
          ? times
          : const [],
      weekdays: _mode == _CronScheduleMode.weekly
          ? (_weekdays.toList()..sort())
          : const [],
      everyMs: _mode == _CronScheduleMode.interval && mins != null && mins > 0
          ? mins * 60000
          : null,
      cron: _mode == _CronScheduleMode.expression
          ? _cronExprCtrl.text.trim()
          : null,
      timezone: tz.isEmpty ? null : tz,
    );
  }

  void _submitSave() {
    final draft = _draftFromForm();
    if (!RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(draft.job)) {
      setState(() => _localError = '任务名称仅允许字母、数字、. _ -');
      return;
    }
    if (_mode == _CronScheduleMode.weekly && draft.weekdays.isEmpty) {
      setState(() => _localError = '每周模式请至少选择一天');
      return;
    }
    if (draft.targetKind == 'plan' &&
        (draft.targetPlanId == null || draft.targetPlanId! <= 0)) {
      setState(() => _localError = '投递目标为「指定计划」时请选择目标计划');
      return;
    }
    final preview = previewCronNextRunsLocal(
      draft.copyWith(enabled: true),
      DateTime.now(),
      count: 1,
    );
    if (preview.error != null) {
      setState(() => _localError = preview.error);
      return;
    }
    setState(() => _localError = null);
    final renameFrom =
        (!_creatingNew &&
            _selectedJobName != null &&
            _selectedJobName != draft.job)
        ? _selectedJobName
        : null;
    _pendingRenameTarget = renameFrom != null ? draft.job : null;
    _pendingFormSaveTargetId = draft.job;
    _awaitingFormSave = true;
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

  String _formatDateTime(DateTime dt) {
    String two(int v) => v.toString().padLeft(2, '0');
    const weekNames = ['日', '一', '二', '三', '四', '五', '六'];
    final wd = weekNames[dt.weekday % 7];
    return '${dt.year}-${two(dt.month)}-${two(dt.day)} (周$wd) ${two(dt.hour)}:${two(dt.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final isAdmin = widget.conn.user?.admin ?? false;
    final jobs = widget.gov.cronJobs;

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 780;
        final listPane = _buildListPane(
          context,
          theme,
          jobs,
          isAdmin,
          widget.gov.isLoading,
        );
        final editorPane = _buildEditorPane(context, theme, isAdmin);

        const readOnlyBanner = StageReadOnlyBanner(
          message: '当前为只读视图（仅管理员可新建、修改、删除或触发定时任务）',
        );

        if (wide) {
          return SingleChildScrollView(
            key: const Key('shell.cronStage'),
            controller: widget.scrollController,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!isAdmin) ...[readOnlyBanner, const SizedBox(height: 12)],
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(width: 268, child: listPane),
                    const SizedBox(width: 16),
                    Expanded(child: editorPane),
                  ],
                ),
              ],
            ),
          );
        }

        return SingleChildScrollView(
          key: const Key('shell.cronStage'),
          controller: widget.scrollController,
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!isAdmin) ...[readOnlyBanner, const SizedBox(height: 12)],
              listPane,
              const SizedBox(height: 14),
              editorPane,
            ],
          ),
        );
      },
    );
  }

  Widget _buildListPane(
    BuildContext context,
    FThemeData theme,
    List<CronJobView> jobs,
    bool isAdmin,
    bool isLoading,
  ) {
    final tokens = context.visualTokens;
    final parsedQuery = parseCronSearchQuery(_searchQuery);
    final filteredJobs = jobs
        .where((j) => matchesCronSearchQuery(parsedQuery, j))
        .toList();
    final countLabel = parsedQuery.hasActiveFilters
        ? '已配置 · ${filteredJobs.length} / ${jobs.length}'
        : '已配置 · ${jobs.length}';

    return Container(
      decoration: BoxDecoration(
        color: tokens.sidebar,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
        border: Border.all(color: tokens.hairline),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            StageHeader(
              title: '定时任务',
              itemCount: jobs.length,
              itemCountFormatter: (c) => ' ($c)',
              titleStyle: theme.typography.body.sm.copyWith(
                fontWeight: FontWeight.w600,
                color: tokens.textPrimary,
              ),
              primaryAction: isAdmin
                  ? StageHeaderAction(
                      key: const Key('shell.cron.newButton'),
                      label: '新建',
                      onPress: _handleStartCreateNew,
                    )
                  : null,
            ),
            const SizedBox(height: 10),
            StructuredSearchBar(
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
            if (parsedQuery.hasActiveFilters) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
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
              ),
            ],
            const SizedBox(height: 10),
            AsyncListSection(
              isLoading: isLoading,
              isEmpty: jobs.isEmpty,
              denseSkeleton: true,
              skeletonKey: const Key('shell.cron.loading'),
              emptyBuilder: (_) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  isAdmin
                      ? '暂无定时任务。\n点击右上角「新建」配置周期调度。'
                      : '暂无定时任务。\n请联系管理员配置周期调度。',
                  style: theme.typography.body.xs.copyWith(
                    color: theme.colors.mutedForeground,
                  ),
                ),
              ),
              contentBuilder: (_) => filteredJobs.isEmpty
                  ? Padding(
                      key: const Key('shell.cron.emptyFiltered'),
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SearchResultStatus(
                            message: '没有匹配当前筛选条件的定时任务。',
                            style: theme.typography.body.xs.copyWith(
                              color: theme.colors.mutedForeground,
                            ),
                          ),
                          const SizedBox(height: 8),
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
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final j in filteredJobs)
                          _buildJobTile(context, theme, j, isAdmin),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildJobTile(
    BuildContext context,
    FThemeData theme,
    CronJobView j,
    bool isAdmin,
  ) {
    final selected = !_creatingNew && _selectedJobName == j.job;
    final isRunning = widget.gov.runningCronJobs.contains(j.job);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: selected ? context.visualTokens.active : Colors.transparent,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: Key('shell.cron.item.${j.job}'),
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
          hoverColor: context.visualTokens.hover,
          onTap: () => _handleSelectJob(j),
          child: Container(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        j.job,
                        overflow: TextOverflow.ellipsis,
                        style: theme.typography.body.xs.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (isAdmin) ...[
                      AppIconButton(
                        key: Key('shell.cron.runNow.${j.job}'),
                        semanticLabel: isRunning ? '正在执行定时任务' : '立即执行定时任务',
                        variant: FButtonVariant.ghost,
                        size: FButtonSizeVariant.xs,
                        onPress: isRunning
                            ? null
                            : () => _confirmRunJobNow(j.job),
                        child: isRunning
                            ? const SizedBox(
                                width: 12,
                                height: 12,
                                child: FCircularProgress(
                                  size: FCircularProgressSizeVariant.xs,
                                ),
                              )
                            : const Icon(FLucideIcons.play, size: 12),
                      ),
                      const SizedBox(width: 10),
                      Transform.scale(
                        scale: 0.68,
                        alignment: Alignment.centerRight,
                        child: FSwitch(
                          key: Key('shell.cron.toggle.${j.job}'),
                          semanticsLabel: '启用定时任务 ${j.job}',
                          value: j.enabled,
                          onChange: (next) {
                            final toggled = j.copyWith(enabled: next);
                            context.read<GovernanceBloc>().add(
                              GovernanceCronJobSaved(job: toggled),
                            );
                          },
                        ),
                      ),
                    ] else
                      FBadge(
                        variant: j.enabled
                            ? FBadgeVariant.secondary
                            : FBadgeVariant.outline,
                        child: Text(j.enabled ? '启用' : '已停用'),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  '${j.scheduleSummary}${j.targetKind == 'main'
                      ? ' · 投递主会话'
                      : j.targetKind == 'plan'
                      ? ' · 投递至 ${resolvePlanTitle(maybeWatchPlans(context), j.targetPlanId)}'
                      : ''}',
                  overflow: TextOverflow.ellipsis,
                  style: theme.typography.body.xs.copyWith(
                    fontSize: 11,
                    color: theme.colors.mutedForeground,
                  ),
                ),
                if (j.lastRunAt != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    '上次触发：${formatTimestampShort(j.lastRunAt!)}${j.lastTicketId != null ? " · ${j.lastTicketId}" : ""}',
                    overflow: TextOverflow.ellipsis,
                    style: theme.typography.body.xs.copyWith(
                      fontSize: 10,
                      color: theme.colors.mutedForeground,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEditorPane(
    BuildContext context,
    FThemeData theme,
    bool isAdmin,
  ) {
    final draft = _draftFromForm();
    final preview = previewCronNextRunsLocal(draft, DateTime.now(), count: 5);
    final roleNames = [for (final r in widget.gov.roles) r.name];
    final projectNames = [for (final p in widget.gov.projects) p.name];
    final helperStyle = theme.typography.body.xs.copyWith(
      fontSize: 11,
      color: theme.colors.mutedForeground,
    );

    return Container(
      decoration: BoxDecoration(
        color: context.visualTokens.card,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
        border: Border.all(color: context.visualTokens.borderSubtle),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    _creatingNew
                        ? '新建定时任务'
                        : '编辑定时任务 · ${_selectedJobName ?? ""}',
                    style: theme.typography.body.sm.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                AppTooltip(
                  message: _enabled ? '已启用' : '已暂停',
                  excludeFromSemantics: true,
                  child: Transform.scale(
                    scale: 0.72,
                    alignment: Alignment.centerRight,
                    child: FSwitch(
                      key: const Key('shell.cron.enabledSwitch'),
                      semanticsLabel: '启用定时任务',
                      value: _enabled,
                      onChange: isAdmin
                          ? (v) => setState(() => _enabled = v)
                          : null,
                    ),
                  ),
                ),
              ],
            ),
            if (_localError != null ||
                (CronStageFeedbackTracker.isCronAction(
                      widget.gov.lastSaveAction,
                    ) &&
                    widget.gov.saveError != null)) ...[
              const SizedBox(height: 8),
              Text(
                _localError ?? widget.gov.saveError!,
                style: theme.typography.body.xs.copyWith(
                  color: theme.colors.destructive,
                ),
              ),
            ],
            const SizedBox(height: 12),
            FTextField(
              key: const Key('shell.cron.nameField'),
              enabled: isAdmin,
              control: FTextFieldControl.managed(
                controller: _nameCtrl,
                onChange: (_) => setState(() {}),
              ),
              label: const Text('任务标识'),
              description: Text('仅支持字母、数字、. _ -', style: helperStyle),
              hint: '例如：daily-digest',
            ),
            const SizedBox(height: 12),
            FTextField.multiline(
              key: const Key('shell.cron.promptField'),
              enabled: isAdmin,
              minLines: 3,
              maxLines: 5,
              control: FTextFieldControl.managed(controller: _promptCtrl),
              label: const Text('执行指令'),
              description: Text(
                'Prompt，可留空以使用 rules.yaml 规则',
                style: helperStyle,
              ),
              hint: '每次触发时交给角色/执行器的任务指令…',
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 10,
              children: [
                SizedBox(
                  width: 180,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '指定角色',
                        style: theme.typography.body.xs.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Semantics(
                        label: '指定角色',
                        child: FSelect<String>.rich(
                          key: const Key('shell.cron.roleSelect'),
                          control: FSelectControl.lifted(
                            value: _role ?? '',
                            onChange: (v) {
                              if (!isAdmin) return;
                              setState(() {
                                _role = (v == null || v.isEmpty) ? null : v;
                              });
                            },
                          ),
                          format: (v) => v.isEmpty ? '自动分配' : v,
                          children: [
                            FSelectItem(title: const Text('自动分配'), value: ''),
                            for (final r in roleNames)
                              FSelectItem(title: Text(r), value: r),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(
                  width: 180,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '关联项目',
                        style: theme.typography.body.xs.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Semantics(
                        label: '关联项目',
                        child: FSelect<String>.rich(
                          key: const Key('shell.cron.projectSelect'),
                          control: FSelectControl.lifted(
                            value: _project ?? '',
                            onChange: (v) {
                              if (!isAdmin) return;
                              setState(() {
                                _project = (v == null || v.isEmpty) ? null : v;
                              });
                            },
                          ),
                          format: (v) => v.isEmpty ? '无特定项目' : v,
                          children: [
                            FSelectItem(title: const Text('无特定项目'), value: ''),
                            for (final p in projectNames)
                              FSelectItem(title: Text(p), value: p),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(
                  width: 180,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '工单模式',
                        style: theme.typography.body.xs.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Semantics(
                        label: '工单模式',
                        child: FSelect<String>.rich(
                          key: const Key('shell.cron.ticketModeSelect'),
                          control: FSelectControl.lifted(
                            value: _ticketMode,
                            onChange: (v) {
                              if (!isAdmin || v == null) return;
                              setState(() => _ticketMode = v);
                            },
                          ),
                          format: (v) =>
                              v == 'long_lived' ? '复用长期工单' : '每次新建工单',
                          children: [
                            FSelectItem(
                              title: const Text('每次新建工单'),
                              value: 'per_run',
                            ),
                            FSelectItem(
                              title: const Text('复用长期工单'),
                              value: 'long_lived',
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(
                  width: 180,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '投递目标',
                        style: theme.typography.body.xs.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Semantics(
                        label: '投递目标',
                        child: FSelect<String>.rich(
                          key: const Key('shell.cron.targetKindSelect'),
                          control: FSelectControl.lifted(
                            value: _targetKind,
                            onChange: (v) {
                              if (!isAdmin || v == null) return;
                              setState(() => _targetKind = v);
                            },
                          ),
                          format: (v) => switch (v) {
                            'main' => '主会话',
                            'plan' => '指定计划',
                            _ => '工单',
                          },
                          children: const [
                            FSelectItem(title: Text('工单'), value: 'ticket'),
                            FSelectItem(title: Text('主会话'), value: 'main'),
                            FSelectItem(title: Text('指定计划'), value: 'plan'),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                if (_targetKind == 'plan')
                  SizedBox(
                    width: 260,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '目标计划',
                          style: theme.typography.body.xs.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        PlanSelectorField(
                          key: const Key('shell.cron.targetPlanIdField'),
                          value: _targetPlanId,
                          enabled: isAdmin,
                          onChanged: (v) {
                            if (!isAdmin) return;
                            setState(() => _targetPlanId = v);
                          },
                        ),
                      ],
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            Text(
              '调度频率',
              style: theme.typography.body.xs.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final entry in const [
                  (_CronScheduleMode.daily, '每天'),
                  (_CronScheduleMode.weekly, '每周'),
                  (_CronScheduleMode.interval, '固定间隔'),
                  (_CronScheduleMode.expression, '自定义 Cron'),
                ])
                  FButton(
                    key: Key('shell.cron.mode.${entry.$1.name}'),
                    variant: _mode == entry.$1
                        ? FButtonVariant.primary
                        : FButtonVariant.outline,
                    size: FButtonSizeVariant.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPress: isAdmin
                        ? () => setState(() => _mode = entry.$1)
                        : null,
                    child: Text(entry.$2),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            if (_mode == _CronScheduleMode.weekly) ...[
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (var d = 0; d < 7; d++)
                    FButton(
                      key: Key('shell.cron.weekday.$d'),
                      variant: _weekdays.contains(d)
                          ? FButtonVariant.primary
                          : FButtonVariant.outline,
                      size: FButtonSizeVariant.xs,
                      mainAxisSize: MainAxisSize.min,
                      onPress: isAdmin
                          ? () => setState(() {
                              if (!_weekdays.remove(d)) _weekdays.add(d);
                            })
                          : null,
                      child: Text('周${_kWeekdayLabels[d]}'),
                    ),
                ],
              ),
              const SizedBox(height: 10),
            ],
            if (_mode == _CronScheduleMode.daily ||
                _mode == _CronScheduleMode.weekly) ...[
              FTextField(
                key: const Key('shell.cron.timesField'),
                enabled: isAdmin,
                control: FTextFieldControl.managed(
                  controller: _timesCtrl,
                  onChange: (_) => setState(() {}),
                ),
                label: const Text('触发时间'),
                description: Text('HH:MM 格式，多个用逗号分隔', style: helperStyle),
                hint: '09:00, 18:00',
              ),
            ] else if (_mode == _CronScheduleMode.interval) ...[
              FTextField(
                key: const Key('shell.cron.intervalField'),
                enabled: isAdmin,
                keyboardType: TextInputType.number,
                control: FTextFieldControl.managed(
                  controller: _intervalMinsCtrl,
                  onChange: (_) => setState(() {}),
                ),
                label: const Text('间隔分钟数'),
                hint: '60',
              ),
            ] else ...[
              FTextField(
                key: const Key('shell.cron.exprField'),
                enabled: isAdmin,
                control: FTextFieldControl.managed(
                  controller: _cronExprCtrl,
                  onChange: (_) => setState(() {}),
                ),
                label: const Text('Cron 表达式'),
                description: Text('标准 5 段格式：分 时 日 月 周', style: helperStyle),
                hint: '0 9 * * 1-5',
              ),
            ],
            const SizedBox(height: 10),
            FTextField(
              key: const Key('shell.cron.tzField'),
              enabled: isAdmin,
              control: FTextFieldControl.managed(
                controller: _tzCtrl,
                onChange: (_) => setState(() {}),
              ),
              label: const Text('时区'),
              description: Text('可选，留空为本机时区', style: helperStyle),
              hint: '例如：Asia/Shanghai 或 UTC',
            ),
            const SizedBox(height: 14),
            Container(
              key: const Key('shell.cron.nextRunsPreview'),
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: context.visualTokens.hover,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
                border: Border.all(color: context.visualTokens.borderSubtle),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '未来 5 次触发预览',
                    style: theme.typography.body.xs.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  if (!_enabled)
                    Text(
                      '当前任务已暂停，不会自动触发。',
                      style: theme.typography.body.xs.copyWith(
                        color: theme.colors.mutedForeground,
                      ),
                    )
                  else if (preview.error != null)
                    Text(
                      preview.error!,
                      style: theme.typography.body.xs.copyWith(
                        color: theme.colors.destructive,
                      ),
                    )
                  else if (preview.runs.isEmpty)
                    Text(
                      '未计算出未来的触发时间。',
                      style: theme.typography.body.xs.copyWith(
                        color: theme.colors.mutedForeground,
                      ),
                    )
                  else
                    for (var i = 0; i < preview.runs.length; i++)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 2),
                        child: Text(
                          '${i + 1}. ${_formatDateTime(preview.runs[i])}',
                          style: theme.typography.body.xs.copyWith(
                            fontFamily: 'monospace',
                            color: theme.colors.mutedForeground,
                          ),
                        ),
                      ),
                ],
              ),
            ),
            if (isAdmin) ...[
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FButton(
                    key: const Key('shell.cron.saveButton'),
                    variant: FButtonVariant.primary,
                    size: FButtonSizeVariant.sm,
                    mainAxisSize: MainAxisSize.min,
                    onPress: widget.gov.isSaving ? null : _submitSave,
                    child: Text(widget.gov.isSaving ? '保存中…' : '保存任务'),
                  ),
                  if (!_creatingNew && _selectedJobName != null)
                    Builder(
                      builder: (_) {
                        final isRunningSelected = widget.gov.runningCronJobs
                            .contains(_selectedJobName);
                        return FButton(
                          key: const Key('shell.cron.editorRunNow'),
                          variant: FButtonVariant.outline,
                          size: FButtonSizeVariant.sm,
                          mainAxisSize: MainAxisSize.min,
                          prefix: isRunningSelected
                              ? const SizedBox(
                                  width: 12,
                                  height: 12,
                                  child: FCircularProgress(
                                    size: FCircularProgressSizeVariant.xs,
                                  ),
                                )
                              : const Icon(FLucideIcons.play, size: 12),
                          onPress: isRunningSelected
                              ? null
                              : () => _confirmRunJobNow(_selectedJobName!),
                          child: Text(isRunningSelected ? '执行中…' : '立即执行'),
                        );
                      },
                    ),
                  if (!_creatingNew && _selectedJobName != null)
                    FButton(
                      key: const Key('shell.cron.deleteButton'),
                      variant: FButtonVariant.ghost,
                      size: FButtonSizeVariant.sm,
                      mainAxisSize: MainAxisSize.min,
                      onPress: () => _confirmDeleteJob(_selectedJobName!),
                      child: const Text('删除'),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _CronFormSnapshot {
  final String name;
  final String prompt;
  final bool enabled;
  final String? role;
  final String? project;
  final String ticketMode;
  final String targetKind;
  final int? targetPlanId;
  final _CronScheduleMode mode;
  final List<int> weekdays;
  final List<String> times;
  final String intervalMins;
  final String cronExpr;
  final String timezone;

  const _CronFormSnapshot({
    required this.name,
    required this.prompt,
    required this.enabled,
    required this.role,
    required this.project,
    required this.ticketMode,
    required this.targetKind,
    required this.targetPlanId,
    required this.mode,
    required this.weekdays,
    required this.times,
    required this.intervalMins,
    required this.cronExpr,
    required this.timezone,
  });

  _CronFormSnapshot copyWith({bool? enabled}) {
    return _CronFormSnapshot(
      name: name,
      prompt: prompt,
      enabled: enabled ?? this.enabled,
      role: role,
      project: project,
      ticketMode: ticketMode,
      targetKind: targetKind,
      targetPlanId: targetPlanId,
      mode: mode,
      weekdays: weekdays,
      times: times,
      intervalMins: intervalMins,
      cronExpr: cronExpr,
      timezone: timezone,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _CronFormSnapshot &&
          name == other.name &&
          prompt == other.prompt &&
          enabled == other.enabled &&
          role == other.role &&
          project == other.project &&
          ticketMode == other.ticketMode &&
          targetKind == other.targetKind &&
          targetPlanId == other.targetPlanId &&
          mode == other.mode &&
          listEquals(weekdays, other.weekdays) &&
          listEquals(times, other.times) &&
          intervalMins == other.intervalMins &&
          cronExpr == other.cronExpr &&
          timezone == other.timezone;

  @override
  int get hashCode => Object.hash(
    name,
    prompt,
    enabled,
    role,
    project,
    ticketMode,
    targetKind,
    targetPlanId,
    mode,
    Object.hashAll(weekdays),
    Object.hashAll(times),
    intervalMins,
    cronExpr,
    timezone,
  );
}
