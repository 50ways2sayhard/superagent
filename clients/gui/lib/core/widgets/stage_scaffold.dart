import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';

import '../theme/app_visual_tokens.dart';
import 'semantic_heading.dart';

/// Shared scrollable shell for secondary stages (`maxWidth: 920`, centered,
/// consistent padding) so Projects, Roles/Fleet, Decisions, and Observability
/// share one visual rhythm.
class StageScrollBody extends StatelessWidget {
  final Key? scrollKey;
  final ScrollController controller;
  final List<Widget> children;
  final double maxWidth;

  const StageScrollBody({
    super.key,
    this.scrollKey,
    required this.controller,
    required this.children,
    this.maxWidth = 760.0,
  });

  @override
  Widget build(BuildContext context) {
    return ListView(
      key: scrollKey,
      controller: controller,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
      children: [
        Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: SelectionArea(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Consistent empty-state card used across secondary stages.
class StageEmptyCard extends StatelessWidget {
  final Key? cardKey;
  final IconData icon;
  final String title;
  final String? description;
  final Widget? action;

  const StageEmptyCard({
    super.key,
    this.cardKey,
    required this.icon,
    required this.title,
    this.description,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return Container(
      key: cardKey,
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? tokens.panel
            : tokens.canvas,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 18, color: theme.colors.mutedForeground),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SemanticHeading(
                    level: 3,
                    child: Text(
                      title,
                      style: theme.typography.body.sm.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  if (description != null &&
                      description!.trim().isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      description!,
                      style: theme.typography.body.xs.copyWith(
                        color: theme.colors.mutedForeground,
                      ),
                    ),
                  ],
                  if (action != null) ...[const SizedBox(height: 10), action!],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
