import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/accessible_popover.dart';
import '../../../../core/widgets/app_tooltip.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/status_indicators.dart';
import '../../state/attention_summary.dart';

void _noopProjectSelect() {}

/// Shared global project scope pill selector mounted in the top shell header.
/// Controls both `PlansStage` and `BoardStage` via `TicketBoardCubit`.
class ProjectScopeSelector extends StatelessWidget {
  final List<ProjectView> projects;
  final String? selectedScope;
  final List<TicketSummary> nonArchivedTickets;
  final AttentionSummary? attentionSummary;
  final int totalNeedsPersonFallback;
  final int hiddenOtherProjectAttention;
  final bool compact;
  final ValueChanged<String?> onSelectScope;
  final VoidCallback onOpenProjectsSettings;

  const ProjectScopeSelector({
    super.key,
    required this.projects,
    required this.selectedScope,
    required this.nonArchivedTickets,
    required this.attentionSummary,
    required this.totalNeedsPersonFallback,
    required this.hiddenOtherProjectAttention,
    this.compact = false,
    required this.onSelectScope,
    required this.onOpenProjectsSettings,
  });

  Widget _itemDetails(
    AppVisualTokens tokens, {
    required int needsPersonCount,
    required int ticketCount,
    Key? needsPersonKey,
  }) {
    if (needsPersonCount <= 0 && ticketCount <= 0) {
      return const SizedBox.shrink();
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (needsPersonCount > 0) ...[
          KeyedSubtree(
            key: needsPersonKey,
            child: StatusDot(
              tone: StatusTone.attention,
              size: 6,
              semanticLabel: '$needsPersonCount 项待你决定',
            ),
          ),
          if (ticketCount > 0) const SizedBox(width: 6),
        ],
        if (ticketCount > 0)
          Text(
            '$ticketCount',
            style: TextStyle(fontSize: 11.5, color: tokens.textTertiary),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final summary = attentionSummary;
    final allNeedsPerson = summary?.totalCount ?? totalNeedsPersonFallback;
    final normalizedScope = selectedScope?.trim();
    final hasScope = normalizedScope != null && normalizedScope.isNotEmpty;
    final scopeLabel = hasScope ? normalizedScope : '全部项目';
    final displayText = hasScope
        ? (compact ? normalizedScope : '项目: $normalizedScope')
        : (compact ? '全部项目' : '项目: 全部');
    final hasHiddenAttention = hasScope && hiddenOtherProjectAttention > 0;
    final tooltipText = hasHiddenAttention
        ? '$scopeLabel · 其他项目有 $hiddenOtherProjectAttention 项待你决定'
        : '项目范围：$scopeLabel';
    final semanticLabel = hasHiddenAttention
        ? '项目范围：$scopeLabel，其他项目有 $hiddenOtherProjectAttention 项待你决定'
        : '项目范围：$scopeLabel';
    final radius = BorderRadius.circular(AppVisualTokens.radiusFull);

    // Combine configured projects with any additional project labels present on
    // non-archived tickets (preserving alphabetical order for ticket-only scopes).
    final knownNames = <String>{for (final p in projects) p.name};
    final extraNames =
        nonArchivedTickets
            .map((t) => t.projectLabel)
            .where((name) => name.isNotEmpty && !knownNames.contains(name))
            .toSet()
            .toList()
          ..sort();
    final effectiveProjects = <ProjectView>[
      ...projects,
      for (final name in extraNames)
        ProjectView(name: name, kind: 'local', path: '', ownerRole: ''),
    ];

    return AccessiblePopoverMenu(
      alignEnd: false,
      popupGap: 6,
      minWidth: 230,
      entriesBuilder: (_) => <SaMenuEntry>[
        SaMenuItem(
          key: const Key('shell.header.projectScope.all'),
          selected: !hasScope,
          icon: Icon(
            LucideIcons.layers,
            size: 14,
            color: !hasScope ? tokens.textPrimary : tokens.textSecondary,
          ),
          label: '全部项目',
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _itemDetails(
                tokens,
                needsPersonCount: allNeedsPerson,
                ticketCount: nonArchivedTickets.length,
              ),
              const SizedBox(width: 6),
              !hasScope
                  ? Icon(LucideIcons.check, size: 14, color: tokens.textPrimary)
                  : const SizedBox(width: 14),
            ],
          ),
          onSelected: () => onSelectScope(null),
        ),
        if (effectiveProjects.isEmpty)
          const SaMenuItem(
            enabled: false,
            label: '暂无已配置项目',
            onSelected: _noopProjectSelect,
          )
        else
          for (final p in effectiveProjects)
            () {
              final projTickets = nonArchivedTickets
                  .where((t) => t.projectLabel == p.name)
                  .toList();
              final projNeedsPerson = summary != null
                  ? summary.countForProject(p.name)
                  : projTickets
                        .where((t) => t.phase.needsPerson && !t.isSnoozed)
                        .length;
              final isGit =
                  p.isGit || (p.gitUrl != null && p.gitUrl!.isNotEmpty);
              final isSelected = normalizedScope == p.name;
              return SaMenuItem(
                key: Key('shell.header.projectScope.${p.name}'),
                selected: isSelected,
                icon: Icon(
                  isGit ? LucideIcons.folderGit2 : LucideIcons.folder,
                  size: 14,
                  color: isSelected ? tokens.textPrimary : tokens.textSecondary,
                ),
                label: p.name,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _itemDetails(
                      tokens,
                      needsPersonCount: projNeedsPerson,
                      ticketCount: projTickets.length,
                      needsPersonKey: Key(
                        'shell.header.projectScope.${p.name}.needsPerson',
                      ),
                    ),
                    const SizedBox(width: 6),
                    isSelected
                        ? Icon(
                            LucideIcons.check,
                            size: 14,
                            color: tokens.textPrimary,
                          )
                        : const SizedBox(width: 14),
                  ],
                ),
                onSelected: () => onSelectScope(p.name),
              );
            }(),
        const SaMenuDivider(),
        SaMenuItem(
          key: const Key('shell.header.projectScope.manageProjects'),
          icon: Icon(LucideIcons.plus, size: 14, color: tokens.textSecondary),
          label: '管理 / 新建项目',
          onSelected: onOpenProjectsSettings,
        ),
      ],
      triggerBuilder: (ctx, expanded, triggerFocusNode, toggle) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AppTooltip(
            message: tooltipText,
            child: FocusableInteractiveControl(
              key: const Key('shell.header.projectScopeSelector'),
              focusNode: triggerFocusNode,
              expanded: expanded,
              onTap: toggle,
              semanticLabel: semanticLabel,
              borderRadius: radius,
              builder: (context, hovered, focused) => AnimatedContainer(
                duration: FocusableInteractiveControl.transitionDuration(
                  context,
                ),
                constraints: BoxConstraints(
                  minHeight: 30,
                  maxWidth: compact ? 132 : 210,
                ),
                padding: EdgeInsets.fromLTRB(10, 4, hasScope ? 4 : 8, 4),
                decoration: BoxDecoration(
                  color: hovered ? tokens.hover : tokens.softCard,
                  borderRadius: radius,
                  border: Border.all(
                    color: hovered ? tokens.borderFocus : tokens.borderSubtle,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: hasScope
                            ? tokens.textPrimary
                            : tokens.textTertiary,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        displayText,
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: tokens.textPrimary,
                        ),
                      ),
                    ),
                    if (hasHiddenAttention) ...[
                      const SizedBox(width: 5),
                      const KeyedSubtree(
                        key: Key(
                          'shell.header.projectScope.hiddenAttentionDot',
                        ),
                        child: StatusDot(tone: StatusTone.attention, size: 6.5),
                      ),
                    ],
                    if (hasScope) ...[
                      const SizedBox(width: 2),
                      _ScopeClearButton(
                        key: const Key('shell.header.projectScope.clear'),
                        onTap: () => onSelectScope(null),
                      ),
                    ] else ...[
                      const SizedBox(width: 4),
                      Icon(
                        LucideIcons.chevronDown,
                        size: 13,
                        color: tokens.textTertiary,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ScopeClearButton extends StatelessWidget {
  final VoidCallback onTap;

  const _ScopeClearButton({super.key, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final radius = BorderRadius.circular(AppVisualTokens.radiusFull);
    return AppTooltip(
      message: '切换回全部项目',
      child: FocusableInteractiveControl(
        onTap: onTap,
        semanticLabel: '切换回全部项目',
        borderRadius: radius,
        builder: (context, hovered, focused) => MinTargetBox(
          child: SaAnimatedSurface(
            baseColor: tokens.softCard,
            color: hovered ? tokens.active : null,
            borderWidth: 0,
            borderRadius: radius,
            width: AppVisualTokens.minTargetSize,
            height: AppVisualTokens.minTargetSize,
            alignment: Alignment.center,
            child: Icon(
              LucideIcons.x,
              size: 12,
              color: hovered ? tokens.textPrimary : tokens.textTertiary,
            ),
          ),
        ),
      ),
    );
  }
}
