/// Centralized user-facing Chinese labels and human-readable formatters
/// replacing internal/protocol jargon (`Router`, `Eval`, `Worker`, `Solo`,
/// `Effect`, `Outbox`, `Code 0`, `wont_do`, `false_wake`, raw trace event
/// keys, untranslated queue states, etc.).
library;

/// Canonical Simplified Chinese domain nouns aligned with `DESIGN.md`.
const String mainSessionLabel = '主会话';
const String planSessionLabel = '计划会话';
const String executorLabel = '执行器';
const String directExecutionLabel = '角色直接执行';
const String effectQueueLabel = '外部同步';
const String outboxQueueLabel = '消息投递';
const String lifecycleHooksLabel = '生命周期钩子';
const String hookTabLabel = '钩子';
const String hookIdLabel = '钩子标识';
const String memoryScopeTargetLabel = '适用对象';
const String observabilityJournalTitle = '全局事件流';

/// Unassigned project owner fallback label (replaces `Router`).
const String projectOwnerUnassignedLabel = '未指定（由$mainSessionLabel自动分配）';

/// Human-readable Chinese status badge for inline question cards.
String questionStatusLabel(String status, {required bool isAgentTargeted}) =>
    switch (status) {
      'answered' => isAgentTargeted ? '$mainSessionLabel已答复' : '已答复',
      'declined' => '$mainSessionLabel拒答',
      'dismissed' => '已关闭',
      _ => isAgentTargeted ? '等待$mainSessionLabel' : '待确认',
    };

/// Default title for an inline question card when no explicit title is set.
String questionDefaultTitle({required bool isAgentTargeted}) =>
    isAgentTargeted ? '计划向$mainSessionLabel的提问' : '需要你的确认';

/// Human-readable declined summary for an agent-targeted question card.
String questionDeclinedSummary(String? reason) =>
    '$mainSessionLabel拒答：${reason ?? '（未给出理由）'}';

/// Pending hint shown on agent-targeted question cards awaiting coordinator reply.
const String questionAgentPendingHint = '等待$mainSessionLabel回答…';

/// Human-readable Chinese label for layered memory scope kinds.
String memoryScopeKindLabel(String scopeKind) => switch (scopeKind) {
  'all' => '全部',
  'global' => '全局',
  'project' => '项目',
  'role' => '角色',
  'plan' => '计划',
  'worker' => executorLabel,
  'legacy' => '历史定论',
  _ => scopeKind,
};

/// Formats a memory scope badge (e.g. `全局`, `执行器:claude-local`).
String formatMemoryScopeTag(String scopeKind, [String scopeId = '']) {
  final base = memoryScopeKindLabel(scopeKind);
  final trimmed = scopeId.trim();
  return scopeKind == 'global' || trimmed.isEmpty ? base : '$base:$trimmed';
}

/// Scope injection priority hint displayed in memory management screens.
const String memoryScopePriorityHint =
    '按作用域优先级注入会话：计划 > 项目 > 角色 > $executorLabel > 全局';

/// Placeholder hint for the memory scope target input field.
String memoryScopeIdHint(String scopeKind) => switch (scopeKind) {
  'project' => '输入项目名，如 acme/app',
  'role' => '输入角色名，如 PlanOrchestrator',
  'plan' => '输入计划 ID 数字，如 12',
  'worker' => '输入$executorLabel配置名，如 claude-local',
  _ => '输入$memoryScopeTargetLabel',
};

/// Placeholder hint for promoting a legacy decision to a scoped memory.
const String memoryPromoteScopeIdHint = '输入项目/角色/$executorLabel名称';

/// Empty-state copy when a ticket has no standalone executor run stream.
const String executorStreamEmptyHint =
    '当前工单暂无独立$executorLabel原始运行流（$directExecutionLabel或尚未启动$executorLabel）。';

/// Waiting-state copy while an executor stream is running with no events yet.
const String executorStreamWaitingHint = '等待$executorLabel输出首条事件…';

/// Live-activity panel header when an executor is actively running.
const String executorLiveActivityTitle = '$executorLabel实时动态';

/// Placeholder copy while an executor is starting and has not emitted tool activity.
const String executorStartingActivityHint = '$executorLabel正在启动，等待首条工具动态…';

/// Formats the title for a direct role execution (formerly `Solo`) run record.
String directExecutionRunTitle({String? roleName, String? assignmentId}) => [
  directExecutionLabel,
  if (roleName != null && roleName.isNotEmpty) roleName,
  if (assignmentId != null && assignmentId.isNotEmpty) assignmentId,
].join(' · ');

/// Explanation shown on direct role execution records without an executor run log.
const String directExecutionNoLogHint =
    '由$directExecutionLabel完成，无独立$executorLabel运行留档';

/// Title for the observability background queues monitoring card.
const String observabilityQueuesTitle =
    '$effectQueueLabel / $outboxQueueLabel队列监控';

/// Human-readable Chinese label for observability queue kinds (`effect`, `outbox`).
String queueKindLabel(String queue) => switch (queue) {
  'effect' || 'effects' => effectQueueLabel,
  'outbox' => outboxQueueLabel,
  _ => queue,
};

/// Human-readable Chinese label for observability queue item states.
String queueStateLabel(String state) => switch (state) {
  'pending' => '待处理',
  'retrying' => '重试中',
  'dead' => '已失败',
  _ => state,
};

/// Human-readable Chinese label for observability queue item kinds.
String queueItemKindLabel(String kind) => switch (kind) {
  'eval' => '意图评估',
  'title' => '生成标题',
  'launch' => '启动$executorLabel',
  'retry' => '重试任务',
  'cancel' => '取消执行',
  'unplaced' => '缺少可用$executorLabel通知',
  'review_deadline' => '审核超时兜底',
  'role_card' => '角色卡片推送',
  'plan_card' => '计划卡片推送',
  'relay' => '中转汇报',
  'relay_deadline' => '汇报超时兜底',
  'hook' => '执行$lifecycleHooksLabel',
  'internal' => '内部调度',
  _ => kind,
};

/// Formats the observability global event stream section heading in Chinese.
String formatObservabilityJournalHeading({int? total}) => total != null
    ? '$observabilityJournalTitle（共 $total 条）'
    : observabilityJournalTitle;

/// Formats the effect/outbox queue health counts summary line in Chinese.
String formatQueueCountsSummary({
  required int effectPending,
  required int effectRetrying,
  required int effectDead,
  required int outboxPending,
  required int outboxRetrying,
  required int outboxDead,
}) =>
    '$effectQueueLabel：${queueStateLabel('pending')} $effectPending · '
    '${queueStateLabel('retrying')} $effectRetrying · '
    '${queueStateLabel('dead')} $effectDead   |   '
    '$outboxQueueLabel：${queueStateLabel('pending')} $outboxPending · '
    '${queueStateLabel('retrying')} $outboxRetrying · '
    '${queueStateLabel('dead')} $outboxDead';

/// Normalizes a user-supplied Hub URL by trimming whitespace, stripping
/// trailing slashes, and prepending `http://` when no scheme is provided.
String normalizeHubUrl(String raw) {
  var value = raw.trim();
  if (value.isEmpty) return '';
  if (!RegExp(r'^https?://', caseSensitive: false).hasMatch(value)) {
    value = 'http://$value';
  }
  while (value.endsWith('/')) {
    value = value.substring(0, value.length - 1);
  }
  return value;
}

/// Human-readable Chinese label for Inspector quality feedback codes.
String feedbackLabelText(String code) => switch (code) {
  'correct' => '准确',
  'false_wake' => '误触发',
  'missed_wake' => '漏处理',
  'bad_output' => '结果不满意',
  _ => code,
};

/// Human-readable Chinese label for Decision Log kind codes.
String decisionKindLabel(String kind) => switch (kind) {
  'decided' => '已定论',
  'wont_do' => '明确不做',
  _ => kind,
};

/// Human-readable Chinese label for Hub health item kinds.
String healthKindLabel(String kind) => switch (kind) {
  'hub_paused' => '系统已暂停派发',
  'effect_gave_up' => '外部同步失败',
  'outbox_gave_up' => '消息投递失败',
  'assignment_silent' => '任务执行长时间无响应',
  'assignment_unplaced' => '缺少可用执行器',
  'ticket_needs_person' => '等待人工处理',
  _ => kind,
};

/// Plain-language Chinese explanation for a Hub `degradedReasons` code.
///
/// Never leaks raw snake_case backend identifiers into user-facing copy.
String degradedReasonCopy(String code) => switch (code.trim()) {
  'main_session_not_configured' => '尚未配置主会话模型或凭据',
  'main_session_activation_failed' => '主会话启动或激活失败',
  _ => '主会话状态异常，请检查模型配置与凭据',
};

/// Formats a list of Hub `degradedReasons` codes into deduplicated plain
/// Chinese copy suitable for banners and settings warnings.
String formatDegradedReasons(List<String> reasons) {
  final seen = <String>{};
  final mapped = <String>[];
  for (final reason in reasons) {
    if (reason.trim().isEmpty) continue;
    final copy = degradedReasonCopy(reason);
    if (seen.add(copy)) {
      mapped.add(copy);
    }
  }
  return mapped.join('；');
}

/// Human-readable Chinese label for causal Trace and Journal event kinds.
String traceEventLabel(String kind) => switch (kind) {
  'trigger.received' => '收到请求',
  'trigger.duplicate' => '重复请求',
  'trigger.fanned_out' => '请求已分发',
  'trigger.filtered' => '请求已过滤',
  'intake.deduped' => '请求去重合并',
  'eval.started' => '开始意图评估',
  'eval.decided' => '完成角色分单',
  'eval.failed' => '意图评估失败',
  'eval.dropped' => '请求已忽略',
  'assignment.accepted' => '$executorLabel已接单',
  'assignment.started' => '$executorLabel开始运行',
  'assignment.ended' => '$executorLabel运行结束',
  'assignment.recovered' => '$executorLabel已恢复',
  'assignment.retrying' => '执行失败准备重试',
  'role.dispatched' => '已派发角色',
  'role.unplaced' => '角色缺少可用$executorLabel',
  'role.handoff' => '角色协作交接',
  'role.reported' => '角色汇报结果',
  'review.requested' => '发起审核',
  'review.verdict' => '审核给出结论',
  'ticket.created' => '创建工单',
  'ticket.titled' => '更新工单标题',
  'ticket.phase_changed' => '工单状态变更',
  'ticket.ended' => '工单已结束',
  'ticket.stopped' => '已人工停止',
  'ticket.closed' => '工单已关闭',
  'ticket.archived' => '工单已归档',
  'ticket.auto_archived' => '工单自动归档',
  'ticket.unarchived' => '已取消归档',
  'ticket.reopened' => '工单已重开',
  'ticket.retried' => '工单已重试',
  'ticket.stalled' => '工单执行停滞',
  'ticket.unstalled' => '工单恢复执行',
  'ticket.backlogged' => '工单进入待办',
  'ticket.waiting_deps' => '等待前置依赖',
  'ticket.unblocked' => '前置依赖已解除',
  'ticket.pr_bound' => '已关联 PR',
  'plan.accepted' => '计划已验收',
  'plan.status_changed' => '计划状态变更',
  'plan.updated' => '计划已更新',
  'plan.archived' => '计划已归档',
  'plan.unarchived' => '计划取消归档',
  'plan_session.started' => '$planSessionLabel已启动',
  'plan_session.failed' => '$planSessionLabel启动失败',
  'hook.failed' => '$lifecycleHooksLabel执行失败',
  'hooks.updated' => '$lifecycleHooksLabel已更新',
  'hooks.deleted' => '$lifecycleHooksLabel已删除',
  'outbox.sent' => '$outboxQueueLabel已发送',
  'effect.yielded_to_human' => '$effectQueueLabel转交人工',
  'effect.claims_reclaimed' => '$effectQueueLabel任务已回收',
  'hub.opened' => '服务已启动',
  'hub.paused' => '系统已暂停派发',
  'hub.resumed' => '系统已恢复派发',
  'debug.queried' => '诊断查询',
  'feedback.recorded' => '已记录质量反馈',
  'health.retried' => '已重试健康异常项',
  'health.dismissed' => '已忽略健康提示',
  'cron.triggered_manually' => '手动触发定时任务',
  'cron.updated' => '定时任务已更新',
  'cron.deleted' => '定时任务已删除',
  'memory.consolidated' => '记忆已整理合并',
  'memory.consolidation_failed' => '记忆整理失败',
  'reply.sent' => '已回复用户',
  _ => kind,
};

/// Human-readable Chinese label for `WhyExplanation.outcome`.
String whyOutcomeLabel(String outcome) => switch (outcome.trim()) {
  'dispatched' || 'queued' || 'started' => '已派发执行',
  'replied' || 'fanned_out' => '已跟进处理',
  'handled_direct' => '主会话直接回复',
  'attached' => '已关联到现有工单',
  'dropped' || 'ignored' => '已忽略未建单',
  'filtered' => '已过滤',
  'not_admitted' => '未通过准入校验',
  'stopped' => '已停止',
  'eval_failed' => '分单评估失败',
  'unknown' => '暂无分单记录',
  _ => outcome,
};

/// Human-readable Chinese label for routing/intake outcome reason codes.
String routingReasonLabel(String reason) => switch (reason.trim()) {
  'model_error' => '模型服务异常',
  'eval_failed' => '意图评估失败',
  'no_decision' => '未得出分单决策',
  'timeout' => '响应超时',
  'rate_limited' => '请求过于频繁',
  'aborted' => '已中断',
  'not_allowlisted' => '当前账号暂无执行任务权限',
  'provider_not_allowed' => '模型服务商不符合当前数据安全级别要求',
  'reviewer_model_provider_not_allowed' => '审核角色所用模型服务商不符合当前数据安全级别要求',
  'class_not_satisfied' => '本机执行器不满足所需能力级别',
  'pinned_elsewhere' => '会话已绑定到其他执行器',
  'out_of_scope' => '超出处理范围',
  'self' => '系统自身消息',
  'unhandled' => '暂不支持的事件类型',
  'no_rule' => '未匹配触发规则',
  'not_addressed' => '未提及机器人',
  'awaiting_eval' => '等待意图评估',
  'control_plane' => '主会话直接处理',
  'followup' => '跟进消息',
  _ => reason,
};

/// Human-readable Chinese label for review verdicts (`approve`, `changes`).
String reviewVerdictLabel(String verdict) => switch (verdict.trim()) {
  'approve' => '审核通过',
  'changes' => '需修改',
  _ => verdict,
};

/// Formats a secondary reviewer verdict badge (`角色：审核通过`).
String formatSecondaryReviewVerdict(String role, String verdict) {
  final trimmedRole = role.trim();
  final label = reviewVerdictLabel(verdict);
  if (trimmedRole.isEmpty) return label;
  return '$trimmedRole：$label';
}

/// Human-readable Chinese label for lifecycle hook events.
String hookEventLabel(String event) => switch (event.trim()) {
  'plan.completed' => '计划验收通过',
  'plan.cancelled' => '计划取消',
  _ => event,
};

/// Human-readable Chinese label for external watch modes (`mcp_poll`, `webhook`).
String watchModeLabel(String mode) => switch (mode.trim()) {
  'mcp_poll' => '定时轮询',
  'webhook' => '实时推送',
  _ => mode,
};

/// Human-readable Chinese label for external watch trigger modes (`once`, `continuous` / `recurring`).
String watchTriggerModeLabel(String triggerMode) =>
    switch (triggerMode.trim()) {
      'continuous' || 'recurring' => '持续监听',
      'once' => '单次触发',
      _ => triggerMode,
    };

/// Compact countdown or local clock label for a scheduled wakeup timestamp.
String formatWakeupEtaCompact(int wakeAtMs, {DateTime? now}) {
  if (wakeAtMs <= 0) return '';
  final ref = now ?? DateTime.now();
  final diffMs = wakeAtMs - ref.millisecondsSinceEpoch;
  if (diffMs <= 0) return '即将触发';
  if (diffMs < 60000) return '< 1 分钟';
  if (diffMs < 3600000) return '${(diffMs / 60000).ceil()} 分钟后';
  if (diffMs < 86400000) {
    final totalMins = (diffMs / 60000).ceil();
    final hrs = totalMins ~/ 60;
    final remMins = totalMins % 60;
    return hrs < 6 && remMins > 0 ? '$hrs 小时 $remMins 分后' : '$hrs 小时后';
  }
  final dt = DateTime.fromMillisecondsSinceEpoch(wakeAtMs);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(dt.month)}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}';
}

/// Full schedule string combining compact ETA with local clock time for a wakeup.
String formatWakeupSchedule(int wakeAtMs, {DateTime? now}) {
  if (wakeAtMs <= 0) return '待定';
  final ref = now ?? DateTime.now();
  final dt = DateTime.fromMillisecondsSinceEpoch(wakeAtMs);
  String two(int n) => n.toString().padLeft(2, '0');
  final sameDay =
      dt.year == ref.year && dt.month == ref.month && dt.day == ref.day;
  final clock = sameDay
      ? '${two(dt.hour)}:${two(dt.minute)}'
      : '${two(dt.month)}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}';
  final eta = formatWakeupEtaCompact(wakeAtMs, now: ref);
  if (eta == clock) return '将于 $clock 触发';
  return '$eta（$clock）';
}

/// Human-readable Chinese label for watch and wakeup owner kinds.
String watchOwnerKindLabel(String ownerKind) => switch (ownerKind.trim()) {
  'plan' => '计划',
  'ticket' => '工单',
  'user' => '用户',
  'role' => '角色',
  _ => ownerKind,
};

/// Formats a watch or wakeup owner target (e.g. `计划 12`, `工单 T-1`).
String formatWatchOwnerTarget(String ownerKind, String ownerId) {
  final kindLabel = watchOwnerKindLabel(ownerKind);
  final trimmedId = ownerId.trim();
  if (trimmedId.isEmpty) return kindLabel;
  return '$kindLabel $trimmedId';
}

/// Human-readable Chinese label for memory `sourceKind` values.
String memorySourceKindLabel(String sourceKind) => switch (sourceKind.trim()) {
  'human' => '人工录入',
  'question' => '问答沉淀',
  'agent' => '智能体总结',
  'decision_log' => '历史定论',
  _ => sourceKind,
};

/// Display labels for local executor agent adapters.
const Map<String, String> kExecutorAgentLabels = <String, String>{
  'claude_code': 'Claude Code',
  'codex': 'Codex CLI',
  'pi': 'pi Agent',
};

/// Display labels for executor provider data-safety kinds.
const Map<String, String> kExecutorProviderKindLabels = <String, String>{
  'approved_saas': '受信任云端 SaaS',
  'private': '私有部署',
  'local': '本机模型',
  'any': '任意服务',
};

/// Human-readable display name for local executor agent adapters.
String executorAgentLabel(String agent) =>
    kExecutorAgentLabels[agent.trim()] ?? agent;

/// Human-readable Chinese data-safety label for executor provider kinds.
String executorProviderKindLabel(String providerKind) =>
    kExecutorProviderKindLabels[providerKind.trim()] ?? providerKind;

/// Display labels for Claude Code permission modes.
const Map<String, String> kClaudePermissionModeLabels = <String, String>{
  'default': 'default（默认询问）',
  'acceptEdits': 'acceptEdits（自动允许编辑）',
  'plan': 'plan（仅规划 / 只读）',
  'auto': 'auto（自动模式）',
  'dontAsk': 'dontAsk（拒绝需确认工具）',
  'bypassPermissions': 'bypassPermissions（跳过所有审批）',
};

/// Display labels for Codex sandbox policies.
const Map<String, String> kCodexSandboxPolicyLabels = <String, String>{
  'read-only': 'read-only（只读）',
  'workspace-write': 'workspace-write（仅工作区可写）',
  'danger-full-access': 'danger-full-access（完全访问）',
};

bool isDangerousPermissionMode(String? mode) => mode == 'bypassPermissions';

bool isDangerousSandboxPolicy(String? policy) => policy == 'danger-full-access';

/// Whether the given executor [agent] reports USD cost and enforces `maxCostUsd`.
bool agentSupportsMaxCostUsd(String agent) {
  final normalized = agent.trim();
  return normalized == 'claude_code' || normalized == 'pi';
}

/// Formats a USD budget cap with at least 2 decimal places while preserving
/// significant sub-cent precision (e.g. `5.0 -> 5.00`, `0.001 -> 0.001`).
String formatBudgetUsd(double value) {
  final fixed2 = value.toStringAsFixed(2);
  if (value >= 0.01 && (double.parse(fixed2) - value).abs() < 1e-9) {
    return fixed2;
  }
  final raw = value.toStringAsFixed(6).replaceFirst(RegExp(r'0+$'), '');
  return raw.endsWith('.') ? '${raw}00' : raw;
}

/// Formats millisecond duration concisely in Chinese (`1.2 秒`, `3 分 12 秒`).
String formatDurationHuman(int durationMs) {
  if (durationMs <= 0) return '0 秒';
  if (durationMs < 1000) return '${durationMs}ms';
  final totalSeconds = durationMs / 1000.0;
  if (totalSeconds < 60) {
    final fixed = totalSeconds >= 10
        ? totalSeconds.toStringAsFixed(0)
        : totalSeconds.toStringAsFixed(1);
    return '$fixed 秒';
  }
  final mins = totalSeconds ~/ 60;
  final secs = (totalSeconds % 60).round();
  if (mins < 60) {
    return secs == 0 ? '$mins 分钟' : '$mins 分 $secs 秒';
  }
  final hours = mins ~/ 60;
  final remMins = mins % 60;
  return remMins == 0 ? '$hours 小时' : '$hours 小时 $remMins 分';
}

/// Formats token counts compactly (`850`, `4.5k`, `1.2M`).
String formatTokenCount(int tokens) {
  if (tokens < 1000) return '$tokens';
  if (tokens < 1000000) {
    return '${(tokens / 1000).toStringAsFixed(1)}k';
  }
  return '${(tokens / 1000000).toStringAsFixed(2)}M';
}

/// Formats an epoch millisecond timestamp as local `MM-dd HH:mm` (or `yyyy-MM-dd` if [dateOnly]).
String formatTimestampShort(
  int epochMs, {
  bool dateOnly = false,
  bool includeSeconds = false,
}) {
  if (epochMs <= 0) return '';
  final dt = DateTime.fromMillisecondsSinceEpoch(epochMs);
  String two(int n) => n.toString().padLeft(2, '0');
  if (dateOnly) {
    return '${dt.year}-${two(dt.month)}-${two(dt.day)}';
  }
  final hhmm =
      '${two(dt.month)}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}';
  return includeSeconds ? '$hhmm:${two(dt.second)}' : hhmm;
}

/// Canonical Simplified Chinese labels for the Preview tab and dev server chrome.
const String previewAutoVerifyLabel = '自动验证';
const String previewVerifiedLabel = '已验证';
const String previewVerifyFailedLabel = '验证失败';
const String previewManagedServicesLabel = '托管服务';
const String previewDevServersLabel = '开发服务';
const String previewServerLogsLabel = '服务日志';
const String previewEditLaunchJsonLabel = '编辑 launch.json';
const String previewPanLabel = '横向滚动';

/// Formats the dev server trigger badge with the running server count.
String formatPreviewDevServersCount(int runningCount) =>
    '$previewDevServersLabel ($runningCount)';

/// Formats the preview server log line count badge.
String formatPreviewLogLineCount(int count) => '$count 行';

/// Formats the conversation minimap turn counter in Simplified Chinese.
String formatConversationTurnCounter(int turnNumber, int totalTurns) =>
    '第 $turnNumber / $totalTurns 轮';

/// Formats the source label in an inline question card footer, falling back to
/// [mainSessionLabel] without exposing `@router`.
String formatQuestionSourceLabel({
  String? role,
  String? planSlug,
  String? ticketId,
}) {
  final trimmedRole = role?.trim() ?? '';
  if (trimmedRole.isNotEmpty) return '@$trimmedRole';
  final trimmedPlan = planSlug?.trim() ?? '';
  if (trimmedPlan.isNotEmpty) return '@plan:$trimmedPlan';
  final trimmedTicket = ticketId?.trim() ?? '';
  if (trimmedTicket.isNotEmpty) return '@$trimmedTicket';
  return mainSessionLabel;
}

/// Plain Chinese placeholder hint for the optional preference identifier input
/// on inline question cards.
const String questionPreferenceKeyHint = '可选偏好标识（留空自动归类，如推送策略、验证设备）';

/// Composer routing copy reusing [mainSessionLabel] instead of legacy `总控`.
String composerDefaultOrMainSessionRouteLabel(String fallbackRole) =>
    '默认由 $fallbackRole 或$mainSessionLabel分派';

const String composerAutoMainSessionRouteLabel = '将由$mainSessionLabel自动分派';

/// Composer reply mode toggle copy for spawning a new task from a quoted turn.
const String composerForkReplyLabel = '新建任务';
const String composerForkReplyTooltip = '点击切换为引用发起新任务';

/// Human-readable Simplified Chinese label for GitHub PR merge method values
/// (`squash`, `merge`, `rebase`) while preserving API method tokens.
String prMergeMethodLabel(String method) => switch (method.trim()) {
  'squash' => '压缩合并',
  'merge' => '常规合并',
  'rebase' => '变基合并',
  _ => method,
};
