import 'package:flutter/widgets.dart';

import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';
import 'sa_icon.dart';
import 'sa_status_dot.dart';

/// Role geometry variants for [SaAvatar].
enum SaAvatarRole { user, mainAgent, subagent }

/// Size presets for [SaAvatar] (`sm=24`, `md=32`, `lg=40`).
enum SaAvatarSize { sm, md, lg }

/// Geometric role avatar matching `docs/components/saavatar.md`.
///
/// - [SaAvatarRole.user]: circular (`radiusFull`) with initials or custom child
/// - [SaAvatarRole.mainAgent]: rounded square (`radiusSm`, `32px` default),
///   high-contrast solid `primary` fill, optional ringed status dot
/// - [SaAvatarRole.subagent]: rounded square (`radiusSm`, `28px` default),
///   bordered neutral surface with a `15px` functional icon
class SaAvatar extends StatelessWidget {
  const SaAvatar({
    this.role = SaAvatarRole.user,
    this.size,
    this.initials,
    this.icon,
    this.status,
    this.child,
    this.semanticLabel,
    this.reducedMotionOverride,
    super.key,
  });

  final SaAvatarRole role;
  final SaAvatarSize? size;
  final String? initials;
  final Widget? icon;
  final SaStatusKind? status;
  final Widget? child;
  final String? semanticLabel;
  final bool? reducedMotionOverride;

  double _resolveDimension() {
    if (size != null) {
      return switch (size!) {
        SaAvatarSize.sm => 24,
        SaAvatarSize.md => 32,
        SaAvatarSize.lg => 40,
      };
    }
    return switch (role) {
      SaAvatarRole.user => 32,
      SaAvatarRole.mainAgent => 32,
      SaAvatarRole.subagent => 28,
    };
  }

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final dim = _resolveDimension();
    final isUser = role == SaAvatarRole.user;

    final (bg, fg, border) = switch (role) {
      SaAvatarRole.user => (
        t.surfaceContainerHigh,
        t.onSurface,
        t.isDark ? t.overlayBorder : t.outlineVariant,
      ),
      SaAvatarRole.mainAgent => (t.primary, t.onPrimary, null),
      SaAvatarRole.subagent => (
        t.isDark ? t.surfaceContainerHigh : t.surfaceContainer,
        t.onSurfaceVariant,
        t.isDark ? t.overlayBorder : t.outlineVariant,
      ),
    };

    final inner =
        child ??
        (icon != null
            ? IconTheme(
                data: IconThemeData(
                  color: fg,
                  size: role == SaAvatarRole.subagent ? 15 : dim * 0.5,
                ),
                child: icon!,
              )
            : initials != null
            ? Text(
                initials!,
                maxLines: 1,
                textHeightBehavior: SaTypography.textHeightBehavior,
                style: SaTypography.labelSm.copyWith(
                  color: fg,
                  fontSize: dim <= 24 ? 10 : (dim >= 40 ? 14 : 12),
                  fontWeight: SaTypography.weightSemibold,
                  height: 1.0,
                ),
              )
            : SaIcon(
                role == SaAvatarRole.subagent
                    ? SaIconKind.terminal
                    : (role == SaAvatarRole.mainAgent
                          ? SaIconKind.grain
                          : SaIconKind.user),
                size: role == SaAvatarRole.subagent ? 15 : dim * 0.5,
                color: fg,
              ));

    final avatar = Container(
      width: dim,
      height: dim,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: isUser ? null : BorderRadius.circular(SaTokens.radiusSm),
        shape: isUser ? BoxShape.circle : BoxShape.rectangle,
        border: border != null ? Border.all(color: border) : null,
      ),
      alignment: Alignment.center,
      child: inner,
    );

    final widgetTree = status == null
        ? avatar
        : SizedBox(
            width: dim,
            height: dim,
            child: Stack(
              clipBehavior: Clip.none,
              children: <Widget>[
                avatar,
                Positioned(
                  right: -2,
                  bottom: -2,
                  child: Container(
                    padding: const EdgeInsets.all(2),
                    decoration: BoxDecoration(
                      color: t.surface,
                      shape: BoxShape.circle,
                    ),
                    child: SaStatusDot(
                      kind: status!,
                      size: 6,
                      reducedMotionOverride: reducedMotionOverride,
                    ),
                  ),
                ),
              ],
            ),
          );

    if (semanticLabel != null) {
      return Semantics(label: semanticLabel, child: widgetTree);
    }
    return widgetTree;
  }
}
