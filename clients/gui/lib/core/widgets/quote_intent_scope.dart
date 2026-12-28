import 'package:flutter/widgets.dart';

import '../models/composer_reply_target.dart';

/// Carries a "quote selected text" intent down the widget tree.
///
/// Deeply nested selectable message bubbles can look up this scope (captured
/// at build time) to offer a "引用" action that hands the selected text back
/// to the composer, without threading callbacks through every layer.
class QuoteIntentScope extends InheritedWidget {
  const QuoteIntentScope({
    super.key,
    required this.handleQuote,
    required super.child,
  });

  /// Receives the normalized selected text to insert into the composer
  /// draft. When the quoted content belongs to a structured conversation
  /// message, [target] carries the reply target of the source message so the
  /// sent message is a proper reply (like the per-bubble reply button), not
  /// just pasted quote text.
  final void Function(String selectedText, {ComposerReplyTarget? target})
  handleQuote;

  static QuoteIntentScope? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<QuoteIntentScope>();
  }

  @override
  bool updateShouldNotify(QuoteIntentScope oldWidget) =>
      handleQuote != oldWidget.handleQuote;
}

/// Marks the selectable content below it as belonging to a structured
/// conversation message, carrying the [ComposerReplyTarget] a "引用" action
/// should reply to. Bubbles that already know how their whole-message reply
/// is wired simply wrap their selectable body with this scope; plain/ambient
/// selectable text without a scope falls back to text-only quoting.
class QuoteSourceScope extends InheritedWidget {
  const QuoteSourceScope({
    super.key,
    required this.target,
    required super.child,
  });

  final ComposerReplyTarget target;

  static QuoteSourceScope? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<QuoteSourceScope>();
  }

  @override
  bool updateShouldNotify(QuoteSourceScope oldWidget) =>
      target != oldWidget.target;
}
