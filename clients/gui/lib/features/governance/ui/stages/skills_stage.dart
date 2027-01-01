import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/models/hub_models.dart';
import '../../../connect/state/connection_bloc.dart';
import '../../state/governance_bloc.dart';
import '../../state/governance_search_query.dart';
import '../../../../core/widgets/animated_disclosure.dart';
import '../../../../core/widgets/async_state_widgets.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/markdown_message_body.dart';
import '../../../../core/widgets/search_result_status.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../../../../core/widgets/stage_scaffold.dart';
import '../../../../core/widgets/structured_search_bar.dart';
import '../../../../core/platform/system_fonts.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Visual browser for machine-local Skills (`workers.yaml` `skills.local`, E8).
class SkillsStage extends StatefulWidget {
  final HubConnectionState conn;
  final GovernanceState gov;
  final ScrollController scrollController;

  const SkillsStage({
    super.key,
    required this.conn,
    required this.gov,
    required this.scrollController,
  });

  @override
  State<SkillsStage> createState() => _SkillsStageState();
}

class _SkillsStageState extends State<SkillsStage> {
  String _query = '';
  String? _selectedSkillName;
  String _selectedFilePath = 'SKILL.md';
  SkillFileView? _loadedFile;
  bool _loadingFile = false;
  String? _fileError;
  bool _frontmatterExpanded = false;
  int _loadSeq = 0;

  @override
  void initState() {
    super.initState();
    if (widget.gov.skills.isNotEmpty) {
      _selectSkill(widget.gov.skills.first, notify: false);
    }
  }

  @override
  void didUpdateWidget(covariant SkillsStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.gov.skills.isEmpty) {
      _selectedSkillName = null;
      _loadedFile = null;
      return;
    }
    if (_selectedSkillName == null ||
        !widget.gov.skills.any((s) => s.name == _selectedSkillName)) {
      _selectSkill(widget.gov.skills.first, notify: false);
    }
  }

  void _selectSkill(LocalSkillSummaryView skill, {bool notify = true}) {
    final defaultPath = skill.files.contains('SKILL.md')
        ? 'SKILL.md'
        : (skill.files.isNotEmpty ? skill.files.first : 'SKILL.md');
    void apply() {
      _selectedSkillName = skill.name;
      _selectedFilePath = defaultPath;
      _loadedFile = null;
      _fileError = null;
      _frontmatterExpanded = false;
    }

    if (notify) {
      setState(apply);
    } else {
      apply();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_loadFile(skill.name, defaultPath));
    });
  }

  Future<void> _loadFile(String skillName, String path) async {
    final seq = ++_loadSeq;
    final connBloc = context.read<ConnectionBloc>();
    final govBloc = context.read<GovernanceBloc>();
    if (!connBloc.state.isConnected) return;
    setState(() {
      _selectedSkillName = skillName;
      _selectedFilePath = path;
      _loadingFile = true;
      _fileError = null;
    });
    try {
      final file = await govBloc.readSkillFile(name: skillName, path: path);
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _loadedFile = file;
        _loadingFile = false;
      });
    } catch (e) {
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _loadingFile = false;
        _fileError = formatHubError(e);
      });
    }
  }

  List<LocalSkillSummaryView> _filteredSkills() {
    final parsed = parseSkillSearchQuery(_query);
    return widget.gov.skills
        .where((s) => matchesSkillSearchQuery(parsed, s))
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final isAdmin = widget.conn.user?.admin == true;
    final filtered = _filteredSkills();
    final selectedSkill = widget.gov.skills
        .where((s) => s.name == _selectedSkillName)
        .firstOrNull;

    return StageScrollBody(
      scrollKey: const Key('shell.skillsStage'),
      controller: widget.scrollController,
      maxWidth: 1080,
      children: [
        StageHeader(
          title: '本地 Skills',
          itemCount: widget.gov.skills.length,
          subtitle: '浏览本机 workers.yaml 中配置的本地技能目录、SKILL.md 与关联文件。',
          secondaryAction: isAdmin && widget.gov.skillsReloadable
              ? StageHeaderAction(
                  key: const Key('shell.skills.reloadButton'),
                  label: '刷新',
                  icon: LucideIcons.refreshCw,
                  onPress: widget.gov.isLoading
                      ? null
                      : () => context.read<GovernanceBloc>().add(
                          const GovernanceSkillsReloadRequested(),
                        ),
                )
              : null,
        ),
        const SizedBox(height: 12),
        _buildToolbar(),
        const SizedBox(height: 12),
        if (!widget.gov.isLoading && widget.gov.skills.isEmpty)
          const StageEmptyCard(
            icon: LucideIcons.sparkles,
            title: '当前未配置本地 Skills',
            description: '可在 workers.yaml 的 skills.local 中添加技能目录。',
          )
        else
          LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 780;
              final listPane = _buildListPane(theme, filtered);
              final viewerPane = _buildViewerPane(
                context,
                theme,
                selectedSkill,
              );

              if (wide) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(width: 280, child: listPane),
                    const SizedBox(width: 14),
                    Expanded(child: viewerPane),
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [listPane, const SizedBox(height: 12), viewerPane],
              );
            },
          ),
      ],
    );
  }

  Widget _buildToolbar() {
    return StructuredSearchBar(
      query: _query,
      schema: kSkillSearchSchema,
      facets: buildSkillSearchFacets(widget.gov.skills),
      fieldKey: const Key('shell.skills.searchField'),
      clearButtonKey: const Key('shell.skills.searchField.clear'),
      filterToggleKey: const Key('shell.skills.filterToggle'),
      suggestionsKey: const Key('shell.skills.suggestions'),
      activeFiltersKey: const Key('shell.skills.activeFilters'),
      suggestionKeyPrefix: 'shell.skills.suggestion',
      chipKeyPrefix: 'shell.skills.chip',
      hint: '搜索技能，或输入 bind: capability:…',
      onQueryChanged: (q) => setState(() => _query = q),
    );
  }

  Widget _buildListPane(
    AppThemeData theme,
    List<LocalSkillSummaryView> skills,
  ) {
    final sa = context.saTokens;
    return Container(
      key: const Key('shell.skills.listPane'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: sa.surfaceContainerLow,
        borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
        border: Border.all(color: sa.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          SemanticHeading(
            level: 2,
            child: Text(
              '已加载技能 (${skills.length})',
              style: theme.typography.body.sm.copyWith(
                fontWeight: FontWeight.w600,
                color: sa.onSurface,
              ),
            ),
          ),
          const SizedBox(height: 8),
          AsyncListSection(
            isLoading: widget.gov.isLoading && widget.gov.skills.isEmpty,
            isEmpty: skills.isEmpty,
            denseSkeleton: true,
            skeletonKey: const Key('shell.skills.loading'),
            emptyBuilder: (_) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 14),
              child: SearchResultStatus(
                message: '没有匹配当前筛选条件的技能。',
                style: theme.typography.body.xs.copyWith(
                  color: sa.onSurfaceVariant,
                ),
              ),
            ),
            contentBuilder: (_) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [for (final s in skills) _buildSkillTile(theme, s)],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSkillTile(AppThemeData theme, LocalSkillSummaryView s) {
    final sa = context.saTokens;
    final selected = s.name == _selectedSkillName;
    final shortHash = s.version.length > 12
        ? s.version.substring(0, 12)
        : s.version;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: FocusableInteractiveControl(
        key: Key('shell.skills.item.${s.name}'),
        borderRadius: BorderRadius.circular(SaTokens.radiusSm),
        selected: selected,
        onTap: () => _selectSkill(s),
        builder: (_, hovered, _) => SaAnimatedSurface(
          baseColor: sa.surfaceContainerLow,
          color: selected
              ? sa.surfaceContainer
              : hovered
              ? sa.hoverOverlay
              : null,
          borderWidth: 0,
          borderRadius: BorderRadius.circular(SaTokens.radiusSm),
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      s.name,
                      overflow: TextOverflow.ellipsis,
                      style: theme.typography.body.xs.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  SaBadge.custom(
                    variant: s.bind == 'always'
                        ? SaBadgeVariant.neutral
                        : SaBadgeVariant.outline,
                    child: Text(s.bind == 'always' ? '始终' : '匹配'),
                  ),
                ],
              ),
              if (s.description != null && s.description!.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  s.description!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.typography.body.xs.copyWith(
                    fontSize: 11,
                    color: theme.colors.mutedForeground,
                  ),
                ),
              ],
              const SizedBox(height: 4),
              Text(
                '${s.files.length} 个文件 · $shortHash',
                style: buildMonoTextStyle(
                  base: theme.typography.body.xs,
                  fontSize: 10,
                  color: theme.colors.mutedForeground,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildViewerPane(
    BuildContext context,
    AppThemeData theme,
    LocalSkillSummaryView? skill,
  ) {
    final sa = context.saTokens;
    if (skill == null) {
      return Container(
        key: const Key('shell.skills.viewerPane'),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: sa.surfaceContainerLow,
          borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
          border: Border.all(color: sa.outlineVariant),
        ),
        child: Text(
          '从左侧选择一个本地技能以浏览 SKILL.md 与关联文件。',
          style: theme.typography.body.xs.copyWith(color: sa.onSurfaceVariant),
        ),
      );
    }

    final file = _loadedFile;
    final isMarkdown = _selectedFilePath.toLowerCase().endsWith('.md');
    final split = (file != null && isMarkdown)
        ? SkillFileView.splitFrontmatter(file.content)
        : null;

    return Container(
      key: const Key('shell.skills.viewerPane'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: sa.surface,
        borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
        border: Border.all(color: sa.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(LucideIcons.fileText, size: 14),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '${skill.name} / $_selectedFilePath',
                  overflow: TextOverflow.ellipsis,
                  style: buildMonoTextStyle(
                    base: theme.typography.body.sm,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (skill.whenCapability != null)
                SaBadge.custom(
                  variant: SaBadgeVariant.outline,
                  child: Text(skill.whenCapability!),
                ),
            ],
          ),
          if (skill.files.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final rel in skill.files)
                  SaButton.custom(
                    key: Key('shell.skills.file.$rel'),
                    variant: rel == _selectedFilePath
                        ? SaButtonVariant.primary
                        : SaButtonVariant.outline,
                    size: SaButtonSize.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPressed: () => unawaited(_loadFile(skill.name, rel)),
                    child: Text(rel),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          if (_loadingFile)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: Center(
                child: AsyncLoadingIndicator(
                  label: '正在加载技能文件…',
                  size: SaSpinnerSize.sm,
                  dimension: 18,
                ),
              ),
            )
          else if (_fileError != null)
            AsyncErrorCard(
              key: const Key('shell.skills.fileErrorCard'),
              title: '读取文件失败',
              message: _fileError!,
              retryButtonKey: const Key('shell.skills.fileRetry'),
              onRetry: () =>
                  unawaited(_loadFile(skill.name, _selectedFilePath)),
            )
          else if (file != null) ...[
            if (split != null && split.frontmatter.isNotEmpty) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: sa.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
                  border: Border.all(color: sa.outlineVariant),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    FocusableInteractiveControl(
                      key: const Key('shell.skills.frontmatterToggle'),
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusXs,
                      ),
                      expanded: _frontmatterExpanded,
                      onTap: () => setState(
                        () => _frontmatterExpanded = !_frontmatterExpanded,
                      ),
                      child: Row(
                        children: [
                          AnimatedDisclosureChevron(
                            expanded: _frontmatterExpanded,
                            size: 13,
                            color: theme.colors.mutedForeground,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '元数据 Frontmatter (${split.frontmatter.length})',
                            style: theme.typography.body.xs.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    AnimatedDisclosure(
                      expanded: _frontmatterExpanded,
                      builder: (_) => Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (final e in split.frontmatter.entries)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 2),
                                child: Text(
                                  '${e.key}: ${e.value}',
                                  style: buildMonoTextStyle(
                                    base: theme.typography.body.xs,
                                    color: theme.colors.mutedForeground,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (isMarkdown && split != null)
              MarkdownMessageBody(data: split.body)
            else
              SelectableText(
                file.content,
                style: buildMonoTextStyle(
                  base: theme.typography.body.xs,
                  height: 1.45,
                ),
              ),
          ],
        ],
      ),
    );
  }
}
