import 'package:flutter/foundation.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/platform/system_fonts.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/timezone/iana_timezone.dart';
import '../../../../core/ui_labels.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../../../../core/widgets/stage_scaffold.dart';
import '../shared/governance_detail_chrome.dart';
import '../shared/governance_detail_lifecycle.dart';
import '../shared/plan_selector_field.dart';
import 'iana_timezone_picker.dart';

import 'package:superagent_ui/superagent_ui.dart';

enum _CronScheduleMode { daily, weekly, interval, expression }

/// Paseo-inspired drill-down create/edit view for a single [CronJobView],
/// matching the visual rhythm of `PluginDetailView` and `McpDetailView`.
class CronJobDetailView extends StatefulWidget {
  final CronJobView? job;
  final bool isCreating;
  final bool isAdmin;
  final bool isBusy;
  final bool isRunning;
  final String? saveError;
  final String? lastSaveAction;
  final String? lastSaveTargetId;
  final int saveSuccessNonce;
  final int? saveErrorNonce;
  final List<RoleView> roles;
  final List<ProjectView> projects;
  final ScrollController scrollController;
  final VoidCallback onBack;
  final VoidCallback? onClearSaveError;
  final void Function(CronJobView draft, {String? renameFrom}) onSave;
  final ValueChanged<String> onRunNow;
  final ValueChanged<String> onDelete;

  const CronJobDetailView({
    super.key,
    required this.job,
    required this.isCreating,
    required this.isAdmin,
    required this.isBusy,
    this.isRunning = false,
    required this.saveError,
    this.lastSaveAction,
    this.lastSaveTargetId,
    required this.saveSuccessNonce,
    this.saveErrorNonce,
    required this.roles,
    required this.projects,
    required this.scrollController,
    required this.onBack,
    this.onClearSaveError,
    required this.onSave,
    required this.onRunNow,
    required this.onDelete,
  });

  @override
  State<CronJobDetailView> createState() => _CronJobDetailViewState();
}

class _CronJobDetailViewState extends State<CronJobDetailView> {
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
  bool _previewInJobTimezone = true;
  String? _localError;
  late _CronFormSnapshot _baselineSnapshot;
  final GovernanceDetailSaveTracker _saveTracker = GovernanceDetailSaveTracker(
    expectedAction: 'cron.save',
    allowNullTargetId: true,
    reloadWhenClean: true,
  );
  late final GovernanceDetailDirtyGuard _dirtyGuard =
      GovernanceDetailDirtyGuard(
        isDirty: () => _isDirty,
        leaveTitle: '放弃未保存的定时任务修改？',
        leaveDescription: '当前定时任务表单有尚未保存的更改，离开后将丢失。',
        backDescription: '当前定时任务表单有尚未保存的更改，返回后将丢失。',
      );

  static const _kWeekdayLabels = ['日', '一', '二', '三', '四', '五', '六'];

  /// Maximum supported interval in minutes (10 years = 3,650 days), ensuring
  /// `mins * 60000` stays well within JS `Number.MAX_SAFE_INTEGER` (`2^53 - 1`)
  /// and Dart VM 64-bit signed integer limits without overflow or precision loss.
  static const int _maxIntervalMinutes = 5256000;
  static final RegExp _digitsOnlyPattern = RegExp(r'^\d+$');

  _CronFormSnapshot _currentSnapshot() {
    final times = _timesCtrl.text
        .split(RegExp(r'[,，\s]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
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
      times:
          (_mode == _CronScheduleMode.daily ||
              _mode == _CronScheduleMode.weekly)
          ? times
          : const [],
      weekdays: _mode == _CronScheduleMode.weekly
          ? _weekdays.toSet()
          : const {},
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

  @override
  void initState() {
    super.initState();
    _syncFromWidget();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _dirtyGuard.attach(context);
  }

  @override
  void didUpdateWidget(covariant CronJobDetailView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isCreating != widget.isCreating ||
        oldWidget.job?.job != widget.job?.job) {
      _saveTracker.reset();
      _syncFromWidget();
      return;
    }

    // Preserve unsaved user edits on failed saves/renames and unrelated actions
    // such as cron.run, concurrent cron.save for another job, or watch/wakeup cancellations.
    final outcome = _saveTracker.handleUpdate(
      oldSaveSuccessNonce: oldWidget.saveSuccessNonce,
      saveSuccessNonce: widget.saveSuccessNonce,
      saveErrorNonce: widget.saveErrorNonce,
      lastSaveAction: widget.lastSaveAction,
      lastSaveTargetId: widget.lastSaveTargetId,
      isDirty: _isDirty,
    );
    if (outcome == GovernanceSaveUpdateOutcome.reload) {
      _syncFromWidget();
    }
  }

  void _syncFromWidget() {
    final job = widget.job;
    if (widget.isCreating || job == null) {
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
      return;
    }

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
      final mins = (job.everyMs! / 60000).round();
      _intervalMinsCtrl.text = '${mins < 1 ? 1 : mins}';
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

  Future<void> _handleBack() =>
      _dirtyGuard.handleBack(context, onBack: widget.onBack);

  @override
  void dispose() {
    _dirtyGuard.dispose();
    _nameCtrl.dispose();
    _promptCtrl.dispose();
    _timesCtrl.dispose();
    _intervalMinsCtrl.dispose();
    _cronExprCtrl.dispose();
    _tzCtrl.dispose();
    super.dispose();
  }

  int? _parseIntervalMinutes() {
    final raw = _intervalMinsCtrl.text.trim();
    if (!_digitsOnlyPattern.hasMatch(raw)) return null;
    final mins = int.tryParse(raw);
    if (mins == null || mins <= 0 || mins > _maxIntervalMinutes) return null;
    return mins;
  }

  CronJobView _draftFromForm() {
    final times = _timesCtrl.text
        .split(RegExp(r'[,，\s]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    final mins = _parseIntervalMinutes();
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
      everyMs: _mode == _CronScheduleMode.interval && mins != null
          ? mins * 60000
          : null,
      cron: _mode == _CronScheduleMode.expression
          ? _cronExprCtrl.text.trim()
          : null,
      timezone: tz.isEmpty ? null : tz,
    );
  }

  String? _validateIntervalInput() {
    if (_mode != _CronScheduleMode.interval) return null;
    final raw = _intervalMinsCtrl.text.trim();
    if (!_digitsOnlyPattern.hasMatch(raw)) {
      return '间隔分钟数必须为正整数（大于 0 的整数）';
    }
    final mins = int.tryParse(raw);
    if (mins == null || mins > _maxIntervalMinutes) {
      return '间隔分钟数不能超过 $_maxIntervalMinutes（10 年）';
    }
    if (mins <= 0) {
      return '间隔分钟数必须为正整数（大于 0 的整数）';
    }
    return null;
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
    final intervalError = _validateIntervalInput();
    if (intervalError != null) {
      setState(() => _localError = intervalError);
      return;
    }
    final tzError = validateIanaTimezone(draft.timezone);
    if (tzError != null) {
      setState(() => _localError = tzError);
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
    final originalName = widget.job?.job;
    final renameFrom =
        (!widget.isCreating &&
            originalName != null &&
            originalName != draft.job)
        ? originalName
        : null;
    _saveTracker.beginSave(
      targetId: draft.job,
      successNonce: widget.saveSuccessNonce,
      errorNonce: widget.saveErrorNonce ?? 0,
    );
    widget.onSave(draft, renameFrom: renameFrom);
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final isAdmin = widget.isAdmin;
    final existingJob = widget.job;
    final draft = _draftFromForm();
    final now = DateTime.now();
    final intervalError = _validateIntervalInput();
    final tzTrimmed = draft.timezone;
    final jobLocation = resolveIanaLocation(tzTrimmed);
    final tzError = (tzTrimmed != null && jobLocation == null)
        ? validateIanaTimezone(tzTrimmed)
        : null;
    final preview = intervalError != null
        ? (runs: const <DateTime>[], error: intervalError)
        : tzError != null
        ? (runs: const <DateTime>[], error: tzError)
        : previewCronNextRunsLocal(draft, now, count: 5);
    final useJobTimezone = _previewInJobTimezone && jobLocation != null;
    final previewTimezoneLabel = tzError != null
        ? '无效时区'
        : useJobTimezone
        ? tzTrimmed!
        : '本机时间 (${formatLocalTimezoneLabel(now)})';
    final roleNames = [for (final r in widget.roles) r.name];
    final projectNames = [for (final p in widget.projects) p.name];
    final helperStyle = theme.typography.body.xs.copyWith(
      fontSize: 11,
      color: theme.colors.mutedForeground,
    );
    final errorMessage = _localError ?? widget.saveError;
    final detailKey = widget.isCreating || existingJob == null
        ? const Key('shell.cron.detail.new')
        : Key('shell.cron.detail.${existingJob.job}');

    return StageScrollBody(
      scrollKey: detailKey,
      controller: widget.scrollController,
      children: [
        // Top bar: Back + Overflow menu
        GovernanceDetailTopBar(
          backButtonKey: const Key('shell.cron.detail.back'),
          backLabel: '定时任务',
          onBack: _handleBack,
          showMoreMenu: isAdmin && !widget.isCreating && existingJob != null,
          moreMenuKey: const Key('shell.cron.detail.moreMenu'),
          menuActions: [
            if (existingJob != null) ...[
              GovernanceDetailMenuAction(
                prefix: widget.isRunning
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: SaSpinner(size: SaSpinnerSize.sm),
                      )
                    : const Icon(LucideIcons.play, size: 14),
                title: Text(widget.isRunning ? '执行中…' : '立即执行'),
                onPress: widget.isRunning
                    ? null
                    : () => widget.onRunNow(existingJob.job),
              ),
              GovernanceDetailMenuAction(
                prefix: Icon(
                  LucideIcons.trash2,
                  size: 14,
                  color: tokens.dangerText,
                ),
                title: Text('删除任务', style: TextStyle(color: tokens.dangerText)),
                onPress: () => widget.onDelete(existingJob.job),
              ),
            ],
          ],
        ),
        const SizedBox(height: 12),

        // Header summary card
        GovernanceDetailHeroCard(
          crossAxisAlignment: CrossAxisAlignment.center,
          icon: LucideIcons.calendarClock,
          iconSize: 20,
          active: _enabled,
          switchKey: const Key('shell.cron.enabledSwitch'),
          switchLabel: '启用定时任务',
          switchTooltip: _enabled ? '已启用' : '已暂停',
          onSwitchChanged: isAdmin ? (v) => setState(() => _enabled = v) : null,
          body: [
            SemanticHeading(
              level: 2,
              child: Text(
                widget.isCreating || existingJob == null
                    ? '新建定时任务'
                    : '编辑定时任务 · ${existingJob.job}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.typography.body.md.copyWith(
                  fontWeight: FontWeight.w600,
                  color: tokens.textPrimary,
                ),
              ),
            ),
            const SizedBox(height: 3),
            Text(
              [
                draft.scheduleSummary,
                if (draft.timezone != null && draft.timezone!.isNotEmpty)
                  draft.timezone!,
                if (existingJob?.lastRunAt != null)
                  '上次触发：${formatTimestampShort(existingJob!.lastRunAt!)}${existingJob.lastTicketId != null ? ' · ${existingJob.lastTicketId}' : ''}',
              ].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.typography.body.xs.copyWith(
                color: tokens.textSecondary,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),

        if (!isAdmin) ...[
          const StageReadOnlyBanner(message: '当前为只读视图（仅管理员可修改、删除或立即触发周期任务）'),
          const SizedBox(height: 12),
        ],

        if (errorMessage != null) ...[
          GovernanceDetailSaveErrorBanner(
            message: errorMessage,
            onDismiss: () {
              if (_localError != null) {
                setState(() => _localError = null);
              } else {
                widget.onClearSaveError?.call();
              }
            },
          ),
          const SizedBox(height: 12),
        ],

        // Section 1: Identity & Routing
        GovernanceDetailCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '基本配置与投递',
                style: theme.typography.body.sm.copyWith(
                  fontWeight: FontWeight.w600,
                  color: tokens.textPrimary,
                ),
              ),
              const SizedBox(height: 12),
              SaTextField(
                key: const Key('shell.cron.nameField'),
                enabled: isAdmin,
                controller: _nameCtrl,
                onChanged: (_) => setState(() {}),
                labelWidget: const Text('任务标识'),
                descriptionWidget: Text('仅支持字母、数字、. _ -', style: helperStyle),
                hint: '例如：daily-digest',
              ),
              const SizedBox(height: 12),
              SaTextField(
                key: const Key('shell.cron.promptField'),
                enabled: isAdmin,
                minLines: 3,
                maxLines: 5,
                controller: _promptCtrl,
                labelWidget: const Text('执行指令'),
                descriptionWidget: Text(
                  'Prompt，可留空以使用 rules.yaml 规则',
                  style: helperStyle,
                ),
                hint: '每次触发时交给角色/执行器的任务指令…',
              ),
              const SizedBox(height: 14),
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
                          child: SaSelect<String>(
                            key: const Key('shell.cron.roleSelect'),
                            semanticLabel: '指定角色',
                            enabled: isAdmin,
                            value: _role ?? '',
                            format: (v) => v.isEmpty ? '自动分配' : v,
                            options: [
                              const SaSelectOption<String>(
                                value: '',
                                label: '自动分配',
                              ),
                              for (final r in roleNames)
                                SaSelectOption<String>(value: r, label: r),
                            ],
                            onChanged: (v) {
                              if (!isAdmin) return;
                              setState(() {
                                _role = v.isEmpty ? null : v;
                              });
                            },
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
                          child: SaSelect<String>(
                            key: const Key('shell.cron.projectSelect'),
                            semanticLabel: '关联项目',
                            enabled: isAdmin,
                            value: _project ?? '',
                            format: (v) => v.isEmpty ? '无特定项目' : v,
                            options: [
                              const SaSelectOption<String>(
                                value: '',
                                label: '无特定项目',
                              ),
                              for (final p in projectNames)
                                SaSelectOption<String>(value: p, label: p),
                            ],
                            onChanged: (v) {
                              if (!isAdmin) return;
                              setState(() {
                                _project = v.isEmpty ? null : v;
                              });
                            },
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
                          child: SaSelect<String>(
                            key: const Key('shell.cron.ticketModeSelect'),
                            semanticLabel: '工单模式',
                            enabled: isAdmin,
                            value: _ticketMode,
                            format: (v) =>
                                v == 'long_lived' ? '复用长期工单' : '每次新建工单',
                            options: const [
                              SaSelectOption<String>(
                                value: 'per_run',
                                label: '每次新建工单',
                              ),
                              SaSelectOption<String>(
                                value: 'long_lived',
                                label: '复用长期工单',
                              ),
                            ],
                            onChanged: (v) {
                              if (!isAdmin) return;
                              setState(() => _ticketMode = v);
                            },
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
                          child: SaSelect<String>(
                            key: const Key('shell.cron.targetKindSelect'),
                            semanticLabel: '投递目标',
                            enabled: isAdmin,
                            value: _targetKind,
                            format: (v) => switch (v) {
                              'main' => '主会话',
                              'plan' => '指定计划',
                              _ => '工单',
                            },
                            options: const [
                              SaSelectOption<String>(
                                value: 'ticket',
                                label: '工单',
                              ),
                              SaSelectOption<String>(
                                value: 'main',
                                label: '主会话',
                              ),
                              SaSelectOption<String>(
                                value: 'plan',
                                label: '指定计划',
                              ),
                            ],
                            onChanged: (v) {
                              if (!isAdmin) return;
                              setState(() => _targetKind = v);
                            },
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
            ],
          ),
        ),
        const SizedBox(height: 12),

        // Section 2: Schedule & Next Runs Preview
        GovernanceDetailCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '调度计划与触发预览',
                style: theme.typography.body.sm.copyWith(
                  fontWeight: FontWeight.w600,
                  color: tokens.textPrimary,
                ),
              ),
              const SizedBox(height: 12),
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
                    SaButton.custom(
                      key: Key('shell.cron.mode.${entry.$1.name}'),
                      variant: _mode == entry.$1
                          ? SaButtonVariant.primary
                          : SaButtonVariant.outline,
                      size: SaButtonSize.xs,
                      mainAxisSize: MainAxisSize.min,
                      onPressed: isAdmin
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
                      SaButton.custom(
                        key: Key('shell.cron.weekday.$d'),
                        variant: _weekdays.contains(d)
                            ? SaButtonVariant.primary
                            : SaButtonVariant.outline,
                        size: SaButtonSize.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPressed: isAdmin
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
                SaTextField(
                  key: const Key('shell.cron.timesField'),
                  enabled: isAdmin,
                  controller: _timesCtrl,
                  onChanged: (_) => setState(() {}),
                  labelWidget: const Text('触发时间'),
                  descriptionWidget: Text(
                    'HH:MM 格式，多个用逗号分隔',
                    style: helperStyle,
                  ),
                  hint: '09:00, 18:00',
                ),
              ] else if (_mode == _CronScheduleMode.interval) ...[
                SaTextField(
                  key: const Key('shell.cron.intervalField'),
                  enabled: isAdmin,
                  keyboardType: TextInputType.number,
                  controller: _intervalMinsCtrl,
                  onChanged: (_) => setState(() {}),
                  labelWidget: const Text('间隔分钟数'),
                  descriptionWidget: Text('请输入大于 0 的整数分钟数', style: helperStyle),
                  hint: '60',
                ),
                if (intervalError != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    intervalError,
                    key: const Key('shell.cron.intervalError'),
                    style: theme.typography.body.xs.copyWith(
                      color: tokens.dangerText,
                    ),
                  ),
                ],
              ] else ...[
                SaTextField(
                  key: const Key('shell.cron.exprField'),
                  enabled: isAdmin,
                  controller: _cronExprCtrl,
                  onChanged: (_) => setState(() {}),
                  labelWidget: const Text('Cron 表达式'),
                  descriptionWidget: Text(
                    '标准 5 段格式：分 时 日 月 周',
                    style: helperStyle,
                  ),
                  hint: '0 9 * * 1-5',
                ),
              ],
              const SizedBox(height: 10),
              IanaTimezonePicker(
                controller: _tzCtrl,
                enabled: isAdmin,
                errorText: tzError,
                onChanged: () => setState(() {}),
              ),
              const SizedBox(height: 14),
              Container(
                key: const Key('shell.cron.nextRunsPreview'),
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: tokens.softCard,
                  borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
                  border: Border.all(color: tokens.borderSubtle),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: double.infinity,
                      child: Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          Text(
                            '未来 5 次触发预览 · $previewTimezoneLabel',
                            key: const Key('shell.cron.previewHeader'),
                            style: theme.typography.body.xs.copyWith(
                              fontWeight: FontWeight.w600,
                              color: tokens.textPrimary,
                            ),
                          ),
                          if (tzError == null)
                            _PreviewTimezoneToggle(
                              inJobTimezone: _previewInJobTimezone,
                              hasJobTimezone: jobLocation != null,
                              onChanged: (v) =>
                                  setState(() => _previewInJobTimezone = v),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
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
                          color: tokens.dangerText,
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
                          padding: const EdgeInsets.only(bottom: 3),
                          child: Text(
                            '${i + 1}. ${formatZonedPreviewDateTime(preview.runs[i], location: useJobTimezone ? jobLocation : null)}',
                            style: buildMonoTextStyle(
                              base: theme.typography.body.xs,
                              color: tokens.textPrimary,
                            ),
                          ),
                        ),
                  ],
                ),
              ),
            ],
          ),
        ),

        if (isAdmin) ...[
          const SizedBox(height: 16),
          GovernanceDetailActionBar(
            leading: !widget.isCreating && existingJob != null
                ? SaButton.custom(
                    key: const Key('shell.cron.deleteButton'),
                    variant: SaButtonVariant.ghost,
                    size: SaButtonSize.sm,
                    mainAxisSize: MainAxisSize.min,
                    onPressed: widget.isBusy
                        ? null
                        : () => widget.onDelete(existingJob.job),
                    child: Text(
                      '删除',
                      style: TextStyle(color: tokens.dangerText),
                    ),
                  )
                : null,
            trailing: [
              if (widget.isCreating || existingJob == null) ...[
                SaButton.custom(
                  variant: SaButtonVariant.outline,
                  size: SaButtonSize.sm,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: widget.isBusy ? null : _handleBack,
                  child: const Text('取消'),
                ),
                SaButton.custom(
                  key: const Key('shell.cron.saveButton'),
                  variant: SaButtonVariant.primary,
                  size: SaButtonSize.sm,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: widget.isBusy ? null : _submitSave,
                  child: Text(widget.isBusy ? '创建中…' : '创建任务'),
                ),
              ] else ...[
                SaButton.custom(
                  key: const Key('shell.cron.editorRunNow'),
                  variant: SaButtonVariant.outline,
                  size: SaButtonSize.sm,
                  mainAxisSize: MainAxisSize.min,
                  leading: widget.isRunning
                      ? const SizedBox(
                          width: 12,
                          height: 12,
                          child: SaSpinner(size: SaSpinnerSize.sm),
                        )
                      : const Icon(LucideIcons.play, size: 12),
                  onPressed: (widget.isBusy || widget.isRunning)
                      ? null
                      : () => widget.onRunNow(existingJob.job),
                  child: Text(widget.isRunning ? '执行中…' : '立即执行'),
                ),
                SaButton.custom(
                  key: const Key('shell.cron.saveButton'),
                  variant: SaButtonVariant.primary,
                  size: SaButtonSize.sm,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: widget.isBusy ? null : _submitSave,
                  child: Text(widget.isBusy ? '保存中…' : '保存任务'),
                ),
              ],
            ],
          ),
        ],
      ],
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
  final List<String> times;
  final Set<int> weekdays;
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
    required this.times,
    required this.weekdays,
    required this.intervalMins,
    required this.cronExpr,
    required this.timezone,
  });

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
          listEquals(times, other.times) &&
          setEquals(weekdays, other.weekdays) &&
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
    Object.hashAll(times),
    Object.hashAllUnordered(weekdays),
    intervalMins,
    cronExpr,
    timezone,
  );
}

class _PreviewTimezoneToggle extends StatelessWidget {
  final bool inJobTimezone;
  final bool hasJobTimezone;
  final ValueChanged<bool> onChanged;

  const _PreviewTimezoneToggle({
    required this.inJobTimezone,
    required this.hasJobTimezone,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final jobActive = inJobTimezone && hasJobTimezone;
    final localActive = !jobActive;

    Widget segment({
      required Key itemKey,
      required String label,
      required bool active,
      required VoidCallback? onTap,
    }) {
      return FocusableInteractiveControl(
        key: itemKey,
        semanticLabel: label,
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: active ? tokens.card : null,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
          ),
          child: Text(
            label,
            style: theme.typography.body.xs.copyWith(
              fontSize: 11,
              fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              color: active
                  ? tokens.textPrimary
                  : (onTap == null
                        ? tokens.textTertiary
                        : tokens.textSecondary),
            ),
          ),
        ),
      );
    }

    return Container(
      key: const Key('shell.cron.previewModeToggle'),
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: tokens.hover,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          segment(
            itemKey: const Key('shell.cron.previewMode.job'),
            label: '任务时区',
            active: jobActive,
            onTap: hasJobTimezone ? () => onChanged(true) : null,
          ),
          const SizedBox(width: 2),
          segment(
            itemKey: const Key('shell.cron.previewMode.local'),
            label: '本机时间',
            active: localActive,
            onTap: () => onChanged(false),
          ),
        ],
      ),
    );
  }
}
