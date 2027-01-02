import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/search/structured_search_query.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/role_avatar.dart';
import '../../../../core/widgets/structured_search_bar.dart';
import '../../state/artifact_search_query.dart';

/// Syntax-highlighting controller scoped to [kArtifactSearchSchema].
class ArtifactQueryEditingController extends StructuredQueryEditingController {
  ArtifactQueryEditingController({super.text})
    : super(schema: kArtifactSearchSchema);
}

/// Thin artifact-domain wrapper over [StructuredSearchBar] preserving all
/// existing `shell.rightPanel.artifact*` widget keys and leading icons.
class ArtifactSearchBar extends StatelessWidget {
  final String query;
  final List<DeliverableView> artifacts;
  final String? Function(DeliverableView) resolveProject;
  final String? Function(String roleName)? avatarForRole;
  final ValueChanged<String> onQueryChanged;
  final FocusNode? focusNode;

  const ArtifactSearchBar({
    super.key,
    required this.query,
    required this.artifacts,
    required this.resolveProject,
    this.avatarForRole,
    required this.onQueryChanged,
    this.focusNode,
  });

  Widget _leadingFor(
    BuildContext context,
    StructuredSuggestion item,
    bool highlighted,
  ) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final iconColor = item.negated
        ? tokens.dangerText
        : (highlighted ? theme.colors.primary : tokens.textSecondary);

    if (item.kind == StructuredSuggestionKind.value &&
        item.qualifierKey == 'role') {
      return RoleAvatar(
        roleName: item.insertText,
        avatar: avatarForRole?.call(item.insertText),
        size: 16,
      );
    }

    if (item.kind == StructuredSuggestionKind.qualifier) {
      return Icon(
        defaultStructuredQualifierIcon(item.qualifierKey),
        size: 13.5,
        color: iconColor,
      );
    }

    final icon = switch (item.qualifierKey) {
      'type' => switch (item.insertText) {
        'pr' => LucideIcons.gitPullRequest,
        'file' => LucideIcons.fileCode,
        'summary' => LucideIcons.sparkles,
        'link' => LucideIcons.externalLink,
        _ => LucideIcons.fileText,
      },
      'is' || 'has' => switch (item.insertText.replaceFirst('is:', '')) {
        'curated' => LucideIcons.sparkles,
        'pr' => LucideIcons.gitPullRequest,
        'file' => LucideIcons.fileCode,
        'link' => LucideIcons.externalLink,
        'plan' => LucideIcons.listChecks,
        'ticket' => LucideIcons.ticket,
        _ => LucideIcons.circleDot,
      },
      _ => defaultStructuredQualifierIcon(item.qualifierKey),
    };
    return Icon(icon, size: 13.5, color: iconColor);
  }

  @override
  Widget build(BuildContext context) {
    return StructuredSearchBar(
      query: query,
      schema: kArtifactSearchSchema,
      facets: buildArtifactSearchFacets(
        artifacts,
        resolveProject: resolveProject,
      ),
      onQueryChanged: onQueryChanged,
      focusNode: focusNode,
      hint: '搜索产物标题、文件或链接，或输入 type: project: role:…',
      fieldKey: const Key('shell.rightPanel.artifactsSearch'),
      clearButtonKey: const Key('shell.rightPanel.artifactsSearch.clear'),
      filterToggleKey: const Key('shell.rightPanel.artifactsFilterToggle'),
      suggestionsKey: const Key('shell.rightPanel.artifactSuggestions'),
      activeFiltersKey: const Key('shell.rightPanel.artifactActiveFilters'),
      suggestionKeyPrefix: 'shell.rightPanel.artifactSuggestion',
      chipKeyPrefix: 'shell.rightPanel.artifactChip',
      suggestionLeadingBuilder: _leadingFor,
    );
  }
}
