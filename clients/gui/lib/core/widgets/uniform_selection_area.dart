import 'dart:collection';

import 'package:flutter/foundation.dart'
    show TargetPlatform, ValueListenable, defaultTargetPlatform;

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart'
    show RenderBox, Selectable, SelectionRegistrar, SelectionStatus;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:forui/forui.dart';

import 'quote_intent_scope.dart';
import '../theme/app_visual_tokens.dart';
import '../platform/text_selection_colors.dart';

/// A [SelectionArea] that draws the selection highlight at a uniform height
/// per line.
///
/// The framework paints each text leaf's selection with tight per-run boxes,
/// so a line mixing fonts with different metrics — CJK fallback glyphs next
/// to Latin text, inline code — highlights at different heights and looks
/// ragged. This widget interposes a forwarding [SelectionRegistrar] between
/// the [SelectionArea] and its subtree, hides each leaf's own tight highlight,
/// and repaints the selection with every box lifted to the tallest on its
/// line.
class UniformSelectionArea extends StatefulWidget {
  const UniformSelectionArea({super.key, required this.child});

  final Widget child;

  @override
  State<UniformSelectionArea> createState() => _UniformSelectionAreaState();
}

class _UniformSelectionAreaState extends State<UniformSelectionArea> {
  @visibleForTesting
  UniformSelectionRegistrar get debugRegistrar => _registrar;

  final UniformSelectionRegistrar _registrar = UniformSelectionRegistrar();
  final GlobalKey _hostKey = GlobalKey();
  final LayerLink _toolbarLink = LayerLink();

  ValueListenable<SelectableRegionSelectionStatus>? _statusListenable;
  QuoteIntentScope? _quoteScope;
  QuoteSourceScope? _quoteSource;
  OverlayEntry? _bubbleEntry;
  String _bubbleText = '';
  bool _bubbleRemovalScheduled = false;
  int _emptyStreak = 0;

  void _attachStatusListener(BuildContext context) {
    final listenable = SelectableRegionSelectionStatusScope.maybeOf(context);
    if (identical(listenable, _statusListenable)) {
      return;
    }
    _statusListenable?.removeListener(_onSelectionStatusChanged);
    _statusListenable = listenable;
    _statusListenable?.addListener(_onSelectionStatusChanged);
  }

  /// Drops the bubble when the selection has actually collapsed (new click,
  /// select-all clear, focus loss, etc.). Selectable notifications are noisy:
  /// hovering, relayout, and leaf re-registration during unrelated rebuilds
  /// (streaming chat content rebuilds bubbles constantly) fire them, and the
  /// concatenated plain text can transiently report empty mid-update even
  /// though the user never cleared the selection. An empty report is only
  /// acted on if it persists across two consecutive notification cycles a
  /// frame apart — real collapses never recover.
  void _onSelectionContentChanged() {
    if (!mounted || _bubbleEntry == null) {
      return;
    }
    if (_registrar.selectedPlainText().trim().isNotEmpty) {
      _emptyStreak = 0;
      return;
    }
    _emptyStreak += 1;
    if (_emptyStreak >= 2) {
      _emptyStreak = 0;
      _removeQuoteBubble();
      return;
    }
    // Re-evaluate after a frame: transient empties recover by then because
    // the re-registered leaf reports its selection again.
    final streak = _emptyStreak;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _bubbleEntry == null || _emptyStreak != streak) {
        return;
      }
      _onSelectionContentChanged();
    });
  }

  /// When the mouse is released after a drag selection, the framework's
  /// [SelectionArea] deliberately does not show the toolbar on desktop
  /// platforms (it only appears on right-click). That makes a "quote the
  /// selection" affordance undiscoverable, so we surface a small floating
  /// bubble above the finalized selection ourselves.
  void _onSelectionStatusChanged() {
    if (!mounted) {
      return;
    }
    if (_statusListenable?.value == SelectableRegionSelectionStatus.finalized) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _maybeShowQuoteBubble();
      });
      // The notifier mutation alone does not dirty the render tree, so
      // without anything else animating no new frame may be scheduled and
      // the post-frame callback above would never run. Force one frame.
      setState(() {});
    } else {
      _removeQuoteBubble();
    }
  }

  void _maybeShowQuoteBubble() {
    if (!mounted || _quoteScope == null || _bubbleEntry != null) {
      return;
    }
    final selectedText = normalizeQuotedSelection(
      _registrar.selectedPlainText(),
    );
    if (selectedText.isEmpty) {
      return;
    }
    final parent = _registrar.parent;
    if (parent is! SelectionContainerDelegate) {
      return;
    }
    // `SelectableRegionState.selectionEndpoints` lives on a private type we
    // cannot reach, so read the same geometry off the parent delegate.
    final geometry = parent.value;
    final startPoint = geometry.startSelectionPoint;
    final endPoint = geometry.endSelectionPoint;
    if (startPoint == null || endPoint == null) {
      return;
    }
    // Same normalization as UniformSelectionPainter: the delegate's local
    // endpoint positions are transformed through the delegate into global
    // coordinates, then mapped back into this area's host space.
    final toGlobal = parent.getTransformTo(null);
    final globalStart = MatrixUtils.transformPoint(
      toGlobal,
      startPoint.localPosition,
    );
    final globalEnd = MatrixUtils.transformPoint(
      toGlobal,
      endPoint.localPosition,
    );
    // The bubble follows the CompositedTransformTarget painted at the top of
    // the subtree, so resolve coordinates against that same render object
    // rather than whatever happens to sit at `context`.
    final targetBox = _hostKey.currentContext?.findRenderObject();
    if (targetBox is! RenderBox) {
      return;
    }
    final hostInverse = Matrix4.tryInvert(targetBox.getTransformTo(null));
    if (hostInverse == null) {
      return;
    }
    final topLeft = MatrixUtils.transformPoint(hostInverse, globalStart);
    final bottomRight = MatrixUtils.transformPoint(hostInverse, globalEnd);
    if (!topLeft.dy.isFinite || !bottomRight.dy.isFinite) {
      return;
    }
    _bubbleText = selectedText;
    // Anchor horizontally at the selection end (where the mouse was released),
    // vertically above the first selection line. The chip is offset by its
    // rendered width/height in the overlay entry builder.
    final anchor = Offset(bottomRight.dx, topLeft.dy - 12);
    // Position the chip directly in the overlay (global) coordinate space:
    // the endpoints were already normalized through the target render box,
    // so convert back to global for placement.
    final targetRenderBox =
        _hostKey.currentContext!.findRenderObject()! as RenderBox;
    final anchorGlobal = MatrixUtils.transformPoint(
      targetRenderBox.getTransformTo(null),
      anchor,
    );
    _bubbleEntry = OverlayEntry(
      builder: (entryContext) {
        return Stack(
          children: [
            Positioned(
              left: anchorGlobal.dx,
              top: anchorGlobal.dy,
              child: FractionalTranslation(
                translation: const Offset(-1, -1),
                child: TapRegion(
                  groupId: SelectableRegion,
                  child: TextFieldTapRegion(
                    child: _QuoteBubble(
                      onQuote: () {
                        final text = _bubbleText;
                        _removeQuoteBubble();
                        _quoteScope?.handleQuote(
                          text,
                          target: _quoteSource?.target,
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
    Overlay.of(context, rootOverlay: true).insert(_bubbleEntry!);
  }

  void _removeQuoteBubble() {
    final entry = _bubbleEntry;
    if (entry == null || _bubbleRemovalScheduled) {
      return;
    }
    _bubbleRemovalScheduled = true;
    // The selection-status listener fires during framework gesture handling;
    // mutating the overlay there can hit "overlay entry was modified during
    // build" asserts, so removal is deferred one microtask/frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _bubbleRemovalScheduled = false;
      if (_bubbleEntry == entry) {
        _bubbleEntry = null;
        entry.remove();
        entry.dispose();
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _registrar.addListener(_onSelectionContentChanged);
  }

  @override
  void dispose() {
    _statusListenable?.removeListener(_onSelectionStatusChanged);
    _registrar.removeListener(_onSelectionContentChanged);
    final entry = _bubbleEntry;
    _bubbleEntry = null;
    entry?.remove();
    entry?.dispose();
    _registrar.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Keep the custom highlight aligned with the text-field selection color.
    final selectionColor = textSelectionHighlight(
      context.theme.colors.brightness,
    );
    // Capture the quote intent scope here, at the widget layer: the context
    // menu built by `contextMenuBuilder` lives in the overlay, so looking the
    // scope up inside the menu callback would miss it.
    final quoteScope = QuoteIntentScope.maybeOf(context);
    _quoteScope = quoteScope;
    // Bubbles that represent a structured conversation message wrap their
    // selectable body in a QuoteSourceScope, so quoting their text replies
    // to that message instead of pasting bare quote text.
    _quoteSource = QuoteSourceScope.maybeOf(context);
    Widget host() => CompositedTransformTarget(
      link: _toolbarLink,
      child: Builder(
        builder: (context) {
          _attachStatusListener(context);
          _registrar.parent = SelectionContainer.maybeOf(context);
          return SelectionRegistrarScope(
            registrar: _registrar,
            child: DefaultSelectionStyle(
              selectionColor: Colors.transparent,
              child: CustomPaint(
                key: _hostKey,
                // The highlight must be a foreground painter: content inside
                // the selectable subtree can carry its own opaque background
                // — markdown code blocks paint a surface-colored
                // BoxDecoration, inline-code spans and table stripes draw
                // theirs as part of text rendering — and a background painter
                // is invisible wherever those cover it. Because the highlight
                // is translucent, painting it over the glyphs stays readable
                // while keeping it uniformly visible no matter what sits
                // underneath.
                foregroundPainter: UniformSelectionPainter(
                  registrar: _registrar,
                  hostKey: _hostKey,
                  color: selectionColor,
                ),
                child: widget.child,
              ),
            ),
          );
        },
      ),
    );
    // `contextMenuBuilder` is non-nullable once passed, so build the whole
    // SelectionArea in two branches rather than passing a null builder
    // (the framework dereferences it unconditionally when it is provided).
    if (quoteScope == null) {
      return SelectionArea(child: host());
    }
    return SelectionArea(
      contextMenuBuilder: (menuContext, selectableRegionState) {
        // The floating drag-selection chip is redundant once the context
        // menu is open; drop it so the two never overlap.
        _removeQuoteBubble();
        final buttonItems = <ContextMenuButtonItem>[
          for (final item in selectableRegionState.contextMenuButtonItems)
            // The framework copy item concatenates leaf texts with no line
            // separators, so a cross-line selection copies as one glued
            // string. Replace its handler with the registrar's
            // geometry-aware plain text — verbatim, never the quote
            // normalization: copying code must preserve blank lines and
            // whitespace. Kind and label stay the framework's, and the
            // post-copy UX mirrors the platform behavior of the original
            // item. (Keyboard copy shortcuts go through the framework's
            // internal SelectableRegion action and cannot be intercepted
            // from here — a known framework-level limitation.)
            if (item.type == ContextMenuButtonType.copy)
              item.copyWith(
                onPressed: () {
                  final text = _registrar.selectedPlainText();
                  if (text.isNotEmpty) {
                    Clipboard.setData(ClipboardData(text: text));
                  }
                  switch (defaultTargetPlatform) {
                    case TargetPlatform.android:
                    case TargetPlatform.fuchsia:
                      selectableRegionState.clearSelection();
                    case TargetPlatform.iOS:
                      selectableRegionState.hideToolbar(false);
                    case TargetPlatform.linux:
                    case TargetPlatform.macOS:
                    case TargetPlatform.windows:
                      selectableRegionState.hideToolbar();
                  }
                },
              )
            else
              item,
        ];
        // Only offer 引用 when there is a non-empty selection. The
        // selection cannot change while this toolbar is up, so reading
        // it once at build time is safe.
        final selectedText = normalizeQuotedSelection(
          _registrar.selectedPlainText(),
        );
        if (selectedText.isNotEmpty) {
          buttonItems.add(
            ContextMenuButtonItem(
              label: '引用',
              onPressed: () {
                quoteScope.handleQuote(
                  selectedText,
                  target: _quoteSource?.target,
                );
                selectableRegionState.hideToolbar();
              },
            ),
          );
        }
        return AdaptiveTextSelectionToolbar.buttonItems(
          buttonItems: buttonItems,
          anchors: selectableRegionState.contextMenuAnchors,
        );
      },
      child: host(),
    );
  }
}

/// A [SelectionRegistrar] that forwards registrations to the parent registrar
/// while keeping the registered [Selectable]s observable to a repaint layer.
///
/// Note: `Selectable.value` only updates when the selection itself changes —
/// the framework does not recompute a selectable's `selectionRects` when its
/// paragraph relayouts with the same selection endpoints. A selection that
/// survives a relayout may therefore paint stale geometry until the next
/// selection event; the enclosing `SelectableRegion`'s own reported geometry
/// shares this limitation.
/// Normalizes raw selected text for a quote insertion: trims trailing
/// whitespace per line, drops leading/trailing blank lines, and collapses
/// runs of 3+ newlines into a single blank line.
String normalizeQuotedSelection(String raw) {
  final lines = raw.split('\n').map((line) => line.trimRight()).toList();
  while (lines.isNotEmpty && lines.first.trim().isEmpty) {
    lines.removeAt(0);
  }
  while (lines.isNotEmpty && lines.last.trim().isEmpty) {
    lines.removeLast();
  }
  return lines.join('\n').replaceAll(RegExp('\n{3,}'), '\n\n').trim();
}

/// The floating 「引用」 chip shown above a finalized mouse selection.
///
/// Rendered inside the app overlay, anchored next to the selection end. Using
/// the same adaptive desktop text-selection toolbar widget as the right-click
/// menu keeps the visual language consistent with the platform's copy/select
/// all affordances.
class _QuoteBubble extends StatelessWidget {
  const _QuoteBubble({required this.onQuote});

  final VoidCallback onQuote;

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    // A small desktop-style chip, intentionally not the adaptive text
    // selection toolbar: that widget is hard-wired to full-screen layout
    // constraints and fixed widths, which does not fit the free-floating
    // bubble use case.
    return Material(
      color: Colors.transparent,
      child: Container(
        decoration: ShapeDecoration(
          color: theme.colors.secondary,
          shape: RoundedRectangleBorder(
            side: BorderSide(color: context.visualTokens.borderSubtle),
            borderRadius: BorderRadius.circular(8),
          ),
          shadows: const [
            BoxShadow(
              color: Color(0x33000000),
              blurRadius: 8,
              offset: Offset(0, 2),
            ),
          ],
        ),
        child: InkWell(
          customBorder: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
          ),
          onTap: onQuote,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            child: Text(
              '引用',
              style: theme.typography.body.sm.copyWith(
                color: theme.colors.foreground,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class UniformSelectionRegistrar extends ChangeNotifier
    implements SelectionRegistrar {
  SelectionRegistrar? _parent;
  final List<Selectable> _selectables = <Selectable>[];
  bool _disposed = false;

  /// The selectables currently registered through this registrar, in
  /// registration order.
  List<Selectable> get selectables => UnmodifiableListView(_selectables);

  /// The upstream registrar (the enclosing `SelectableRegion`'s delegate)
  /// that registered selectables are forwarded to.
  SelectionRegistrar? get parent => _parent;

  set parent(SelectionRegistrar? registrar) {
    if (_parent == registrar) {
      return;
    }
    for (final selectable in _selectables) {
      _parent?.remove(selectable);
      registrar?.add(selectable);
    }
    _parent = registrar;
  }

  @override
  void add(Selectable selectable) {
    if (_selectables.contains(selectable)) {
      return;
    }
    _selectables.add(selectable);
    selectable.addListener(_notify);
    _parent?.add(selectable);
    _notify();
  }

  @override
  void remove(Selectable selectable) {
    selectable.removeListener(_notify);
    _selectables.remove(selectable);
    _parent?.remove(selectable);
    _notify();
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  /// Test hook: when true, [selectedPlainText] reports empty regardless of
  /// the actual selection, simulating the transient empty notifications
  /// rebuilds produce.
  @visibleForTesting
  bool debugSimulateTransientEmpty = false;

  /// Test hook: force a registrar notification cycle.
  @visibleForTesting
  void notifyNow() => _notify();

  /// The currently selected plain text across all registered selectables,
  /// joined in registration order, or an empty string when nothing is
  /// selected.
  ///
  /// The framework concatenates leaf texts with no separator at all, so a
  /// cross-line selection pastes as one glued string. Joining blindly with
  /// '\n' is equally wrong: leaves that sit side by side on one visual line
  /// (inline runs split across widgets) would be torn apart. Instead the
  /// join is geometry-aware — a '\n' is inserted between two adjacent
  /// fragments only when the later fragment's first selection rect sits
  /// clearly below the earlier fragment's last one (vertical centers more
  /// than 1px apart, in global coordinates). A leaf whose selection rects
  /// are empty — the framework genuinely drops those events, see
  /// [healedSelectionRects] — falls back to its bounding boxes; a leaf with
  /// no geometry at all is treated conservatively as block-level content
  /// and newline-separated.
  String selectedPlainText() {
    if (debugSimulateTransientEmpty) {
      return '';
    }
    final buffer = StringBuffer();
    double? previousEndCenterY;
    var hasPrevious = false;
    for (final selectable in _selectables) {
      final content = selectable.getSelectedContent();
      if (content == null || content.plainText.isEmpty) {
        continue;
      }
      final rects = _globalSelectionRects(selectable);
      final startCenterY = rects.isEmpty ? null : rects.first.center.dy;
      if (hasPrevious) {
        final newline =
            previousEndCenterY == null ||
            startCenterY == null ||
            startCenterY - previousEndCenterY > 1.0;
        if (newline) {
          buffer.write('\n');
        }
      }
      buffer.write(content.plainText);
      previousEndCenterY = rects.isEmpty ? null : rects.last.center.dy;
      hasPrevious = true;
    }
    return buffer.toString();
  }

  /// The leaf's selection rects in global coordinates, falling back to its
  /// bounding boxes when the framework left `selectionRects` empty for a
  /// covered leaf. Empty when the leaf exposes no geometry at all.
  static List<Rect> _globalSelectionRects(Selectable selectable) {
    final Matrix4 transform;
    try {
      transform = selectable.getTransformTo(null);
    } catch (_) {
      // Registrar notifications fire synchronously, including mid-unmount
      // sweeps where a leaf's render object is already detached but not yet
      // disposed (the framework itself guards pushHandleLayers against the
      // same window). getTransformTo asserts attached in debug builds, so
      // treat that leaf as geometry-less: the conservative newline fallback
      // applies until it unregisters a moment later.
      return const [];
    }
    final local = selectable.value.selectionRects.isNotEmpty
        ? selectable.value.selectionRects
        : selectable.boundingBoxes;
    return [
      for (final rect in local) MatrixUtils.transformRect(transform, rect),
    ];
  }

  @override
  void dispose() {
    for (final selectable in _selectables) {
      selectable.removeListener(_notify);
    }
    _selectables.clear();
    _disposed = true;
    super.dispose();
  }
}

/// Paints the selection highlight of every [Selectable] registered with
/// [registrar] at uniform per-line height; see [uniformLineHeightRects].
class UniformSelectionPainter extends CustomPainter {
  UniformSelectionPainter({
    required this.registrar,
    required this.hostKey,
    required this.color,
  }) : super(repaint: registrar);

  final UniformSelectionRegistrar registrar;
  final GlobalKey hostKey;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final host = hostKey.currentContext?.findRenderObject();
    if (host is! RenderBox) {
      return;
    }
    final paint = Paint()..color = color;
    final span = _selectionSpanInGlobal();
    final hostRects = <Rect>[];
    for (final selectable in registrar.selectables) {
      final rects = healedSelectionRects(
        selectable,
        spanTop: span?.top,
        spanBottom: span?.bottom,
      );
      if (rects.isEmpty) {
        continue;
      }
      final transform = selectable.getTransformTo(host);
      hostRects.addAll([
        for (final rect in rects) MatrixUtils.transformRect(transform, rect),
      ]);
    }
    final uniformRects = stitchHorizontalSelectionGaps(
      uniformLineHeightRects(hostRects),
    );
    for (final rect in uniformRects) {
      canvas.drawRect(rect, paint);
    }
  }

  /// The vertical extent of the enclosing region's selection, in global
  /// coordinates, or null when there is no usable selection geometry.
  ///
  /// The geometry's start/end points sit at the baselines of the selected
  /// edge lines, so a leaf strictly between them is fully inside.
  ({double top, double bottom})? _selectionSpanInGlobal() {
    final parent = registrar.parent;
    if (parent is! SelectionContainerDelegate) {
      return null;
    }
    final geometry = parent.value;
    if (geometry.status != SelectionStatus.uncollapsed ||
        geometry.startSelectionPoint == null ||
        geometry.endSelectionPoint == null) {
      return null;
    }
    final transform = parent.getTransformTo(null);
    final start = MatrixUtils.transformPoint(
      transform,
      geometry.startSelectionPoint!.localPosition,
    );
    final end = MatrixUtils.transformPoint(
      transform,
      geometry.endSelectionPoint!.localPosition,
    );
    return (
      top: math.min(start.dy, end.dy),
      bottom: math.max(start.dy, end.dy),
    );
  }

  @override
  bool shouldRepaint(UniformSelectionPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.registrar != registrar;
}

/// Returns the rects [selectable] should highlight, healing leaves whose
/// selection events were dropped by the framework.
///
/// A leaf normally reports its coverage through
/// `SelectionGeometry.selectionRects`. The framework can leave that empty for
/// a leaf that sits inside the selection — for example when a paragraph
/// rebuilds and re-registers its fragments mid-drag and the merge lands
/// outside the tracked selection indices — producing an unhighlighted hole.
/// A leaf whose bounds lie strictly inside [spanTop]..[spanBottom] (the
/// baselines of the selected edge lines, in global coordinates) is fully
/// selected by construction, so its [Selectable.boundingBoxes] are returned
/// instead. `boundingBoxes` are already `.max`-height, which
/// [uniformLineHeightRects] keeps.
///
/// The heal is best-effort: the span comes from the region delegate's cached
/// geometry, which can lag a selection clear by a frame, and a partially
/// covered edge leaf cannot be reconstructed, so it is deliberately skipped.
List<Rect> healedSelectionRects(
  Selectable selectable, {
  double? spanTop,
  double? spanBottom,
}) {
  final rects = selectable.value.selectionRects;
  if (rects.isNotEmpty || spanTop == null || spanBottom == null) {
    return rects;
  }
  final boxes = selectable.boundingBoxes;
  if (boxes.isEmpty) {
    return rects;
  }
  final transform = selectable.getTransformTo(null);
  for (final box in boxes) {
    final rect = MatrixUtils.transformRect(transform, box);
    if (rect.top <= spanTop || rect.bottom >= spanBottom) {
      return rects;
    }
  }
  return boxes;
}

/// Bridges narrow horizontal holes between selection boxes on the same visual
/// line. Inline markdown code uses non-selectable `WidgetSpan` spacers for
/// horizontal padding; without this bridge those implementation details show
/// through as selection holes. The small limit deliberately does not bridge
/// columns, indentation, or other real layout gaps.
List<Rect> stitchHorizontalSelectionGaps(
  List<Rect> rects, {
  double maximumGap = 16,
}) {
  if (rects.length < 2) {
    return rects;
  }
  final ordered = List<Rect>.of(rects)
    ..sort((a, b) {
      final vertical = a.top.compareTo(b.top);
      return vertical != 0 ? vertical : a.left.compareTo(b.left);
    });
  final result = List<Rect>.of(rects);
  for (var i = 0; i < ordered.length; i++) {
    for (var j = i + 1; j < ordered.length; j++) {
      final a = ordered[i];
      final b = ordered[j];
      if (b.top >= a.bottom) {
        break;
      }
      final overlap = math.min(a.bottom, b.bottom) - math.max(a.top, b.top);
      if (overlap <= math.min(a.height, b.height) / 2) {
        continue;
      }
      final gap = b.left - a.right;
      if (gap > 0 && gap <= maximumGap) {
        result.add(
          Rect.fromLTRB(
            a.right,
            math.max(a.top, b.top),
            b.left,
            math.min(a.bottom, b.bottom),
          ),
        );
      }
    }
  }
  return result;
}

/// Lifts each box in [rects] to the tallest box on its visual line.
///
/// `getBoxesForSelection` emits tight per-run boxes, so runs with different
/// font metrics on one line produce different heights. Boxes whose vertical
/// ranges overlap by more than half their own height are treated as the same
/// line and expanded to that line's outermost top and bottom.
List<Rect> uniformLineHeightRects(List<Rect> rects) {
  if (rects.length < 2) {
    return rects;
  }
  final order = [for (var i = 0; i < rects.length; i++) i]
    ..sort((a, b) => rects[a].top.compareTo(rects[b].top));
  final lineTops = List<double>.filled(rects.length, 0);
  final lineBottoms = List<double>.filled(rects.length, 0);
  final line = <int>[];
  var lineTop = 0.0;
  var lineBottom = 0.0;
  void flush() {
    for (final i in line) {
      lineTops[i] = lineTop;
      lineBottoms[i] = lineBottom;
    }
    line.clear();
  }

  for (final i in order) {
    final rect = rects[i];
    final startsNewLine =
        line.isNotEmpty &&
        lineBottom - rect.top <= (rect.bottom - rect.top) / 2;
    if (startsNewLine) {
      flush();
    }
    if (startsNewLine || line.isEmpty) {
      lineTop = rect.top;
      lineBottom = rect.bottom;
    } else {
      lineTop = math.min(lineTop, rect.top);
      lineBottom = math.max(lineBottom, rect.bottom);
    }
    line.add(i);
  }
  flush();
  return [
    for (var i = 0; i < rects.length; i++)
      Rect.fromLTRB(rects[i].left, lineTops[i], rects[i].right, lineBottoms[i]),
  ];
}
