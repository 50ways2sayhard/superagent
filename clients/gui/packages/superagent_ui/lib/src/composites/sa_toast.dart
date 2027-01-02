import 'dart:async';

import 'package:flutter/widgets.dart';

import '../atoms/sa_icon.dart';
import '../base/sa_button.dart';
import '../theme/sa_motion.dart';
import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// Semantic variants for [SaToast].
enum SaToastVariant { info, success, warning, error }

/// Immutable toast record managed by [SaToastController].
@immutable
class SaToastEntry {
  const SaToastEntry({
    required this.id,
    required this.message,
    this.variant = SaToastVariant.info,
    this.actionLabel,
    this.onAction,
    this.duration = const Duration(milliseconds: 3500),
  });

  final int id;
  final String message;
  final SaToastVariant variant;
  final String? actionLabel;
  final VoidCallback? onAction;
  final Duration? duration;
}

/// Controller stacking up to **3** concurrent toasts (oldest dismissed first).
class SaToastController extends ChangeNotifier {
  static const int maxVisible = 3;

  final List<SaToastEntry> _entries = <SaToastEntry>[];
  final Map<int, Timer> _timers = <int, Timer>{};
  int _nextId = 1;

  List<SaToastEntry> get entries => List<SaToastEntry>.unmodifiable(_entries);

  void show({
    required String message,
    SaToastVariant variant = SaToastVariant.info,
    String? actionLabel,
    VoidCallback? onAction,
    Duration? duration = const Duration(milliseconds: 3500),
  }) {
    final id = _nextId++;
    final entry = SaToastEntry(
      id: id,
      message: message,
      variant: variant,
      actionLabel: actionLabel,
      onAction: onAction,
      duration: duration,
    );
    _entries.add(entry);
    while (_entries.length > maxVisible) {
      final oldest = _entries.removeAt(0);
      _timers.remove(oldest.id)?.cancel();
    }
    if (duration != null) {
      _timers[id] = Timer(duration, () => dismiss(id));
    }
    notifyListeners();
  }

  void dismiss(int id) {
    _timers.remove(id)?.cancel();
    final before = _entries.length;
    _entries.removeWhere((e) => e.id == id);
    if (_entries.length != before) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
    super.dispose();
  }
}

/// Compact transient feedback bar matching `docs/components/satoast.md`.
class SaToast extends StatelessWidget {
  const SaToast({
    required this.message,
    this.variant = SaToastVariant.info,
    this.actionLabel,
    this.onAction,
    this.onDismiss,
    super.key,
  });

  final String message;
  final SaToastVariant variant;
  final String? actionLabel;
  final VoidCallback? onAction;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final (iconKind, accent) = switch (variant) {
      SaToastVariant.info => (SaIconKind.info, t.isDark ? t.primary : t.info),
      SaToastVariant.success => (SaIconKind.checkCircle, t.secondary),
      SaToastVariant.warning => (SaIconKind.warning, t.tertiary),
      SaToastVariant.error => (SaIconKind.error, t.error),
    };

    return Semantics(
      liveRegion: true,
      label: message,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: t.overlayBg,
            borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
            boxShadow: t.overlayShadow,
          ),
          foregroundDecoration: BoxDecoration(
            borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
            border: Border.all(color: t.overlayBorder),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              SaIcon(iconKind, size: 16, color: accent),
              const SizedBox(width: SaTokens.spaceSm),
              Flexible(
                child: Text(
                  message,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textHeightBehavior: SaTypography.textHeightBehavior,
                  style: SaTypography.bodySm.copyWith(color: t.onSurface),
                ),
              ),
              if (actionLabel != null && onAction != null) ...<Widget>[
                const SizedBox(width: SaTokens.spaceSm),
                _ToastActionButton(
                  label: actionLabel!,
                  color: accent,
                  onTap: onAction!,
                ),
              ],
              if (onDismiss != null) ...<Widget>[
                const SizedBox(width: SaTokens.spaceXs),
                SaIconButton(
                  icon: const SaIcon(SaIconKind.close, size: 14),
                  semanticLabel: '关闭提示',
                  size: 24,
                  iconSize: 14,
                  onPressed: onDismiss,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ToastActionButton extends StatefulWidget {
  const _ToastActionButton({
    required this.label,
    required this.color,
    required this.onTap,
  });

  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  State<_ToastActionButton> createState() => _ToastActionButtonState();
}

class _ToastActionButtonState extends State<_ToastActionButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: SaMotion.navRow,
          curve: SaMotion.linear,
          height: 24,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: _hovered
                ? t.overlayHoverBg
                : t.overlayHoverBg.withValues(alpha: 0),
            borderRadius: BorderRadius.circular(SaTokens.radiusXs),
          ),
          alignment: Alignment.center,
          child: Text(
            widget.label,
            textHeightBehavior: SaTypography.textHeightBehavior,
            style: SaTypography.labelSm.copyWith(
              color: widget.color,
              height: 1.0,
            ),
          ),
        ),
      ),
    );
  }
}

/// Overlay host rendering stacked [SaToast] entries from [controller] in the
/// bottom-right corner.
class SaToastHost extends StatelessWidget {
  const SaToastHost({
    required this.controller,
    this.alignment = Alignment.bottomRight,
    this.padding = const EdgeInsets.all(20),
    super.key,
  });

  final SaToastController controller;
  final Alignment alignment;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final entries = controller.entries;
        if (entries.isEmpty) return const SizedBox.shrink();
        return IgnorePointer(
          ignoring: false,
          child: Align(
            alignment: alignment,
            child: Padding(
              padding: padding,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: <Widget>[
                  for (var i = 0; i < entries.length; i++) ...<Widget>[
                    if (i > 0) const SizedBox(height: 8),
                    SaToast(
                      key: ValueKey<int>(entries[i].id),
                      message: entries[i].message,
                      variant: entries[i].variant,
                      actionLabel: entries[i].actionLabel,
                      onAction: entries[i].onAction == null
                          ? null
                          : () {
                              entries[i].onAction!();
                              controller.dismiss(entries[i].id);
                            },
                      onDismiss: () => controller.dismiss(entries[i].id),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
