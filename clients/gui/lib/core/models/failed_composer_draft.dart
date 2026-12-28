import 'package:equatable/equatable.dart';

import 'composer_reply_target.dart';
import 'hub_models.dart';

/// Immutable snapshot of a composer draft whose send failed, carried by a
/// channel's state (e.g. `PlansState`) until restored into the composer.
class FailedComposerDraft extends Equatable {
  final int nonce;
  final String text;
  final List<ImageAttachmentView> images;
  final ComposerReplyTarget? replyTarget;

  const FailedComposerDraft({
    required this.nonce,
    required this.text,
    this.images = const [],
    this.replyTarget,
  });

  bool get hasContent =>
      text.isNotEmpty || images.isNotEmpty || replyTarget != null;

  @override
  List<Object?> get props => [nonce, text, images, replyTarget];
}
