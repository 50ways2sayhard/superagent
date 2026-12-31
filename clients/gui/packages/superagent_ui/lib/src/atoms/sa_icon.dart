import 'package:flutter/widgets.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../theme/sa_tokens.dart';

/// Semantic icon identifiers backed by `lucide_icons_flutter` (pure
/// `widgets.dart` stroke icons with zero Material dependency).
enum SaIconKind {
  chevronRight,
  chevronDown,
  chevronsLeft,
  chevronsRight,
  close,
  plus,
  minus,
  search,
  attachFile,
  atSign,
  arrowUp,
  fileText,
  gavel,
  check,
  checkCircle,
  circleDot,
  reply,
  info,
  help,
  verified,
  error,
  warning,
  tune,
  listFilter,
  moreHorizontal,
  copy,
  archive,
  trash,
  folderGit2,
  folder,
  headset,
  user,
  commit,
  factCheck,
  chat,
  terminal,
  code,
  history,
  inventory,
  chart,
  list,
  palette,
  layers,
  grain,
  widgets,
  sun,
  moon,
}

/// Pure `widgets.dart` Lucide stroke icon widget inheriting `IconTheme` color
/// and size.
class SaIcon extends StatelessWidget {
  const SaIcon(this.kind, {this.size, this.color, super.key});

  final SaIconKind kind;
  final double? size;
  final Color? color;

  /// Resolves the underlying `LucideIcons` glyph for [kind].
  static IconData iconDataFor(SaIconKind kind) => switch (kind) {
    SaIconKind.chevronRight => LucideIcons.chevronRight,
    SaIconKind.chevronDown => LucideIcons.chevronDown,
    SaIconKind.chevronsLeft => LucideIcons.chevronsLeft,
    SaIconKind.chevronsRight => LucideIcons.chevronsRight,
    SaIconKind.close => LucideIcons.x,
    SaIconKind.plus => LucideIcons.plus,
    SaIconKind.minus => LucideIcons.minus,
    SaIconKind.search => LucideIcons.search,
    SaIconKind.attachFile => LucideIcons.paperclip,
    SaIconKind.atSign => LucideIcons.atSign,
    SaIconKind.arrowUp => LucideIcons.arrowUp,
    SaIconKind.fileText => LucideIcons.fileText,
    SaIconKind.gavel => LucideIcons.gavel,
    SaIconKind.check => LucideIcons.check,
    SaIconKind.checkCircle => LucideIcons.circleCheck,
    SaIconKind.circleDot => LucideIcons.circleDot,
    SaIconKind.reply => LucideIcons.reply,
    SaIconKind.info => LucideIcons.info,
    SaIconKind.help => LucideIcons.circleHelp,
    SaIconKind.verified => LucideIcons.shieldCheck,
    SaIconKind.error => LucideIcons.circleAlert,
    SaIconKind.warning => LucideIcons.triangleAlert,
    SaIconKind.tune => LucideIcons.slidersHorizontal,
    SaIconKind.listFilter => LucideIcons.listFilter,
    SaIconKind.moreHorizontal => LucideIcons.ellipsis,
    SaIconKind.copy => LucideIcons.copy,
    SaIconKind.archive => LucideIcons.archive,
    SaIconKind.trash => LucideIcons.trash2,
    SaIconKind.folderGit2 => LucideIcons.folderGit2,
    SaIconKind.folder => LucideIcons.folder,
    SaIconKind.headset => LucideIcons.headset,
    SaIconKind.user => LucideIcons.user,
    SaIconKind.commit => LucideIcons.gitCommitHorizontal,
    SaIconKind.factCheck => LucideIcons.listChecks,
    SaIconKind.chat => LucideIcons.messageSquare,
    SaIconKind.terminal => LucideIcons.terminal,
    SaIconKind.code => LucideIcons.codeXml,
    SaIconKind.history => LucideIcons.history,
    SaIconKind.inventory => LucideIcons.package,
    SaIconKind.chart => LucideIcons.chartLine,
    SaIconKind.list => LucideIcons.list,
    SaIconKind.palette => LucideIcons.palette,
    SaIconKind.layers => LucideIcons.layers,
    SaIconKind.grain => LucideIcons.sparkles,
    SaIconKind.widgets => LucideIcons.layoutGrid,
    SaIconKind.sun => LucideIcons.sun,
    SaIconKind.moon => LucideIcons.moon,
  };

  @override
  Widget build(BuildContext context) {
    final theme = IconTheme.of(context);
    final effectiveSize = size ?? theme.size ?? 18;
    final effectiveColor =
        color ?? theme.color ?? context.saTokens.onSurfaceVariant;

    return Icon(iconDataFor(kind), size: effectiveSize, color: effectiveColor);
  }
}
