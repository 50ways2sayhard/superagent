import 'dart:collection';

import 'package:flutter/widgets.dart';

import '../../../../core/theme/app_theme.dart';

import '../../../../core/models/composer_reply_target.dart';
import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/markdown_message_body.dart';
import '../../state/code_review_card_parser.dart';
import 'control_action_receipt_strip.dart';
import 'control_proposal_card.dart';
import 'inline_code_review_card.dart';
import 'inline_plan_card.dart';
import 'inline_plan_notice_card.dart';
import 'inline_question_card.dart';
import 'inline_task_card.dart';
import 'ui_action_chip_bar.dart';

/// Shared rendering context passed to [CardRendererRegistry] when dispatching
/// structured card payloads inside [ConversationBubble].
class ConversationCardContext {
  final ConversationItemView item;
  final ComposerReplyTarget? quoteTarget;
  final bool planCardSuperseded;
  final Widget Function(Widget body) wrapQuoteSource;

  const ConversationCardContext({
    required this.item,
    this.quoteTarget,
    this.planCardSuperseded = false,
    required this.wrapQuoteSource,
  });
}

/// Polymorphic card dispatcher for [ConversationBubble] (ADR-0004), replacing
/// inline monolithic branches across task/plan/question/proposal/receipt/link cards.
abstract final class CardRendererRegistry {
  static const int _maxReviewCacheEntries = 64;

  static final LinkedHashMap<String, ParsedCodeReviewCard?> _reviewCache =
      LinkedHashMap<String, ParsedCodeReviewCard?>();
  static int _reviewParseCount = 0;

  @visibleForTesting
  static int get reviewCacheCapacity => _maxReviewCacheEntries;

  @visibleForTesting
  static int get reviewCacheLength => _reviewCache.length;

  @visibleForTesting
  static int get reviewParseCount => _reviewParseCount;

  @visibleForTesting
  static void resetReviewCacheForTest() {
    _reviewCache.clear();
    _reviewParseCount = 0;
  }

  static ParsedCodeReviewCard? _parseReviewCached(String text) {
    if (text.isEmpty || !text.contains('```')) {
      return null;
    }
    if (_reviewCache.containsKey(text)) {
      final cached = _reviewCache.remove(text);
      _reviewCache[text] = cached;
      return cached;
    }
    _reviewParseCount++;
    final parsed = parseCodeReviewCard(text);
    _reviewCache[text] = parsed;
    while (_reviewCache.length > _maxReviewCacheEntries) {
      _reviewCache.remove(_reviewCache.keys.first);
    }
    return parsed;
  }

  static bool hasPrimaryStructuredCard(ConversationItemView item) =>
      item.taskCard != null ||
      item.taskCards.isNotEmpty ||
      item.planNotice != null ||
      item.planCard != null ||
      item.questionCard != null ||
      (!item.isPerson && _parseReviewCached(item.text) != null);

  static Widget? buildPrimaryBody(
    BuildContext context,
    ConversationCardContext ctx,
  ) {
    final item = ctx.item;
    if (item.taskCards.length > 1) {
      final theme = context.theme;
      final tokens = context.visualTokens;
      return Column(
        key: Key('shell.conversation.taskCardsGroup.${item.id}'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (item.text.trim().isNotEmpty) ...[
            ctx.wrapQuoteSource(
              MarkdownMessageBody(
                data: item.text,
                style: theme.typography.body.sm.copyWith(
                  fontSize: 14,
                  height: 1.55,
                  color: tokens.textPrimary,
                ),
              ),
            ),
            const SizedBox(height: 8),
          ],
          for (var i = 0; i < item.taskCards.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            InlineTaskCard(
              card: item.taskCards[i],
              quoteTarget: ctx.quoteTarget,
            ),
          ],
        ],
      );
    }
    if (item.taskCards.length == 1) {
      return InlineTaskCard(
        card: item.taskCards.first,
        quoteTarget: ctx.quoteTarget,
      );
    }
    if (item.taskCard != null) {
      return InlineTaskCard(card: item.taskCard!, quoteTarget: ctx.quoteTarget);
    }
    if (item.questionCard != null) {
      return InlineQuestionCard(card: item.questionCard!);
    }
    if (item.planNotice != null) {
      return InlinePlanNoticeCard(
        notice: item.planNotice!,
        superseded: ctx.planCardSuperseded,
      );
    }
    if (!item.isPerson) {
      final reviewCard = _parseReviewCached(item.text);
      if (reviewCard != null) {
        return InlineCodeReviewCard(
          messageId: item.id,
          item: item,
          review: reviewCard,
        );
      }
    }
    return null;
  }

  static List<Widget> buildTrailingAttachments(
    BuildContext context,
    ConversationCardContext ctx,
  ) {
    final item = ctx.item;
    return [
      if (item.planCard != null) ...[
        const SizedBox(height: 10),
        InlinePlanCard(
          card: item.planCard!,
          superseded: ctx.planCardSuperseded,
        ),
      ],
      if (item.allProposalCards.isNotEmpty)
        for (final proposal in item.allProposalCards) ...[
          const SizedBox(height: 10),
          ControlProposalCard(card: proposal),
        ],
      if (item.actionReceipts.isNotEmpty) ...[
        const SizedBox(height: 8),
        for (var i = 0; i < item.actionReceipts.length; i++) ...[
          if (i > 0) const SizedBox(height: 6),
          ControlActionReceiptStrip(
            messageId: item.id,
            index: i,
            receipt: item.actionReceipts[i],
          ),
        ],
      ],
      if (item.uiLinks.isNotEmpty && item.planNotice == null) ...[
        const SizedBox(height: 8),
        UiActionChipBar(messageId: item.id, links: item.uiLinks),
      ],
    ];
  }
}
