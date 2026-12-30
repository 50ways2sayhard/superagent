import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../theme/app_visual_tokens.dart';

/// Enforces a minimum pointer target size (defaulting to
/// [AppVisualTokens.minTargetSize], 24x24 logical px, per WCAG 2.2 SC 2.5.8
/// Target Size (Minimum) and Technique C42) while keeping compact visual
/// children centered inside the hit area.
///
/// Preserves incoming minimum constraints (such as `CrossAxisAlignment.stretch`
/// or `Expanded`) when laying out [child], so full-width rows and stretched
/// buttons do not shrink while compact icons and pills stay visually tight and
/// centered inside the minimum bounding box.
///
/// Uses [HitTestBehavior.opaque] by default so the full minimum bounding box
/// captures pointer events for enclosing gesture detectors, ink wells, and
/// semantics.
class MinTargetBox extends StatelessWidget {
  final Widget child;
  final double minSize;
  final AlignmentGeometry alignment;
  final HitTestBehavior behavior;

  const MinTargetBox({
    super.key,
    required this.child,
    this.minSize = AppVisualTokens.minTargetSize,
    this.alignment = Alignment.center,
    this.behavior = HitTestBehavior.opaque,
  });

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: behavior,
      child: _MinTargetBoxLayout(
        minSize: minSize,
        alignment: alignment,
        child: child,
      ),
    );
  }
}

class _MinTargetBoxLayout extends SingleChildRenderObjectWidget {
  final double minSize;
  final AlignmentGeometry alignment;

  const _MinTargetBoxLayout({
    required this.minSize,
    required this.alignment,
    required super.child,
  });

  @override
  _RenderMinTargetBox createRenderObject(BuildContext context) {
    return _RenderMinTargetBox(
      minSize,
      alignment,
      Directionality.maybeOf(context) ?? TextDirection.ltr,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderMinTargetBox renderObject,
  ) {
    renderObject
      ..minSize = minSize
      ..alignment = alignment
      ..textDirection = Directionality.maybeOf(context) ?? TextDirection.ltr;
  }
}

class _RenderMinTargetBox extends RenderShiftedBox {
  _RenderMinTargetBox(this._minSize, this._alignment, this._textDirection)
    : super(null);

  double _minSize;
  double get minSize => _minSize;
  set minSize(double value) {
    if (_minSize == value) return;
    _minSize = value;
    markNeedsLayout();
  }

  AlignmentGeometry _alignment;
  AlignmentGeometry get alignment => _alignment;
  set alignment(AlignmentGeometry value) {
    if (_alignment == value) return;
    _alignment = value;
    markNeedsLayout();
  }

  TextDirection _textDirection;
  TextDirection get textDirection => _textDirection;
  set textDirection(TextDirection value) {
    if (_textDirection == value) return;
    _textDirection = value;
    markNeedsLayout();
  }

  @override
  double computeMinIntrinsicWidth(double height) {
    final childWidth = child?.getMinIntrinsicWidth(height) ?? 0.0;
    return math.max(_minSize, childWidth);
  }

  @override
  double computeMaxIntrinsicWidth(double height) {
    final childWidth = child?.getMaxIntrinsicWidth(height) ?? 0.0;
    return math.max(_minSize, childWidth);
  }

  @override
  double computeMinIntrinsicHeight(double width) {
    final childHeight = child?.getMinIntrinsicHeight(width) ?? 0.0;
    return math.max(_minSize, childHeight);
  }

  @override
  double computeMaxIntrinsicHeight(double width) {
    final childHeight = child?.getMaxIntrinsicHeight(width) ?? 0.0;
    return math.max(_minSize, childHeight);
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final currentChild = child;
    if (currentChild == null) {
      return constraints.constrain(Size(_minSize, _minSize));
    }
    final childSize = currentChild.getDryLayout(constraints);
    return constraints.constrain(
      Size(
        math.max(childSize.width, _minSize),
        math.max(childSize.height, _minSize),
      ),
    );
  }

  @override
  void performLayout() {
    final currentChild = child;
    if (currentChild == null) {
      size = constraints.constrain(Size(_minSize, _minSize));
      return;
    }
    currentChild.layout(constraints, parentUsesSize: true);
    final childSize = currentChild.size;
    size = constraints.constrain(
      Size(
        math.max(childSize.width, _minSize),
        math.max(childSize.height, _minSize),
      ),
    );
    final resolved = _alignment.resolve(_textDirection);
    final parentData = currentChild.parentData! as BoxParentData;
    parentData.offset = resolved.alongOffset(size - childSize as Offset);
  }
}
