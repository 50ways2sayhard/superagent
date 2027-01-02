import 'package:flutter/foundation.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/ui_labels.dart';
import '../../../../core/widgets/accessible_popover.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../governance/ui/shared/thinking_level_options.dart';
import 'composer_routing_bar.dart';

/// Unified per-session permission modes surfaced in the desktop composer.
enum SessionPermissionOption {
  profileDefault,
  plan,
  defaultMode,
  acceptEdits,
  auto,
  fullAccess,
}

/// Wire payload resolved from the active composer permission + effort controls.
class SessionOverridePayload {
  final String? permissionMode;
  final String? sandboxPolicy;
  final String? effort;
  final bool clearPermissionMode;
  final bool clearSandboxPolicy;
  final bool clearEffort;

  const SessionOverridePayload({
    this.permissionMode,
    this.sandboxPolicy,
    this.effort,
    this.clearPermissionMode = false,
    this.clearSandboxPolicy = false,
    this.clearEffort = false,
  });

  static const SessionOverridePayload empty = SessionOverridePayload();
}

/// Descriptor for a single permission option row in the composer popover.
class SessionPermissionChoice {
  final SessionPermissionOption option;
  final String label;
  final String pillLabel;
  final String subtitle;
  final bool locked;
  final String? lockedReason;

  const SessionPermissionChoice({
    required this.option,
    required this.label,
    required this.pillLabel,
    required this.subtitle,
    this.locked = false,
    this.lockedReason,
  });
}

/// Resolved runtime, permission choices, and effort choices for the composer.
class ResolvedSessionControls {
  final String? primaryAgent;
  final bool isReadOnlyTicket;
  final List<SessionPermissionChoice> permissionChoices;
  final List<String> allowedEfforts;

  const ResolvedSessionControls({
    required this.primaryAgent,
    required this.isReadOnlyTicket,
    required this.permissionChoices,
    required this.allowedEfforts,
  });

  List<SessionPermissionOption> get unlockedPermissionOptions => [
    for (final c in permissionChoices)
      if (!c.locked) c.option,
  ];
}

int _claudePermissionRank(String mode) {
  switch (mode) {
    case 'plan':
      return 0;
    case 'default':
      return 1;
    case 'acceptEdits':
      return 2;
    case 'dontAsk':
    case 'auto':
      return 3;
    case 'bypassPermissions':
      return 4;
    default:
      return 1;
  }
}

int _codexSandboxRank(String policy) {
  switch (policy) {
    case 'read-only':
      return 0;
    case 'workspace-write':
      return 1;
    case 'danger-full-access':
      return 2;
    default:
      return 1;
  }
}

String? _extractClaudePermissionCeiling(FleetProfileView profile) {
  final direct = profile.permissionMode?.trim();
  if (direct != null && direct.isNotEmpty) return direct;
  final args = profile.args;
  for (var i = 0; i < args.length; i++) {
    final token = args[i];
    if (token == '--permission-mode' && i + 1 < args.length) {
      return args[i + 1].trim();
    }
    if (token.startsWith('--permission-mode=')) {
      return token.substring('--permission-mode='.length).trim();
    }
  }
  return null;
}

String? _extractCodexSandboxCeiling(FleetProfileView profile) {
  final direct = profile.sandboxPolicy?.trim();
  if (direct != null && direct.isNotEmpty) return direct;
  final args = profile.args;
  for (var i = 0; i < args.length; i++) {
    final token = args[i];
    if ((token == '-s' || token == '--sandbox') && i + 1 < args.length) {
      return args[i + 1].trim();
    }
    if (token.startsWith('--sandbox=')) {
      return token.substring('--sandbox='.length).trim();
    }
    if (token.startsWith('-s=')) {
      return token.substring('-s='.length).trim();
    }
  }
  return null;
}

String? _claudeWireForOption(SessionPermissionOption option) {
  switch (option) {
    case SessionPermissionOption.profileDefault:
      return null;
    case SessionPermissionOption.plan:
      return 'plan';
    case SessionPermissionOption.defaultMode:
      return 'default';
    case SessionPermissionOption.acceptEdits:
      return 'acceptEdits';
    case SessionPermissionOption.auto:
      return 'auto';
    case SessionPermissionOption.fullAccess:
      return 'bypassPermissions';
  }
}

String? _codexWireForOption(SessionPermissionOption option) {
  switch (option) {
    case SessionPermissionOption.profileDefault:
    case SessionPermissionOption.defaultMode:
      return null;
    case SessionPermissionOption.plan:
      return 'read-only';
    case SessionPermissionOption.acceptEdits:
    case SessionPermissionOption.auto:
      return 'workspace-write';
    case SessionPermissionOption.fullAccess:
      return 'danger-full-access';
  }
}

/// Maps wire permission fields from a [TicketSummary] back to the unified
/// [SessionPermissionOption].
SessionPermissionOption permissionOptionFromTicket(TicketSummary? ticket) {
  if (ticket == null) return SessionPermissionOption.profileDefault;
  final pm = ticket.permissionMode?.trim();
  if (pm != null && pm.isNotEmpty) {
    switch (pm) {
      case 'plan':
        return SessionPermissionOption.plan;
      case 'default':
        return SessionPermissionOption.defaultMode;
      case 'acceptEdits':
        return SessionPermissionOption.acceptEdits;
      case 'auto':
      case 'dontAsk':
        return SessionPermissionOption.auto;
      case 'bypassPermissions':
        return SessionPermissionOption.fullAccess;
      default:
        return SessionPermissionOption.profileDefault;
    }
  }
  final sp = ticket.sandboxPolicy?.trim();
  if (sp != null && sp.isNotEmpty) {
    switch (sp) {
      case 'read-only':
        return SessionPermissionOption.plan;
      case 'workspace-write':
        return SessionPermissionOption.acceptEdits;
      case 'danger-full-access':
        return SessionPermissionOption.fullAccess;
      default:
        return SessionPermissionOption.profileDefault;
    }
  }
  return SessionPermissionOption.profileDefault;
}

/// Short Chinese label for displaying an active permission mode pill or badge.
String sessionPermissionPillLabel(SessionPermissionOption option) {
  switch (option) {
    case SessionPermissionOption.profileDefault:
      return '默认权限';
    case SessionPermissionOption.plan:
      return '只读规划';
    case SessionPermissionOption.defaultMode:
      return '标准权限';
    case SessionPermissionOption.acceptEdits:
      return '自动编辑';
    case SessionPermissionOption.auto:
      return '自主执行';
    case SessionPermissionOption.fullAccess:
      return '完全访问';
  }
}

/// Short Chinese label for displaying an active effort pill or badge.
String sessionEffortPillLabel(String? effort) {
  final normalized = effort?.trim().toLowerCase() ?? '';
  switch (normalized) {
    case '':
      return '推理强度';
    case 'off':
      return '关闭推理';
    case 'minimal':
      return '极简';
    case 'low':
      return '低';
    case 'medium':
      return '中';
    case 'high':
      return '高';
    case 'xhigh':
      return '极高';
    case 'max':
      return '最大';
    default:
      return normalized;
  }
}

/// Resolves candidate profiles, ceilings, and available choices for the
/// composer permission and reasoning effort controls.
ResolvedSessionControls resolveSessionControls({
  required List<FleetProfileView> profiles,
  required List<RoleView> roles,
  required List<ProjectView> projects,
  String? defaultRole,
  String? activeProjectScope,
  required String draftText,
  TicketSummary? openTicket,
  ModelCatalogView? modelCatalog,
  bool isAdmin = false,
}) {
  final prediction = predictComposerResponder(
    isTicketMode: openTicket != null,
    openTicket: openTicket,
    draftText: draftText,
    roles: roles,
    projects: projects,
    defaultRole: defaultRole,
    activeProjectScope: activeProjectScope,
  );
  final resolvedRoleName = openTicket?.role ?? prediction.roleName;
  final resolvedRole = resolvedRoleName != null
      ? roles.where((r) => r.name == resolvedRoleName).firstOrNull
      : null;

  var candidates = <FleetProfileView>[];
  final workerProfile = openTicket?.worker?.profile.trim();
  if (workerProfile != null && workerProfile.isNotEmpty) {
    candidates = profiles.where((p) => p.id == workerProfile).toList();
  }
  if (candidates.isEmpty &&
      resolvedRole != null &&
      resolvedRole.workers.isNotEmpty) {
    candidates = profiles
        .where((p) => resolvedRole.workers.contains(p.id))
        .toList();
  }
  if (candidates.isEmpty) {
    candidates = List<FleetProfileView>.from(profiles);
  }

  final primaryAgent = openTicket?.worker?.agent.trim().isNotEmpty == true
      ? openTicket!.worker!.agent.trim()
      : (candidates.isNotEmpty ? candidates.first.agent : null);

  final trimmedDraft = draftText.trimLeft();
  final isPlanDraft =
      trimmedDraft == '/plan' || trimmedDraft.startsWith('/plan ');
  final isReadOnlyTicket =
      isPlanDraft || (resolvedRoleName?.trim() == 'reviewer');

  final claudeCandidates = candidates
      .where((p) => p.agent == 'claude_code')
      .toList();
  final codexCandidates = candidates.where((p) => p.agent == 'codex').toList();

  bool isClaudeAllowed(String wire) {
    if (claudeCandidates.isEmpty) return true;
    final reqRank = _claudePermissionRank(wire);
    return claudeCandidates.any((p) {
      final ceiling = _extractClaudePermissionCeiling(p);
      final effectiveCeiling = (ceiling == null || ceiling.isEmpty)
          ? 'default'
          : ceiling;
      return reqRank <= _claudePermissionRank(effectiveCeiling);
    });
  }

  bool isCodexAllowed(String wire) {
    if (codexCandidates.isEmpty) return true;
    final reqRank = _codexSandboxRank(wire);
    return codexCandidates.any((p) {
      final ceiling = _extractCodexSandboxCeiling(p);
      final effectiveCeiling = (ceiling == null || ceiling.isEmpty)
          ? 'workspace-write'
          : ceiling;
      return reqRank <= _codexSandboxRank(effectiveCeiling);
    });
  }

  final ceilingReason = '受$executorLabel配置上限限制';
  const readOnlyReason = '只读或评审会话不支持写入权限';
  const adminOnlyReason = '仅管理员可启用完全访问';

  SessionPermissionChoice buildChoice(
    SessionPermissionOption option, {
    required String label,
    required String subtitle,
  }) {
    var locked = false;
    String? lockedReason;
    if (option != SessionPermissionOption.profileDefault &&
        option != SessionPermissionOption.plan) {
      if (isReadOnlyTicket) {
        locked = true;
        lockedReason = readOnlyReason;
      } else if (option == SessionPermissionOption.fullAccess && !isAdmin) {
        locked = true;
        lockedReason = adminOnlyReason;
      } else if (primaryAgent == 'codex' ||
          (claudeCandidates.isEmpty && codexCandidates.isNotEmpty)) {
        final wire = _codexWireForOption(option);
        if (wire != null && !isCodexAllowed(wire)) {
          locked = true;
          lockedReason = ceilingReason;
        }
      } else if (claudeCandidates.isNotEmpty) {
        final wire = _claudeWireForOption(option);
        if (wire != null && !isClaudeAllowed(wire)) {
          locked = true;
          lockedReason = ceilingReason;
        }
      }
    }
    return SessionPermissionChoice(
      option: option,
      label: label,
      pillLabel: sessionPermissionPillLabel(option),
      subtitle: subtitle,
      locked: locked,
      lockedReason: lockedReason,
    );
  }

  final choices = <SessionPermissionChoice>[
    buildChoice(
      SessionPermissionOption.profileDefault,
      label: '默认权限',
      subtitle: '遵循当前$executorLabel配置默认值',
    ),
    buildChoice(
      SessionPermissionOption.plan,
      label: '只读规划 (Plan)',
      subtitle: '仅读取与分析，禁止修改文件',
    ),
  ];

  if (primaryAgent == 'pi') {
    // Pi only distinguishes profile default vs read-only (--exclude-tools edit,write).
  } else if (primaryAgent == 'codex') {
    choices.addAll([
      buildChoice(
        SessionPermissionOption.acceptEdits,
        label: '工作区写入',
        subtitle: '允许在当前工作区内编辑与执行',
      ),
      buildChoice(
        SessionPermissionOption.fullAccess,
        label: '完全访问',
        subtitle: '放开沙箱限制（高风险）',
      ),
    ]);
  } else {
    choices.addAll([
      buildChoice(
        SessionPermissionOption.defaultMode,
        label: '标准权限 (Default)',
        subtitle: '常规模式，执行敏感操作前确认',
      ),
      buildChoice(
        SessionPermissionOption.acceptEdits,
        label: '自动编辑',
        subtitle: '自动批准文件修改，命令仍受保护',
      ),
      buildChoice(
        SessionPermissionOption.auto,
        label: '自主执行 (Auto)',
        subtitle: '在工作区内自动完成编辑与验证',
      ),
      buildChoice(
        SessionPermissionOption.fullAccess,
        label: '完全访问',
        subtitle: '跳过权限与沙箱限制（高风险）',
      ),
    ]);
  }

  List<String> resolveAllowedEfforts() {
    if (modelCatalog != null) {
      final declared = <String>{};
      var foundMetadata = false;
      for (final p in candidates) {
        final levels = modelCatalog.effortLevelsFor(
          p.piProvider ?? p.providerName,
          p.model,
        );
        if (levels != null && levels.isNotEmpty) {
          foundMetadata = true;
          declared.addAll(levels);
        }
      }
      if (!foundMetadata && resolvedRole != null) {
        final levels = modelCatalog.effortLevelsFor(
          resolvedRole.providerName,
          resolvedRole.modelId,
        );
        if (levels != null && levels.isNotEmpty) {
          foundMetadata = true;
          declared.addAll(levels);
        }
      }
      if (foundMetadata) {
        return kAllThinkingLevels
            .where((level) => declared.contains(level))
            .toList();
      }
    }
    return kAllThinkingLevels;
  }

  final allowedEfforts = resolveAllowedEfforts();

  return ResolvedSessionControls(
    primaryAgent: primaryAgent,
    isReadOnlyTicket: isReadOnlyTicket,
    permissionChoices: choices,
    allowedEfforts: allowedEfforts,
  );
}

/// Converts the composer's selected permission + effort overrides into wire
/// fields for `instruct` / `reply` / `reopen`.
SessionOverridePayload resolveSessionOverridePayload({
  required SessionPermissionOption selectedPermission,
  required String? selectedEffort,
  required ResolvedSessionControls resolved,
  TicketSummary? openTicket,
  bool permissionTouched = true,
  bool effortTouched = true,
}) {
  final effectiveChoice = resolved.permissionChoices
      .where((c) => c.option == selectedPermission && !c.locked)
      .firstOrNull;
  final effectivePermission =
      effectiveChoice?.option ?? SessionPermissionOption.profileDefault;

  String? permissionMode;
  String? sandboxPolicy;
  var clearPermissionMode = false;
  var clearSandboxPolicy = false;

  if (openTicket == null || permissionTouched) {
    if (effectivePermission == SessionPermissionOption.profileDefault) {
      if (openTicket != null && permissionTouched) {
        if (openTicket.permissionMode != null) clearPermissionMode = true;
        if (openTicket.sandboxPolicy != null) clearSandboxPolicy = true;
      }
    } else if (resolved.primaryAgent == 'codex') {
      sandboxPolicy = _codexWireForOption(effectivePermission);
      if (openTicket?.permissionMode != null) clearPermissionMode = true;
    } else {
      permissionMode = _claudeWireForOption(effectivePermission);
      if (openTicket?.sandboxPolicy != null) clearSandboxPolicy = true;
    }
  }

  String? validEffort;
  var clearEffort = false;
  if (openTicket == null || effortTouched) {
    final trimmedEffort = selectedEffort?.trim();
    validEffort =
        (trimmedEffort != null &&
            trimmedEffort.isNotEmpty &&
            resolved.allowedEfforts.contains(trimmedEffort))
        ? trimmedEffort
        : null;
    clearEffort =
        openTicket != null &&
        effortTouched &&
        validEffort == null &&
        openTicket.effort != null;
  }

  return SessionOverridePayload(
    permissionMode: permissionMode,
    sandboxPolicy: sandboxPolicy,
    effort: validEffort,
    clearPermissionMode: clearPermissionMode,
    clearSandboxPolicy: clearSandboxPolicy,
    clearEffort: clearEffort,
  );
}

/// Cycles to the next unlocked [SessionPermissionOption].
SessionPermissionOption cycleSessionPermissionOption(
  SessionPermissionOption current,
  ResolvedSessionControls resolved,
) {
  final unlocked = resolved.unlockedPermissionOptions;
  if (unlocked.isEmpty) return SessionPermissionOption.profileDefault;
  final idx = unlocked.indexOf(current);
  if (idx < 0) return unlocked.first;
  return unlocked[(idx + 1) % unlocked.length];
}

/// Cycles to the next reasoning effort level (`null` -> levels -> `null`).
String? cycleSessionEffort(String? current, ResolvedSessionControls resolved) {
  final cycle = <String?>[null, ...resolved.allowedEfforts];
  final idx = cycle.indexOf(current);
  if (idx < 0) return cycle.length > 1 ? cycle[1] : null;
  return cycle[(idx + 1) % cycle.length];
}

String _shortcutHint(String letter) {
  final isMac = defaultTargetPlatform == TargetPlatform.macOS;
  return isMac ? '⌘⇧$letter' : 'Ctrl+Shift+$letter';
}

IconData _iconForPermissionOption(SessionPermissionOption option) {
  switch (option) {
    case SessionPermissionOption.profileDefault:
    case SessionPermissionOption.defaultMode:
      return LucideIcons.shield;
    case SessionPermissionOption.plan:
      return LucideIcons.eye;
    case SessionPermissionOption.acceptEdits:
      return LucideIcons.shieldCheck;
    case SessionPermissionOption.auto:
      return LucideIcons.bot;
    case SessionPermissionOption.fullAccess:
      return LucideIcons.shieldAlert;
  }
}

/// Compact permission mode + reasoning effort selector pills in the composer
/// bottom toolbar, backed by anchored [SaPopover] menus.
class ComposerSessionControls extends StatelessWidget {
  final ResolvedSessionControls resolved;
  final SessionPermissionOption selectedPermission;
  final String? selectedEffort;
  final bool disabled;
  final ValueChanged<SessionPermissionOption> onSelectPermission;
  final ValueChanged<String?> onSelectEffort;
  final VoidCallback? onOverlayOpened;

  const ComposerSessionControls({
    super.key,
    required this.resolved,
    required this.selectedPermission,
    required this.selectedEffort,
    this.disabled = false,
    required this.onSelectPermission,
    required this.onSelectEffort,
    this.onOverlayOpened,
  });

  @override
  Widget build(BuildContext context) {
    final activePermission =
        resolved.permissionChoices.any(
          (c) => c.option == selectedPermission && !c.locked,
        )
        ? selectedPermission
        : SessionPermissionOption.profileDefault;
    final activeEffort =
        (selectedEffort != null &&
            resolved.allowedEfforts.contains(selectedEffort))
        ? selectedEffort
        : null;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _PermissionModeSelector(
          resolved: resolved,
          selected: activePermission,
          disabled: disabled,
          onSelected: onSelectPermission,
          onOverlayOpened: onOverlayOpened,
        ),
        const SizedBox(width: 4),
        _EffortSelector(
          allowedEfforts: resolved.allowedEfforts,
          selected: activeEffort,
          disabled: disabled,
          onSelected: onSelectEffort,
          onOverlayOpened: onOverlayOpened,
        ),
      ],
    );
  }
}

class _PermissionModeSelector extends StatelessWidget {
  final ResolvedSessionControls resolved;
  final SessionPermissionOption selected;
  final bool disabled;
  final ValueChanged<SessionPermissionOption> onSelected;
  final VoidCallback? onOverlayOpened;

  const _PermissionModeSelector({
    required this.resolved,
    required this.selected,
    required this.disabled,
    required this.onSelected,
    this.onOverlayOpened,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final isOverride = selected != SessionPermissionOption.profileDefault;
    final isFullAccess = selected == SessionPermissionOption.fullAccess;
    final activeSurface = isFullAccess
        ? tokens.statusWarningSurface
        : tokens.statusInfoSurface;
    final activeBorder = isFullAccess
        ? tokens.statusWarningBorder
        : tokens.statusInfoBorder;
    final activeFg = isFullAccess ? tokens.statusWarning : tokens.statusInfo;
    final pillLabel = sessionPermissionPillLabel(selected);
    final shortcut = _shortcutHint('M');

    return AccessiblePopover(
      alignEnd: false,
      popupGap: 8,
      minWidth: 248,
      maxWidth: 280,
      padding: const EdgeInsets.all(6),
      triggerBuilder: (context, isOpen, triggerFocusNode, toggle) {
        return FocusableInteractiveControl(
          key: const Key('shell.composer.permissionTrigger'),
          focusNode: triggerFocusNode,
          expanded: isOpen,
          semanticLabel: '权限模式：$pillLabel（$shortcut）',
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusFull),
          onTap: disabled
              ? null
              : () {
                  if (!isOpen) onOverlayOpened?.call();
                  toggle();
                },
          builder: (context, hovered, focused) {
            final bg = isOverride ? activeSurface : tokens.hover;
            final fg = disabled
                ? tokens.textTertiary
                : (isOverride ? activeFg : tokens.textSecondary);
            return Container(
              constraints: const BoxConstraints(minHeight: 28),
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              decoration: BoxDecoration(
                color: isOverride || hovered || isOpen ? bg : null,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusFull),
                border: isOverride
                    ? Border.all(color: activeBorder)
                    : Border.all(color: tokens.hairline),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(_iconForPermissionOption(selected), size: 13, color: fg),
                  const SizedBox(width: 5),
                  Text(
                    pillLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.0,
                      fontWeight: isOverride
                          ? FontWeight.w500
                          : FontWeight.w400,
                      color: fg,
                    ),
                  ),
                  const SizedBox(width: 3),
                  Icon(LucideIcons.chevronDown, size: 12, color: fg),
                ],
              ),
            );
          },
        );
      },
      contentBuilder: (context, close) {
        return Column(
          key: const Key('shell.composer.permissionPopover'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 6),
              child: Row(
                children: [
                  Text(
                    '权限模式',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: tokens.textSecondary,
                    ),
                  ),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.hover,
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusXs,
                      ),
                    ),
                    child: Text(
                      shortcut,
                      style: TextStyle(
                        fontSize: 10,
                        color: tokens.textTertiary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Container(height: 1, color: tokens.hairline),
            const SizedBox(height: 4),
            for (final choice in resolved.permissionChoices)
              _PermissionOptionRow(
                choice: choice,
                selected: choice.option == selected,
                onTap: choice.locked
                    ? null
                    : () {
                        onSelected(choice.option);
                        close();
                      },
              ),
          ],
        );
      },
    );
  }
}

class _PermissionOptionRow extends StatelessWidget {
  final SessionPermissionChoice choice;
  final bool selected;
  final VoidCallback? onTap;

  const _PermissionOptionRow({
    required this.choice,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final rowKey = Key('shell.composer.permissionOption.${choice.option.name}');

    if (choice.locked) {
      return Semantics(
        key: rowKey,
        label: '${choice.label}（已锁定：${choice.lockedReason ?? ''}）',
        enabled: false,
        child: Container(
          constraints: const BoxConstraints(minHeight: 36),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(
                  LucideIcons.lock,
                  size: 13,
                  color: tokens.textTertiary,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      choice.label,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: tokens.textTertiary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      choice.lockedReason ?? choice.subtitle,
                      style: TextStyle(
                        fontSize: 11,
                        color: tokens.textTertiary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    return FocusableInteractiveControl(
      key: rowKey,
      semanticLabel: choice.label,
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
      onTap: onTap,
      builder: (context, hovered, focused) {
        return Container(
          constraints: const BoxConstraints(minHeight: 36),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: BoxDecoration(
            color: selected
                ? tokens.statusInfoSurface
                : (hovered ? tokens.hover : null),
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(
                  _iconForPermissionOption(choice.option),
                  size: 13,
                  color: selected ? tokens.statusInfo : tokens.textSecondary,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      choice.label,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                        color: selected
                            ? tokens.statusInfo
                            : tokens.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      choice.subtitle,
                      style: TextStyle(
                        fontSize: 11,
                        color: tokens.textTertiary,
                      ),
                    ),
                  ],
                ),
              ),
              if (selected)
                Padding(
                  padding: const EdgeInsets.only(left: 6, top: 1),
                  child: Icon(
                    LucideIcons.check,
                    size: 14,
                    color: tokens.statusInfo,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _EffortSelector extends StatelessWidget {
  final List<String> allowedEfforts;
  final String? selected;
  final bool disabled;
  final ValueChanged<String?> onSelected;
  final VoidCallback? onOverlayOpened;

  const _EffortSelector({
    required this.allowedEfforts,
    required this.selected,
    required this.disabled,
    required this.onSelected,
    this.onOverlayOpened,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final isOverride = selected != null && selected!.isNotEmpty;
    final pillLabel = sessionEffortPillLabel(selected);
    final shortcut = _shortcutHint('E');

    return AccessiblePopover(
      alignEnd: false,
      popupGap: 8,
      minWidth: 204,
      maxWidth: 240,
      padding: const EdgeInsets.all(6),
      triggerBuilder: (context, isOpen, triggerFocusNode, toggle) {
        return FocusableInteractiveControl(
          key: const Key('shell.composer.effortTrigger'),
          focusNode: triggerFocusNode,
          expanded: isOpen,
          semanticLabel: '推理强度：$pillLabel（$shortcut）',
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusFull),
          onTap: disabled
              ? null
              : () {
                  if (!isOpen) onOverlayOpened?.call();
                  toggle();
                },
          builder: (context, hovered, focused) {
            final fg = disabled
                ? tokens.textTertiary
                : (isOverride ? tokens.statusInfo : tokens.textSecondary);
            return Container(
              constraints: const BoxConstraints(minHeight: 28),
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              decoration: BoxDecoration(
                color: isOverride
                    ? tokens.statusInfoSurface
                    : (hovered || isOpen ? tokens.hover : null),
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusFull),
                border: isOverride
                    ? Border.all(color: tokens.statusInfoBorder)
                    : Border.all(color: tokens.hairline),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(LucideIcons.zap, size: 13, color: fg),
                  const SizedBox(width: 4),
                  Text(
                    pillLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.0,
                      fontWeight: isOverride
                          ? FontWeight.w500
                          : FontWeight.w400,
                      color: fg,
                    ),
                  ),
                  const SizedBox(width: 3),
                  Icon(LucideIcons.chevronDown, size: 12, color: fg),
                ],
              ),
            );
          },
        );
      },
      contentBuilder: (context, close) {
        return Column(
          key: const Key('shell.composer.effortPopover'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 6),
              child: Row(
                children: [
                  Text(
                    '推理强度',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: tokens.textSecondary,
                    ),
                  ),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.hover,
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusXs,
                      ),
                    ),
                    child: Text(
                      shortcut,
                      style: TextStyle(
                        fontSize: 10,
                        color: tokens.textTertiary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Container(height: 1, color: tokens.hairline),
            const SizedBox(height: 4),
            _EffortOptionRow(
              rowKey: const Key('shell.composer.effortOption.default'),
              label: '默认（遵循配置）',
              selected: !isOverride,
              onTap: () {
                onSelected(null);
                close();
              },
            ),
            for (final level in allowedEfforts)
              _EffortOptionRow(
                rowKey: Key('shell.composer.effortOption.$level'),
                label: thinkingLevelLabel(level),
                selected: selected == level,
                onTap: () {
                  onSelected(level);
                  close();
                },
              ),
          ],
        );
      },
    );
  }
}

class _EffortOptionRow extends StatelessWidget {
  final Key rowKey;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _EffortOptionRow({
    required this.rowKey,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return FocusableInteractiveControl(
      key: rowKey,
      semanticLabel: label,
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
      onTap: onTap,
      builder: (context, hovered, focused) {
        return Container(
          constraints: const BoxConstraints(minHeight: 30),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          decoration: BoxDecoration(
            color: selected
                ? tokens.statusInfoSurface
                : (hovered ? tokens.hover : null),
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: selected ? tokens.statusInfo : tokens.textPrimary,
                  ),
                ),
              ),
              if (selected)
                Icon(LucideIcons.check, size: 14, color: tokens.statusInfo),
            ],
          ),
        );
      },
    );
  }
}

/// Compact read-only badges displayed in the ticket detail header whenever
/// non-default permission mode or reasoning effort overrides are active.
class TicketSessionOverrideBadges extends StatelessWidget {
  final TicketSummary ticket;

  const TicketSessionOverrideBadges({super.key, required this.ticket});

  @override
  Widget build(BuildContext context) {
    final permOption = permissionOptionFromTicket(ticket);
    final hasPerm = permOption != SessionPermissionOption.profileDefault;
    final effort = ticket.effort?.trim();
    final hasEffort = effort != null && effort.isNotEmpty;
    if (!hasPerm && !hasEffort) return const SizedBox.shrink();

    final tokens = context.visualTokens;
    final isFullAccess = permOption == SessionPermissionOption.fullAccess;
    final permBg = isFullAccess
        ? tokens.statusWarningSurface
        : tokens.statusInfoSurface;
    final permBorder = isFullAccess
        ? tokens.statusWarningBorder
        : tokens.statusInfoBorder;
    final permFg = isFullAccess ? tokens.statusWarning : tokens.statusInfo;
    return Row(
      key: const Key('shell.rightPanel.sessionOverrideBadges'),
      mainAxisSize: MainAxisSize.min,
      children: [
        if (hasPerm)
          Container(
            key: const Key('shell.rightPanel.permissionBadge'),
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: permBg,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusFull),
              border: Border.all(color: permBorder),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  _iconForPermissionOption(permOption),
                  size: 11,
                  color: permFg,
                ),
                const SizedBox(width: 4),
                Text(
                  sessionPermissionPillLabel(permOption),
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: permFg,
                  ),
                ),
              ],
            ),
          ),
        if (hasPerm && hasEffort) const SizedBox(width: 4),
        if (hasEffort)
          Container(
            key: const Key('shell.rightPanel.effortBadge'),
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: tokens.statusInfoSurface,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusFull),
              border: Border.all(color: tokens.statusInfoBorder),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(LucideIcons.zap, size: 11, color: tokens.statusInfo),
                const SizedBox(width: 3),
                Text(
                  sessionEffortPillLabel(effort),
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: tokens.statusInfo,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
