import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/models/composer_reply_target.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/features/shell/ui/center/workbench_composer.dart';

void main() {
  group('formatQuoteBlock', () {
    test('trims leading/trailing whitespace', () {
      expect(
        WorkbenchComposerController.formatQuoteBlock('  hello  '),
        '> hello',
      );
    });

    test('empty input yields empty string', () {
      expect(WorkbenchComposerController.formatQuoteBlock('   '), '');
      expect(WorkbenchComposerController.formatQuoteBlock(''), '');
    });

    test('multi-line input prefixes each line', () {
      expect(
        WorkbenchComposerController.formatQuoteBlock('a\nb\nc'),
        '> a\n> b\n> c',
      );
    });

    test('blank lines collapse to bare > and 3+ newlines fold to 2', () {
      expect(
        WorkbenchComposerController.formatQuoteBlock('a\n\n\n\nb'),
        '> a\n>\n> b',
      );
    });

    test('whitespace-only lines become bare >', () {
      expect(
        WorkbenchComposerController.formatQuoteBlock('a\n   \nb'),
        '> a\n>\n> b',
      );
    });

    test('existing markdown symbols are preserved verbatim', () {
      expect(
        WorkbenchComposerController.formatQuoteBlock('> quoted\n**bold**'),
        '> > quoted\n> **bold**',
      );
    });
  });

  group('insertQuoteAtCaret', () {
    late WorkbenchComposerController controller;

    setUp(() {
      controller = WorkbenchComposerController();
    });

    tearDown(() {
      controller.dispose();
    });

    test('empty draft: inserts quote block, caret at end, focus requested', () {
      controller.insertQuoteAtCaret('hello');
      expect(controller.textController.text, '> hello\n');
      expect(
        controller.textController.selection.baseOffset,
        '> hello\n'.length,
      );
      expect(controller.draftFor('router'), '> hello\n');
      expect(controller.consumeFocusRequest(), isTrue);
    });

    test('blank selection is a no-op', () {
      controller.insertQuoteAtCaret('   ');
      expect(controller.textController.text, '');
    });

    test(
      'non-empty draft caret in middle: inserts at caret with separators',
      () {
        controller.textController.value = const TextEditingValue(
          text: 'beforeafter',
          selection: TextSelection.collapsed(offset: 6),
        );
        controller.insertQuoteAtCaret('quoted');
        expect(controller.textController.text, 'before\n\n> quoted\n\nafter');
        final caret = controller.textController.selection.baseOffset;
        expect(caret, 'before\n\n> quoted\n\n'.length);
      },
    );

    test('caret at line start does not get extra leading newlines', () {
      controller.textController.value = const TextEditingValue(
        text: 'line1\nrest',
        selection: TextSelection.collapsed(offset: 6),
      );
      controller.insertQuoteAtCaret('q');
      expect(controller.textController.text, 'line1\n> q\n\nrest');
    });

    test('caret at end of draft', () {
      controller.textController.value = const TextEditingValue(
        text: 'tail',
        selection: TextSelection.collapsed(offset: 4),
      );
      controller.insertQuoteAtCaret('q');
      expect(controller.textController.text, 'tail\n\n> q\n\n');
      expect(
        controller.textController.selection.baseOffset,
        'tail\n\n> q\n\n'.length,
      );
    });

    test('multi-line selection inserts as multi-line quote block', () {
      controller.insertQuoteAtCaret('line a\nline b\n\nline c');
      expect(
        controller.textController.text,
        '> line a\n> line b\n>\n> line c\n',
      );
    });

    test('replacing a selection removes the selected text', () {
      controller.textController.value = const TextEditingValue(
        text: 'abcXYZdef',
        selection: TextSelection(baseOffset: 3, extentOffset: 6),
      );
      controller.insertQuoteAtCaret('q');
      expect(controller.textController.text, 'abc\n\n> q\n\ndef');
    });

    test('draft is synced for the current session', () {
      controller.switchSession('ticket-1');
      controller.insertQuoteAtCaret('hello');
      expect(controller.draftFor('ticket-1'), '> hello\n');
      expect(controller.draftFor('router'), '');
    });
  });

  group('insertFileQuote', () {
    late WorkbenchComposerController controller;

    setUp(() {
      controller = WorkbenchComposerController();
    });

    tearDown(() {
      controller.dispose();
    });

    test('empty draft: mention line stays outside the quote block', () {
      controller.insertFileQuote(
        mentionLine: '@api-core @file:src/hub.ts',
        quoteText: 'hello\nworld',
      );
      expect(
        controller.textController.text,
        '@api-core @file:src/hub.ts\n\n> hello\n> world\n',
      );
      expect(
        controller.textController.selection.baseOffset,
        controller.textController.text.length,
      );
    });

    test('replacing a selection preserves surrounding draft text', () {
      controller.textController.value = const TextEditingValue(
        text: 'beforeXYZafter',
        selection: TextSelection(baseOffset: 6, extentOffset: 9),
      );
      controller.insertFileQuote(
        mentionLine: '@api-core @file:src/hub.ts',
        quoteText: 'evidence',
      );
      expect(
        controller.textController.text,
        'before\n\n@api-core @file:src/hub.ts\n\n> evidence\n\nafter',
      );
    });

    test('blank quote is a no-op', () {
      controller.insertFileQuote(
        mentionLine: '@api-core @file:src/hub.ts',
        quoteText: '   ',
      );
      expect(controller.textController.text, '');
    });
  });

  group('session switching with images and reply targets', () {
    late WorkbenchComposerController controller;

    setUp(() {
      controller = WorkbenchComposerController();
    });

    tearDown(() {
      controller.dispose();
    });

    test('switchSession saves and restores text, staged images, and reply target per session', () {
      final imgA = ImageAttachmentView.fromBytes(
        Uint8List.fromList([1, 2, 3, 4]),
        'image/png',
      );
      final imgB = ImageAttachmentView.fromBytes(
        Uint8List.fromList([5, 6, 7, 8, 9]),
        'image/png',
      );
      const replyA = ComposerReplyTarget(
        conversationId: 101,
        planId: 1,
        planSlug: 'plan-a',
        author: 'orchestrator',
        preview: 'Plan A bubble',
        defaultFork: false,
        isFork: false,
        jumpTargetId: 'planConv:101',
      );
      const replyB = ComposerReplyTarget(
        conversationId: 202,
        planId: 2,
        planSlug: 'plan-b',
        author: 'alice',
        preview: 'Plan B bubble',
        defaultFork: false,
        isFork: false,
        jumpTargetId: 'planConv:202',
      );

      controller.switchSession('plan:1');
      controller.textController.text = 'Draft for plan 1';
      controller.addStagedImages([imgA]);
      controller.selectReplyTarget(replyA);

      controller.switchSession('plan:2');
      expect(controller.textController.text, '');
      expect(controller.stagedImages, isEmpty);
      expect(controller.replyTarget, isNull);
      expect(controller.draftFor('plan:1'), 'Draft for plan 1');
      expect(controller.stagedImagesFor('plan:1'), [imgA]);
      expect(controller.replyTargetFor('plan:1'), replyA);

      controller.textController.text = 'Draft for plan 2';
      controller.addStagedImages([imgB]);
      controller.selectReplyTarget(replyB);

      controller.switchSession('plan:1');
      expect(controller.textController.text, 'Draft for plan 1');
      expect(controller.stagedImages, [imgA]);
      expect(controller.replyTarget, replyA);

      controller.switchSession('plan:2');
      expect(controller.textController.text, 'Draft for plan 2');
      expect(controller.stagedImages, [imgB]);
      expect(controller.replyTarget, replyB);
    });

    test(
      'clearStagedImages removes cached image payloads for a session slot',
      () {
        final img = ImageAttachmentView.fromBytes(
          Uint8List.fromList([9, 8, 7]),
          'image/png',
        );
        controller.switchSession('plan:10');
        controller.addStagedImages([img]);
        expect(controller.stagedImages, [img]);

        controller.clearStagedImages();
        expect(controller.stagedImages, isEmpty);
        expect(controller.stagedImagesFor('plan:10'), isEmpty);

        // Switching away and back does not resurrect cleared images.
        controller.switchSession('router');
        controller.switchSession('plan:10');
        expect(controller.stagedImages, isEmpty);
      },
    );

    test('removeStagedImageAt removes only the targeted image', () {
      final img1 = ImageAttachmentView.fromBytes(
        Uint8List.fromList([1]),
        'image/png',
      );
      final img2 = ImageAttachmentView.fromBytes(
        Uint8List.fromList([2, 3]),
        'image/png',
      );
      controller.addStagedImages([img1, img2]);
      controller.removeStagedImageAt(0);
      expect(controller.stagedImages, [img2]);

      controller.switchSession('plan:99');
      controller.switchSession('router');
      expect(controller.stagedImages, [img2]);
    });
  });
}
