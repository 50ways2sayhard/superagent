import 'package:flutter/widgets.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/platform/deep_link_parser.dart';
import '../../../../core/platform/system_fonts.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/app_dialog.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/form_error_banner.dart';
import '../../../../core/widgets/layout_primitives.dart';

/// User-confirmed payload returned when the user clicks "创建任务" inside
/// [showDeepLinkLaunchDialog].
class DeepLinkLaunchConfirmation {
  final String prompt;
  final String? projectScope;
  final String? branch;
  final String? issue;

  const DeepLinkLaunchConfirmation({
    required this.prompt,
    this.projectScope,
    this.branch,
    this.issue,
  });
}

/// Presents the confirmation-guarded modal for an external `superagent://new`
/// deep link. Returns `null` if cancelled or dismissed, and never starts a
/// task automatically.
Future<DeepLinkLaunchConfirmation?> showDeepLinkLaunchDialog(
  BuildContext context, {
  required NewTaskDeepLink link,
  required List<ProjectView> registeredProjects,
  ProjectView? matchedProject,
}) {
  return showAppDialog<DeepLinkLaunchConfirmation>(
    context: context,
    barrierDismissible: true,
    builder: (dialogContext) => SaDialog.custom(
      constraints: responsiveDialogConstraints(
        dialogContext,
        minWidth: 340,
        maxWidth: 520,
        maxHeight: 620,
      ),
      child: _DeepLinkLaunchDialogBody(
        link: link,
        registeredProjects: registeredProjects,
        matchedProject: matchedProject,
      ),
    ),
  );
}

class _DeepLinkLaunchDialogBody extends StatefulWidget {
  final NewTaskDeepLink link;
  final List<ProjectView> registeredProjects;
  final ProjectView? matchedProject;

  const _DeepLinkLaunchDialogBody({
    required this.link,
    required this.registeredProjects,
    this.matchedProject,
  });

  @override
  State<_DeepLinkLaunchDialogBody> createState() =>
      _DeepLinkLaunchDialogBodyState();
}

class _DeepLinkLaunchDialogBodyState extends State<_DeepLinkLaunchDialogBody> {
  static const String _noneProjectSentinel = '__none__';

  late final TextEditingController _promptController;
  late String _selectedProject;
  String? _error;

  @override
  void initState() {
    super.initState();
    _promptController = TextEditingController(text: widget.link.prompt ?? '');
    _selectedProject = widget.matchedProject?.name ?? _noneProjectSentinel;
  }

  @override
  void dispose() {
    _promptController.dispose();
    super.dispose();
  }

  ProjectView? get _effectiveProject {
    if (widget.matchedProject != null) return widget.matchedProject;
    if (_selectedProject == _noneProjectSentinel) return null;
    for (final p in widget.registeredProjects) {
      if (p.name == _selectedProject) return p;
    }
    return null;
  }

  String get _displayBranch {
    final explicit = widget.link.branch?.trim();
    if (explicit != null && explicit.isNotEmpty) return explicit;
    final project = _effectiveProject;
    final projectBranch =
        project?.branch?.trim() ?? project?.baseBranch?.trim();
    if (projectBranch != null && projectBranch.isNotEmpty) {
      return projectBranch;
    }
    return '默认分支';
  }

  Map<String, String> _projectSelectItems() {
    final items = <String, String>{'不限项目': _noneProjectSentinel};
    for (final p in widget.registeredProjects) {
      items[p.name] = p.name;
    }
    return items;
  }

  void _handleConfirm() {
    final text = _promptController.text.trim();
    if (text.isEmpty) {
      setState(() => _error = '请填写任务提示词');
      return;
    }
    if (text.length > kMaxDeepLinkPromptLength) {
      setState(() => _error = '提示词超出长度限制（最多 $kMaxDeepLinkPromptLength 个字符）');
      return;
    }
    final projectScope = _effectiveProject?.name;
    Navigator.of(context).pop(
      DeepLinkLaunchConfirmation(
        prompt: text,
        projectScope: projectScope,
        branch: widget.link.branch,
        issue: widget.link.issue,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final link = widget.link;
    final matched = widget.matchedProject;
    final sourceLabel = link.sourceLabel?.trim();
    final issueRef = link.issue?.trim();

    return Container(
      key: const Key('deepLink.launchDialog'),
      padding: const EdgeInsets.all(24),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Modal header
            Row(
              children: [
                Expanded(
                  child: Text(
                    '打开外部深链接',
                    style: theme.typography.body.lg.copyWith(
                      fontWeight: FontWeight.w600,
                      color: theme.colors.foreground,
                    ),
                  ),
                ),
                if (sourceLabel != null && sourceLabel.isNotEmpty) ...[
                  SaBadge(
                    key: const Key('deepLink.launchDialog.source'),
                    variant: SaBadgeVariant.neutral,
                    label: '来源：$sourceLabel',
                  ),
                  const SizedBox(width: 8),
                ],
                AppIconButton(
                  key: const Key('deepLink.launchDialog.close'),
                  semanticLabel: '关闭弹窗',
                  variant: SaButtonVariant.ghost,
                  size: SaButtonSize.xs,
                  onPress: () => Navigator.of(context).pop(),
                  child: const Icon(LucideIcons.x, size: 16),
                ),
              ],
            ),
            const SizedBox(height: 16),
            // Monospace URI preview strip
            Container(
              key: const Key('deepLink.launchDialog.uriPreview'),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: tokens.codeBg,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
                border: Border.all(color: tokens.borderSubtle),
              ),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Text(
                  link.rawUri,
                  maxLines: 1,
                  softWrap: false,
                  style: buildMonoTextStyle(
                    base: theme.typography.body.xs.copyWith(
                      color: theme.colors.foreground,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            // Two compact inline metadata fields side by side: Project & Branch
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (matched != null) ...[
                        Text(
                          '项目',
                          style: theme.typography.body.xs.copyWith(
                            color: tokens.textSecondary,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Container(
                          key: const Key('deepLink.launchDialog.project'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: tokens.codeBg,
                            borderRadius: BorderRadius.circular(
                              AppVisualTokens.radiusMd,
                            ),
                            border: Border.all(color: tokens.borderSubtle),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                LucideIcons.circleCheck,
                                size: 15,
                                color: theme.colors.foreground,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  matched.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.typography.body.sm.copyWith(
                                    fontWeight: FontWeight.w500,
                                    color: theme.colors.foreground,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ] else
                        SaSelect<String>(
                          key: const Key('deepLink.launchDialog.project'),
                          labelWidget: const Text('项目'),
                          value: _selectedProject,
                          options: [
                            for (final entry in _projectSelectItems().entries)
                              SaSelectOption<String>(
                                value: entry.value,
                                label: entry.key,
                              ),
                          ],
                          onChangedNullable: (value) {
                            if (value == null) return;
                            setState(() => _selectedProject = value);
                          },
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        '分支',
                        style: theme.typography.body.xs.copyWith(
                          color: tokens.textSecondary,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Container(
                        key: const Key('deepLink.launchDialog.branch'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: tokens.codeBg,
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radiusMd,
                          ),
                          border: Border.all(color: tokens.borderSubtle),
                        ),
                        child: Text(
                          _displayBranch,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: buildMonoTextStyle(
                            base: theme.typography.body.xs.copyWith(
                              color: theme.colors.foreground,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (issueRef != null && issueRef.isNotEmpty) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Icon(
                    LucideIcons.link2,
                    size: 13,
                    color: tokens.textSecondary,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '关联问题：',
                    style: theme.typography.body.xs.copyWith(
                      color: tokens.textSecondary,
                    ),
                  ),
                  Flexible(
                    child: Text(
                      issueRef,
                      key: const Key('deepLink.launchDialog.issue'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: buildMonoTextStyle(
                        base: theme.typography.body.xs.copyWith(
                          color: theme.colors.foreground,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 16),
            // Editable multi-line prompt text area
            SaTextField(
              key: const Key('deepLink.launchDialog.prompt'),
              controller: _promptController,
              labelWidget: const Text('提示词'),
              hint: '描述希望 SuperAgent 执行的任务内容…',
              minLines: 3,
              maxLines: 6,
              onChanged: (_) {
                if (_error != null) {
                  setState(() => _error = null);
                }
              },
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              FormErrorBanner(message: _error!),
            ],
            const SizedBox(height: 16),
            // Quiet security guardrail note
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(
                    LucideIcons.shield,
                    size: 15,
                    color: tokens.textSecondary,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '外部链接不会自动启动任务。请在确认前检查目标项目与提示词。',
                    style: theme.typography.body.xs.copyWith(
                      color: tokens.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            // Footer actions
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                SaButton.custom(
                  key: const Key('deepLink.launchDialog.cancel'),
                  variant: SaButtonVariant.outline,
                  size: SaButtonSize.sm,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('取消'),
                ),
                const SizedBox(width: 10),
                SaButton.custom(
                  key: const Key('deepLink.launchDialog.confirm'),
                  variant: SaButtonVariant.primary,
                  size: SaButtonSize.sm,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: _handleConfirm,
                  child: const Text('创建任务'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
