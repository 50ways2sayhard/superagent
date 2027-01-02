import 'dart:async';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart' show XFile;
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/models/hub_models.dart';
import '../../../../core/ui_labels.dart';
import '../../../../core/widgets/accessible_popover.dart';
import '../../../../core/platform/directory_picker.dart';
import '../../../../core/platform/image_picker.dart';
import '../../../../core/platform/pasteboard_images.dart';
import '../../../../core/platform/transcript_saver.dart';
import '../../../connect/state/connection_bloc.dart';
import '../../../conversation/ui/export_transcript_dialog.dart';
import '../../../git_diff/state/review_comment.dart';
import '../../../governance/state/governance_bloc.dart';
import '../../../main_session/state/main_session_bloc.dart';
import '../../../plans/state/plans_bloc.dart';
import '../../../tickets/state/ticket_board_cubit.dart';
import '../../../tickets/state/ticket_detail_bloc.dart';
import '../../../tickets/ui/detail/checkpoint_rewind_dialog.dart';
import '../../../tickets/ui/shared/ticket_actions.dart';
import '../../state/right_dock_cubit.dart';
import 'project_mention.dart';
import '../../../../core/models/composer_reply_target.dart';
import '../../../../core/models/failed_composer_draft.dart';
import '../../../conversation/ui/telegram_widgets.dart';
import 'composer_mentions.dart';
import 'composer_routing_bar.dart';
import 'composer_session_controls.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/app_tooltip.dart';
import '../../../../core/widgets/completion_popup.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/live_status_region.dart';
import '../../../../core/widgets/message_image_thumbnails.dart';
import '../../../../core/widgets/modal_overlay_shell.dart';
import '../../../../core/platform/system_fonts.dart';

/// Holds composer draft state across section switches (so prefill/focus from
/// `ProjectsStage` survives mounting `WorkbenchComposer`) and exposes the
/// current Telegram-style reply target.
class WorkbenchComposerController extends ChangeNotifier {
  static const int maxPromptHistory = 50;

  final Map<String, TextEditingController> _textControllers = {};
  final Map<String, VoidCallback> _textControllerListeners = {};
  final Map<String, String> _lastObservedTextBySession = {};
  final Map<String, TextSelection> _lastObservedSelectionBySession = {};
  final Map<String, List<ImageAttachmentView>> _stagedImagesBySession = {};
  final Map<String, ComposerReplyTarget?> _replyTargetsBySession = {};
  final Map<String, int> _consumedFailedDraftNonceBySession = {};
  final Map<String, List<String>> _promptHistoryBySession = {};
  final Map<String, int> _historyIndexBySession = {};
  final Map<String, String> _stashedDraftBySession = {};
  final Map<String, bool> _historySelectionUntouchedBySession = {};
  final Map<String, SessionPermissionOption> _permissionBySession = {};
  final Map<String, String?> _effortBySession = {};
  final Set<String> _permissionTouchedBySession = {};
  final Set<String> _effortTouchedBySession = {};
  final Map<String, String?> _replyOverrideTicketIdBySession = {};
  final Map<String, SessionPermissionOption?> _stashedPermissionBySession = {};
  final Map<String, String?> _stashedEffortBySession = {};
  final Map<String, bool> _stashedPermissionTouchedBySession = {};
  final Map<String, bool> _stashedEffortTouchedBySession = {};
  SessionOverridePayload _lastSubmissionOverrides =
      SessionOverridePayload.empty;
  String _currentSessionId = 'router';
  List<ImageAttachmentView> _stagedImages = <ImageAttachmentView>[];
  ComposerReplyTarget? _replyTarget;
  bool _pendingFocusRequest = false;
  bool _pendingPrefillReset = false;
  bool _applyingHistory = false;

  WorkbenchComposerController() {
    _ensureTextController('router');
  }

  TextEditingController _ensureTextController(String sessionId) {
    final existing = _textControllers[sessionId];
    if (existing != null) return existing;
    final ctrl = TextEditingController();
    _lastObservedTextBySession[sessionId] = ctrl.text;
    _lastObservedSelectionBySession[sessionId] = ctrl.selection;
    void listener() => _onSessionTextChanged(sessionId, ctrl);
    ctrl.addListener(listener);
    _textControllers[sessionId] = ctrl;
    _textControllerListeners[sessionId] = listener;
    return ctrl;
  }

  void _onSessionTextChanged(String sessionId, TextEditingController ctrl) {
    final text = ctrl.text;
    final selection = ctrl.selection;
    final prevText = _lastObservedTextBySession[sessionId] ?? '';
    final prevSelection = _lastObservedSelectionBySession[sessionId];
    _lastObservedTextBySession[sessionId] = text;
    _lastObservedSelectionBySession[sessionId] = selection;
    if (_applyingHistory) return;
    if (text != prevText) {
      resetHistoryNavigation(sessionId: sessionId);
    } else if (selection != prevSelection &&
        _historySelectionUntouchedBySession[sessionId] == true) {
      _historySelectionUntouchedBySession.remove(sessionId);
    }
  }

  TextEditingController get textController =>
      _ensureTextController(_currentSessionId);
  ComposerReplyTarget? get replyTarget => _replyTarget;
  String get currentSessionId => _currentSessionId;
  List<ImageAttachmentView> get stagedImages =>
      List<ImageAttachmentView>.unmodifiable(_stagedImages);
  String draftFor(String sessionId) => _textControllers[sessionId]?.text ?? '';
  List<String> promptHistoryFor(String sessionId) => List<String>.unmodifiable(
    _promptHistoryBySession[sessionId] ?? const <String>[],
  );
  bool get isNavigatingHistory =>
      _historyIndexBySession.containsKey(_currentSessionId);

  /// True while actively cycling through recalled history entries without any
  /// manual text edit or manual caret movement since the last recall, allowing
  /// symmetric Up/Down cycling across multiline entries.
  bool get canCycleHistoryDirectly =>
      isNavigatingHistory &&
      _historySelectionUntouchedBySession[_currentSessionId] == true;
  List<ImageAttachmentView> stagedImagesFor(String sessionId) =>
      List<ImageAttachmentView>.unmodifiable(
        sessionId == _currentSessionId
            ? _stagedImages
            : (_stagedImagesBySession[sessionId] ?? const []),
      );
  ComposerReplyTarget? replyTargetFor(String sessionId) =>
      sessionId == _currentSessionId
      ? _replyTarget
      : _replyTargetsBySession[sessionId];

  SessionPermissionOption get permissionOption =>
      _permissionBySession[_currentSessionId] ??
      SessionPermissionOption.profileDefault;

  String? get effort => _effortBySession[_currentSessionId];

  SessionPermissionOption permissionOptionFor(String sessionId) =>
      _permissionBySession[sessionId] ?? SessionPermissionOption.profileDefault;

  String? effortFor(String sessionId) => _effortBySession[sessionId];

  SessionOverridePayload get lastSubmissionOverrides =>
      _lastSubmissionOverrides;

  bool isPermissionTouched({String? sessionId}) =>
      _permissionTouchedBySession.contains(sessionId ?? _currentSessionId);

  bool isEffortTouched({String? sessionId}) =>
      _effortTouchedBySession.contains(sessionId ?? _currentSessionId);

  void setLastSubmissionOverrides(SessionOverridePayload payload) {
    _lastSubmissionOverrides = payload;
  }

  void setPermissionOption(
    SessionPermissionOption option, {
    String? sessionId,
    bool notify = true,
  }) {
    final slot = sessionId ?? _currentSessionId;
    _permissionTouchedBySession.add(slot);
    if (option == SessionPermissionOption.profileDefault) {
      _permissionBySession.remove(slot);
    } else {
      _permissionBySession[slot] = option;
    }
    if (notify) notifyListeners();
  }

  void setEffort(String? effort, {String? sessionId, bool notify = true}) {
    final slot = sessionId ?? _currentSessionId;
    _effortTouchedBySession.add(slot);
    final trimmed = effort?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      _effortBySession.remove(slot);
    } else {
      _effortBySession[slot] = trimmed;
    }
    if (notify) notifyListeners();
  }

  /// Initializes a ticket session's controls from [ticket]'s persisted
  /// overrides for whichever control the user has not yet edited in [sessionId].
  void syncSessionOverridesFromTicket(
    String sessionId,
    TicketSummary ticket, {
    bool notify = false,
  }) {
    var changed = false;
    if (!_permissionTouchedBySession.contains(sessionId)) {
      final nextPerm = permissionOptionFromTicket(ticket);
      final prevPerm =
          _permissionBySession[sessionId] ??
          SessionPermissionOption.profileDefault;
      if (prevPerm != nextPerm) {
        if (nextPerm == SessionPermissionOption.profileDefault) {
          _permissionBySession.remove(sessionId);
        } else {
          _permissionBySession[sessionId] = nextPerm;
        }
        changed = true;
      }
    }
    if (!_effortTouchedBySession.contains(sessionId)) {
      final nextEffort = ticket.effort?.trim();
      final normalizedEffort = (nextEffort == null || nextEffort.isEmpty)
          ? null
          : nextEffort;
      if (_effortBySession[sessionId] != normalizedEffort) {
        if (normalizedEffort == null) {
          _effortBySession.remove(sessionId);
        } else {
          _effortBySession[sessionId] = normalizedEffort;
        }
        changed = true;
      }
    }
    if (changed && notify) notifyListeners();
  }

  /// Synchronizes the current session's controls when switching between a
  /// new-ticket draft and a main-session reply target ticket.
  void syncReplyTargetTicket(
    TicketSummary? ticket, {
    String? sessionId,
    bool notify = false,
  }) {
    final slot = sessionId ?? _currentSessionId;
    final prevTicketId = _replyOverrideTicketIdBySession[slot];
    final nextTicketId = ticket?.id;
    if (prevTicketId != nextTicketId) {
      if (prevTicketId == null && nextTicketId != null) {
        // Entering ticket reply mode: stash the draft slot's own overrides.
        _stashedPermissionBySession[slot] = _permissionBySession[slot];
        _stashedEffortBySession[slot] = _effortBySession[slot];
        _stashedPermissionTouchedBySession[slot] = _permissionTouchedBySession
            .contains(slot);
        _stashedEffortTouchedBySession[slot] = _effortTouchedBySession.contains(
          slot,
        );
      }
      _replyOverrideTicketIdBySession[slot] = nextTicketId;
      _permissionTouchedBySession.remove(slot);
      _effortTouchedBySession.remove(slot);
      if (ticket != null) {
        syncSessionOverridesFromTicket(slot, ticket, notify: notify);
      } else {
        // Leaving ticket reply mode: restore the draft slot's own overrides.
        final stashedPerm = _stashedPermissionBySession.remove(slot);
        final stashedEffort = _stashedEffortBySession.remove(slot);
        final stashedPermTouched =
            _stashedPermissionTouchedBySession.remove(slot) ?? false;
        final stashedEffortTouched =
            _stashedEffortTouchedBySession.remove(slot) ?? false;
        if (stashedPerm == null ||
            stashedPerm == SessionPermissionOption.profileDefault) {
          _permissionBySession.remove(slot);
        } else {
          _permissionBySession[slot] = stashedPerm;
        }
        if (stashedEffort == null || stashedEffort.isEmpty) {
          _effortBySession.remove(slot);
        } else {
          _effortBySession[slot] = stashedEffort;
        }
        if (stashedPermTouched) _permissionTouchedBySession.add(slot);
        if (stashedEffortTouched) _effortTouchedBySession.add(slot);
        if (notify) notifyListeners();
      }
      return;
    }
    if (ticket != null) {
      syncSessionOverridesFromTicket(slot, ticket, notify: notify);
    }
  }

  /// Switches the active session slot, saving the outgoing staged images and
  /// reply target and activating the per-session [TextEditingController] for
  /// [nextSessionId] without mutating the outgoing session's controller.
  void switchSession(String nextSessionId, {bool notify = true}) {
    if (nextSessionId == _currentSessionId) return;
    if (_stagedImages.isNotEmpty) {
      _stagedImagesBySession[_currentSessionId] =
          List<ImageAttachmentView>.from(_stagedImages);
    } else {
      _stagedImagesBySession.remove(_currentSessionId);
    }
    if (_replyTarget != null) {
      _replyTargetsBySession[_currentSessionId] = _replyTarget;
    } else {
      _replyTargetsBySession.remove(_currentSessionId);
    }
    resetHistoryNavigation(sessionId: _currentSessionId);
    _currentSessionId = nextSessionId;
    resetHistoryNavigation(sessionId: nextSessionId);
    _ensureTextController(nextSessionId);
    _stagedImages = List<ImageAttachmentView>.from(
      _stagedImagesBySession[nextSessionId] ?? const [],
    );
    _replyTarget = _replyTargetsBySession[nextSessionId];
    _pendingPrefillReset = true;
    if (notify) notifyListeners();
  }

  void addStagedImages(
    Iterable<ImageAttachmentView> images, {
    bool notify = true,
  }) {
    final incoming = images.toList();
    if (incoming.isEmpty) return;
    _stagedImages.addAll(incoming);
    _stagedImagesBySession[_currentSessionId] = List<ImageAttachmentView>.from(
      _stagedImages,
    );
    if (notify) notifyListeners();
  }

  void removeStagedImageAt(int index, {bool notify = true}) {
    if (index < 0 || index >= _stagedImages.length) return;
    _stagedImages.removeAt(index);
    if (_stagedImages.isEmpty) {
      _stagedImagesBySession.remove(_currentSessionId);
    } else {
      _stagedImagesBySession[_currentSessionId] =
          List<ImageAttachmentView>.from(_stagedImages);
    }
    if (notify) notifyListeners();
  }

  /// Clears staged images for [sessionId] (defaults to the active session) and
  /// removes its cached base64 payloads from memory.
  void clearStagedImages({String? sessionId, bool notify = true}) {
    final slot = sessionId ?? _currentSessionId;
    final hadCached = _stagedImagesBySession.remove(slot) != null;
    var changed = hadCached;
    if (slot == _currentSessionId && _stagedImages.isNotEmpty) {
      _stagedImages.clear();
      changed = true;
    }
    if (changed && notify) notifyListeners();
  }

  void selectReplyTarget(ComposerReplyTarget target, {bool notify = true}) {
    _replyTarget = target;
    _replyTargetsBySession[_currentSessionId] = target;
    _pendingFocusRequest = true;
    if (notify) notifyListeners();
  }

  bool hasConsumedFailedDraft(String sessionId, int nonce) =>
      nonce > 0 && _consumedFailedDraftNonceBySession[sessionId] == nonce;

  void markFailedDraftConsumed(String sessionId, int nonce) {
    if (nonce > 0) {
      _consumedFailedDraftNonceBySession[sessionId] = nonce;
    }
  }

  void toggleReplyMode() {
    final current = _replyTarget;
    if (current == null || current.ticketId == null) return;
    _replyTarget = current.copyWith(isFork: !current.isFork);
    _replyTargetsBySession[_currentSessionId] = _replyTarget;
    notifyListeners();
  }

  void clearReplyTarget({bool notify = true}) {
    final hadCached = _replyTargetsBySession.remove(_currentSessionId) != null;
    if (_replyTarget == null && !hadCached) return;
    _replyTarget = null;
    if (notify) notifyListeners();
  }

  /// Requests keyboard focus on the active composer input field.
  void requestFocus() {
    _pendingFocusRequest = true;
    notifyListeners();
  }

  /// Records a sent prompt in the bounded per-session history list, suppressing
  /// consecutive duplicates and resetting any active history navigation.
  /// Returns `true` if a new entry was appended (as opposed to empty or
  /// deduplicated against the most recent entry).
  bool recordSentPrompt(String prompt, {String? sessionId}) {
    final trimmed = prompt.trim();
    if (trimmed.isEmpty) return false;
    final slot = sessionId ?? _currentSessionId;
    final history = _promptHistoryBySession.putIfAbsent(slot, () => <String>[]);
    var added = false;
    if (history.isEmpty || history.last != trimmed) {
      history.add(trimmed);
      added = true;
      if (history.length > maxPromptHistory) {
        history.removeRange(0, history.length - maxPromptHistory);
      }
    }
    resetHistoryNavigation(sessionId: slot);
    return added;
  }

  /// Removes the most recent prompt from [sessionId]'s history if it matches
  /// [prompt] (used when an optimistic send fails and restores the draft).
  void removeLastRecordedPrompt(String prompt, {String? sessionId}) {
    final trimmed = prompt.trim();
    if (trimmed.isEmpty) return;
    final slot = sessionId ?? _currentSessionId;
    final history = _promptHistoryBySession[slot];
    if (history == null || history.isEmpty || history.last != trimmed) return;
    history.removeLast();
    if (history.isEmpty) {
      _promptHistoryBySession.remove(slot);
    }
    resetHistoryNavigation(sessionId: slot);
  }

  /// Cycles backward (older) through the current session's prompt history,
  /// stashing any unsent draft on the first recall. Returns `true` if the
  /// composer text was updated.
  bool recallPreviousPrompt() {
    final history = _promptHistoryBySession[_currentSessionId];
    if (history == null || history.isEmpty) return false;
    final currentIdx = _historyIndexBySession[_currentSessionId];
    final int nextIdx;
    if (currentIdx == null) {
      _stashedDraftBySession[_currentSessionId] = textController.text;
      nextIdx = history.length - 1;
    } else if (currentIdx > 0) {
      nextIdx = currentIdx - 1;
    } else {
      return false;
    }
    _historyIndexBySession[_currentSessionId] = nextIdx;
    _historySelectionUntouchedBySession[_currentSessionId] = true;
    _applyHistoryText(history[nextIdx]);
    return true;
  }

  /// Cycles forward (newer) through the current session's prompt history,
  /// restoring the stashed unsent draft when advancing past the newest entry.
  /// Returns `true` if the composer text was updated.
  bool recallNextPrompt() {
    final currentIdx = _historyIndexBySession[_currentSessionId];
    if (currentIdx == null) return false;
    final history = _promptHistoryBySession[_currentSessionId] ?? const [];
    if (currentIdx + 1 < history.length) {
      final nextIdx = currentIdx + 1;
      _historyIndexBySession[_currentSessionId] = nextIdx;
      _historySelectionUntouchedBySession[_currentSessionId] = true;
      _applyHistoryText(history[nextIdx]);
      return true;
    }
    final draft = _stashedDraftBySession.remove(_currentSessionId) ?? '';
    _historyIndexBySession.remove(_currentSessionId);
    _historySelectionUntouchedBySession.remove(_currentSessionId);
    _applyHistoryText(draft);
    return true;
  }

  /// Clears active history navigation state and any stashed draft for
  /// [sessionId] (defaults to the active session).
  void resetHistoryNavigation({String? sessionId}) {
    final slot = sessionId ?? _currentSessionId;
    _historyIndexBySession.remove(slot);
    _stashedDraftBySession.remove(slot);
    _historySelectionUntouchedBySession.remove(slot);
  }

  void _applyHistoryText(String text) {
    _applyingHistory = true;
    try {
      textController.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
    } finally {
      _applyingHistory = false;
    }
  }

  /// Prepends [text] to any existing non-empty draft rather than overwriting it.
  void prefillAndFocus(String text) {
    resetHistoryNavigation();
    final existing = textController.text;
    final trimmedPrefix = text.trim();
    final String next;
    if (existing.trim().isEmpty) {
      next = text;
    } else if (trimmedPrefix.isNotEmpty &&
        existing.trimLeft().startsWith(trimmedPrefix)) {
      next = existing;
    } else {
      next = '$text$existing';
    }
    textController.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    _pendingPrefillReset = true;
    _pendingFocusRequest = true;
    notifyListeners();
  }

  void insertToken(String token) {
    resetHistoryNavigation();
    final value = textController.value;
    final text = value.text;
    final sel = value.selection;
    final start = sel.isValid ? sel.start.clamp(0, text.length) : text.length;
    final end = sel.isValid ? sel.end.clamp(start, text.length) : start;
    final needsLeadingSpace =
        start > 0 && !RegExp(r'\s').hasMatch(text.substring(start - 1, start));
    final insertion = needsLeadingSpace ? ' $token' : token;
    final nextText =
        '${text.substring(0, start)}$insertion${text.substring(end)}';
    final nextCaret = start + insertion.length;
    textController.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextCaret),
    );
    _pendingFocusRequest = true;
    notifyListeners();
  }

  /// Shared caret insertion for structured multi-line blocks. Unlike
  /// [insertToken], this treats the block as a paragraph: it gets blank-line
  /// separation from surrounding prose and the caret lands after its trailing
  /// blank line.
  void _insertBlockAtCaret(String block, {required String emptySuffix}) {
    resetHistoryNavigation();
    final value = textController.value;
    final text = value.text;
    if (text.isEmpty) {
      final nextText = '$block$emptySuffix';
      textController.value = TextEditingValue(
        text: nextText,
        selection: TextSelection.collapsed(offset: nextText.length),
      );
      _pendingFocusRequest = true;
      notifyListeners();
      return;
    }
    final sel = value.selection;
    final start = sel.isValid ? sel.start.clamp(0, text.length) : text.length;
    final end = sel.isValid ? sel.end.clamp(start, text.length) : start;
    var insertion = block;
    var caretAfter = start + insertion.length + 2; // block + trailing "\n\n"
    final needsLeadingBreak =
        start > 0 &&
        !(text.substring(start - 1, start) == '\n') &&
        !(start >= 2 && text.substring(start - 2, start) == '\n\n');
    if (needsLeadingBreak) {
      insertion = '\n\n$insertion';
      caretAfter += 2;
    }
    insertion = '$insertion\n\n';
    final nextText =
        '${text.substring(0, start)}$insertion${text.substring(end)}';
    final nextCaret = caretAfter.clamp(0, nextText.length);
    textController.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextCaret),
    );
    _pendingFocusRequest = true;
    notifyListeners();
  }

  /// Inserts a structured multi-line plain-text block (such as a batched code
  /// review summary) at the current caret position without prefixing `> `.
  void insertPlainBlockAtCaret(String block) {
    final trimmed = block.trim();
    if (trimmed.isEmpty) return;
    _insertBlockAtCaret(trimmed, emptySuffix: '\n');
  }

  /// Formats [selectedText] as a Markdown quote block (`> ` per line) and
  /// inserts it at the current caret position without overwriting the draft.
  /// The caret is moved right after the inserted block and a focus request is
  /// queued so the composer field gains focus.
  void insertQuoteAtCaret(String selectedText) {
    final quote = formatQuoteBlock(selectedText);
    if (quote.isEmpty) return;
    _insertBlockAtCaret(quote, emptySuffix: '\n');
  }

  /// Inserts a file attachment line followed by a quoted excerpt. The mention
  /// line deliberately stays outside the `> ` quote block: it is an
  /// instruction/context token for the Hub, while only the excerpt is quoted
  /// evidence.
  void insertFileQuote({
    required String mentionLine,
    required String quoteText,
  }) {
    final quote = formatQuoteBlock(quoteText);
    if (quote.isEmpty) return;
    final mention = mentionLine.trim();
    final block = mention.isEmpty ? quote : '$mention\n\n$quote';
    _insertBlockAtCaret(block, emptySuffix: '\n');
  }

  /// Normalizes [selectedText] into a Markdown quote block: trims outer
  /// whitespace, collapses runs of 3+ newlines to 2, prefixes each line with
  /// `> ` (bare `>` for blank lines). Returns empty string for blank input.
  static String formatQuoteBlock(String selectedText) {
    final trimmed = selectedText.trim();
    if (trimmed.isEmpty) return '';
    final collapsed = trimmed.replaceAll(RegExp(r'\n{3,}'), '\n\n');
    final lines = collapsed.split('\n');
    final buffer = StringBuffer();
    for (var i = 0; i < lines.length; i++) {
      if (i > 0) buffer.write('\n');
      final line = lines[i].trim();
      buffer.write(line.isEmpty ? '>' : '> $line');
    }
    return buffer.toString();
  }

  bool consumeFocusRequest() {
    final value = _pendingFocusRequest;
    _pendingFocusRequest = false;
    return value;
  }

  bool consumePrefillReset() {
    final value = _pendingPrefillReset;
    _pendingPrefillReset = false;
    return value;
  }

  @override
  void dispose() {
    for (final entry in _textControllers.entries) {
      final listener = _textControllerListeners[entry.key];
      if (listener != null) {
        entry.value.removeListener(listener);
      }
      entry.value.dispose();
    }
    _textControllers.clear();
    _textControllerListeners.clear();
    _lastObservedTextBySession.clear();
    _lastObservedSelectionBySession.clear();
    _stagedImagesBySession.clear();
    _replyTargetsBySession.clear();
    _consumedFailedDraftNonceBySession.clear();
    _promptHistoryBySession.clear();
    _historyIndexBySession.clear();
    _stashedDraftBySession.clear();
    _historySelectionUntouchedBySession.clear();
    super.dispose();
  }
}

/// Returns `true` when the current runtime is a non-Web desktop OS connected
/// to a loopback Hub, so dropped local filesystem paths match Hub paths.
@visibleForTesting
bool canInsertDroppedLocalFilePath({
  required String hubUrl,
  bool? isWebOverride,
  TargetPlatform? platformOverride,
}) {
  final isWeb = isWebOverride ?? kIsWeb;
  if (isWeb) return false;
  final platform = platformOverride ?? defaultTargetPlatform;
  final isDesktop =
      platform == TargetPlatform.macOS ||
      platform == TargetPlatform.linux ||
      platform == TargetPlatform.windows;
  return isDesktop && NativeDirectoryPicker.isLoopbackHubUrl(hubUrl);
}

/// Returns `true` when [rawPath] is a usable local filesystem path (non-empty
/// and not a browser/mobile URI such as `blob:` or `content:`).
@visibleForTesting
bool isUsableDroppedLocalFilePath(String rawPath) {
  final trimmed = rawPath.trim();
  if (trimmed.isEmpty) return false;
  final lower = trimmed.toLowerCase();
  return !lower.startsWith('blob:') && !lower.startsWith('content:');
}

/// Result of validating and staging a batch of picked or pasted images.
class ComposerImageStagingResult {
  final List<ImageAttachmentView> staged;
  final String? error;

  const ComposerImageStagingResult({required this.staged, this.error});
}

/// Validates [incoming] images against format, readability, count, and byte
/// limits relative to [existing] staged attachments.
ComposerImageStagingResult stageComposerImages({
  required List<ImageAttachmentView> existing,
  required List<PickedImageFile> incoming,
  int maxImages = 6,
  int maxImageBytes = 4 << 20,
  int maxTotalBytes = 12 << 20,
}) {
  final staged = <ImageAttachmentView>[];
  var hasUnreadable = false;
  var hasUnsupported = false;
  var hasLimitExceeded = false;
  var totalBytes = existing.fold<int>(0, (sum, img) => sum + img.bytes);
  for (final img in incoming) {
    if (img.tooLarge) {
      hasLimitExceeded = true;
      continue;
    }
    if (img.unreadable || img.bytes.isEmpty) {
      hasUnreadable = true;
      continue;
    }
    final mimeType = normalizeSupportedImageMimeType(
      mimeType: img.mimeType,
      fileName: img.name,
      bytes: img.bytes,
    );
    if (mimeType == null) {
      hasUnsupported = true;
      continue;
    }
    if (existing.length + staged.length >= maxImages) {
      hasLimitExceeded = true;
      continue;
    }
    if (img.bytes.length > maxImageBytes ||
        totalBytes + img.bytes.length > maxTotalBytes) {
      hasLimitExceeded = true;
      continue;
    }
    totalBytes += img.bytes.length;
    staged.add(ImageAttachmentView.fromBytes(img.bytes, mimeType));
  }
  final reasons = <String>[
    if (hasUnreadable) '无法读取所选图片文件，请重试',
    if (hasUnsupported) '仅支持 PNG、JPEG、GIF、WebP 格式图片',
    if (hasLimitExceeded) '最多 $maxImages 张图片，每张不超过 4 MiB，合计不超过 12 MiB',
  ];
  return ComposerImageStagingResult(
    staged: staged,
    error: reasons.isEmpty ? null : reasons.join('；'),
  );
}

/// Provides a persistent [WorkbenchComposerController] to nested surfaces
/// (such as `PlanConversationTab`) so per-session drafts, staged images, and
/// reply targets survive unmounting across plan and section switches.
class WorkbenchComposerScope extends InheritedWidget {
  final WorkbenchComposerController controller;

  const WorkbenchComposerScope({
    super.key,
    required this.controller,
    required super.child,
  });

  static WorkbenchComposerController? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<WorkbenchComposerScope>()
      ?.controller;

  @override
  bool updateShouldNotify(WorkbenchComposerScope oldWidget) =>
      oldWidget.controller != controller;
}

/// Bottom workbench composer: text input, `@project`/`@role`/`@file`
/// autocomplete, file search & path browsing, reply-target quote bar,
/// and send action.
typedef WorkbenchComposerSubmit = bool Function({
  required String text,
  String? draftText,
  required List<ImageAttachmentView> images,
  required ComposerReplyTarget? replyTarget,
});

class WorkbenchComposer extends StatefulWidget {
  final WorkbenchComposerController controller;
  final HubConnectionState conn;
  final GovernanceState gov;
  final TicketBoardState board;
  final TicketDetailState detail;
  final MainSessionState session;
  final PlansState plans;
  final ValueChanged<String> onJumpToMessage;
  final VoidCallback onMessageSent;

  /// When set, replaces the default ask/reply routing. Return `true` if the
  /// override handled the send (composer still clears draft / fires
  /// [onMessageSent]); return `false` to fall back to default routing.
  final WorkbenchComposerSubmit? onSubmitOverride;

  /// Optional hint when [onSubmitOverride] owns the send path (plan channel,
  /// compact dialog composer, etc.).
  final String? hintOverride;

  /// When true, treat [session.sending] as idle so standalone channels that
  /// track their own sending flag can still type while main session is busy.
  final bool ignoreSessionSending;

  /// External sending latch for standalone channels (plan / dialog).
  final bool sendingOverride;

  /// Optional channel-agnostic failed-draft value object. When
  /// [useExternalFailedDraft] is true (e.g. from `PlansState`), failed-draft
  /// restoration reads [failedDraft] instead of
  /// [session.failedDraftNonce]/[session.failedDraftText].
  final FailedComposerDraft? failedDraft;
  final bool useExternalFailedDraft;

  /// Optional session ID that [controller.currentSessionId] must match before
  /// restoring a failed draft, preventing cross-session restoration races.
  final String? expectedSessionId;

  /// Optional destination chrome shown above the composer card (badge + note).
  /// Used by plan / ticket-bound surfaces so send routing is visible before typing.
  final String? destinationBadge;

  /// Secondary label after [destinationBadge] (project / role).
  final String? destinationMeta;

  /// Trailing note, e.g. "仅发送至本计划频道" / "回复将发送到此任务".
  final String? destinationNote;

  /// Caps the composer column. Defaults to [AppVisualTokens.readingMaxWidth].
  /// Pass a larger value (or [double.infinity]) in wide nested panes so the
  /// input is not stranded as a narrow island inside a much wider frame.
  final double? maxWidth;

  /// Optional override for cross-platform image picking. Defaults to reading
  /// [ImagePickerPort] from the widget tree or [FileSelectorImagePickerPort].
  final ImagePickerPort? imagePicker;

  /// Optional override for reading/listening to clipboard images. Defaults to
  /// reading [PasteboardImagesPort] from the widget tree or
  /// [NativePasteboardImagesPort].
  final PasteboardImagesPort? pasteboardImages;

  /// Optional callback invoked when a composer-owned overlay (such as the
  /// attach menu popover or `@`/`/` mention popup) opens or focuses, allowing
  /// sibling surfaces like `ActivePlansComposerStrip` to dismiss their popover.
  final VoidCallback? onOverlayOpened;

  /// Test-only override for `kIsWeb` when validating Web-specific guards.
  @visibleForTesting
  final bool? isWebOverride;

  const WorkbenchComposer({
    super.key,
    required this.controller,
    required this.conn,
    required this.gov,
    required this.board,
    required this.detail,
    required this.session,
    this.plans = const PlansState(),
    required this.onJumpToMessage,
    required this.onMessageSent,
    this.onSubmitOverride,
    this.hintOverride,
    this.ignoreSessionSending = false,
    this.sendingOverride = false,
    this.failedDraft,
    this.useExternalFailedDraft = false,
    this.expectedSessionId,
    this.destinationBadge,
    this.destinationMeta,
    this.destinationNote,
    this.maxWidth,
    this.imagePicker,
    this.pasteboardImages,
    this.onOverlayOpened,
    this.isWebOverride,
  });

  @override
  State<WorkbenchComposer> createState() => _WorkbenchComposerState();
}

class _WorkbenchComposerState extends State<WorkbenchComposer>
    with TickerProviderStateMixin {
  final FocusNode _composerFocus = FocusNode();
  final GlobalKey _composerFieldContainerKey = GlobalKey(
    debugLabel: 'shell.composerFieldContainer',
  );
  final SaPopoverController _attachPopoverController = SaPopoverController();
  final FocusNode _attachTriggerFocusNode = FocusNode(
    debugLabel: 'shell.composer.attachMenuButton',
  );
  final ScrollController _mentionScrollController = ScrollController();
  final Map<String, GlobalKey> _mentionItemKeys = {};
  ProjectMentionQuery? _activeMention;
  int _mentionSelectedIndex = 0;
  bool _mentionDismissed = false;
  bool _pendingMentionScroll = false;
  ComposerContextMentions _contextMentions = const ComposerContextMentions();
  List<FileSearchMatchView> _mentionFileResults = const [];
  List<FsEntryView> _mentionFsEntries = const [];
  bool _searchingMentionFiles = false;
  String? _mentionFileError;
  int _fileSearchEpoch = 0;
  String? _lastFileSearchKey;
  bool _hasNonEmptyText = false;
  bool _isFocused = false;
  ComposerReplyTarget? _lastSentReplyTarget;
  int _lastSeenFailedDraftNonce = 0;
  List<ImageAttachmentView>? _lastSentImages;
  String? _pendingSendHistoryPrompt;
  bool _pendingSendHistoryAdded = false;
  String? _lastSentDispatchText;
  String? _lastSentRawDraftText;
  String? _pasteError;
  String? _runningSlashActionSessionId;
  int _slashActionEpoch = 0;
  ({String message, bool isError})? _slashNotice;
  bool _isDraggingFiles = false;
  bool _isCurrentRoute = true;
  bool _isBackgroundBlocked = false;
  TextEditingController? _attachedTextController;
  VoidCallback? _cancelPasteListener;
  String? _pasteListenerSessionId;
  int _pasteEpoch = 0;

  TextEditingController get _textController => widget.controller.textController;

  void _syncTextControllerListener() {
    final current = widget.controller.textController;
    if (identical(_attachedTextController, current)) return;
    _attachedTextController?.removeListener(_onComposerChanged);
    _attachedTextController = current;
    current.addListener(_onComposerChanged);
    _hasNonEmptyText = current.text.trim().isNotEmpty;
  }

  List<ImageAttachmentView> get _stagedImages => widget.controller.stagedImages;
  int get _effectiveFailedDraftNonce => widget.useExternalFailedDraft
      ? (widget.failedDraft?.nonce ?? 0)
      : widget.session.failedDraftNonce;
  String? get _effectiveFailedDraftText => widget.useExternalFailedDraft
      ? widget.failedDraft?.text
      : widget.session.failedDraftText;
  List<ImageAttachmentView>? get _effectiveFailedDraftImages =>
      widget.useExternalFailedDraft
      ? widget.failedDraft?.images
      : _lastSentImages;
  ComposerReplyTarget? get _effectiveFailedDraftReplyTarget =>
      widget.useExternalFailedDraft
      ? widget.failedDraft?.replyTarget
      : _lastSentReplyTarget;

  void _restoreComposerFocus() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _composerFocus.requestFocus();
    });
  }

  Set<BuiltinSlashCommandId> get _allowedBuiltinSlashCommands {
    final isMainSession = widget.onSubmitOverride == null;
    return {
      if (isMainSession) BuiltinSlashCommandId.plan,
      if (isMainSession && widget.conn.user?.admin == true)
        BuiltinSlashCommandId.compact,
      if (_activeRewindTicketId() != null) BuiltinSlashCommandId.rewind,
      if (_activeRewindTicketId() != null) BuiltinSlashCommandId.branch,
      BuiltinSlashCommandId.codeReview,
      if (isMainSession || _activeRewindTicketId() != null)
        BuiltinSlashCommandId.export,
    };
  }

  bool _shouldShowEmptySlashPopup(List<ComposerMentionItem> candidates) {
    final mention = _activeMention;
    if (mention == null || _mentionDismissed || !mention.isSlash) return false;
    if (candidates.isNotEmpty) return false;
    // Leading Unix file paths such as `/Users/foo/bar.ts` contain a second
    // slash and match no skill; keep them out of empty slash popup mode so
    // prompt history navigation and typing stay unobstructed.
    return mention.query.indexOf('/', 1) == -1;
  }

  void _resetMentionStateForSessionChange() {
    _activeMention = null;
    _mentionSelectedIndex = 0;
    _mentionDismissed = false;
    _slashNotice = null;
    _contextMentions = extractComposerContextMentions(
      text: _textController.text,
      projects: widget.gov.projects,
      roles: widget.gov.roles,
      plans: widget.plans.plans,
      skills: widget.gov.skills,
      allowedBuiltinCommands: _allowedBuiltinSlashCommands,
    );
    _fileSearchEpoch++;
    _lastFileSearchKey = null;
    _mentionFileResults = const [];
    _mentionFsEntries = const [];
    _searchingMentionFiles = false;
    _mentionFileError = null;
  }

  void _maybeRestoreFailedDraft() {
    final expected = widget.expectedSessionId;
    final slot = widget.controller.currentSessionId;
    if (expected != null && slot != expected) return;

    final currentFailedNonce = _effectiveFailedDraftNonce;
    if (currentFailedNonce <= 0) {
      _lastSeenFailedDraftNonce = 0;
      return;
    }
    if (widget.controller.hasConsumedFailedDraft(slot, currentFailedNonce)) {
      _lastSeenFailedDraftNonce = currentFailedNonce;
      return;
    }
    if (currentFailedNonce == _lastSeenFailedDraftNonce) return;

    _lastSeenFailedDraftNonce = currentFailedNonce;
    widget.controller.markFailedDraftConsumed(slot, currentFailedNonce);

    final rawRestoreText = _effectiveFailedDraftText;
    final restoreText =
        (rawRestoreText != null &&
            _lastSentRawDraftText != null &&
            _lastSentDispatchText != null &&
            rawRestoreText.trim() == _lastSentDispatchText!.trim())
        ? _lastSentRawDraftText
        : rawRestoreText;
    final sentImages = _effectiveFailedDraftImages;
    final restoreReplyTarget = _effectiveFailedDraftReplyTarget;
    final hasImagesToRestore = sentImages != null && sentImages.isNotEmpty;
    final hasTextToRestore = restoreText != null && restoreText.isNotEmpty;
    // A failed send restores whatever the user had typed and pasted — including
    // image-only messages, whose empty text must not drop the staged images.
    // Never overwrite if the user already started typing or pasting a new draft.
    if ((hasTextToRestore ||
            hasImagesToRestore ||
            restoreReplyTarget != null) &&
        _textController.text.trim().isEmpty &&
        _stagedImages.isEmpty) {
      if (hasTextToRestore) {
        _textController.value = TextEditingValue(
          text: restoreText,
          selection: TextSelection.collapsed(offset: restoreText.length),
        );
        _hasNonEmptyText = _textController.text.trim().isNotEmpty;
      }
      if (restoreReplyTarget != null && widget.controller.replyTarget == null) {
        widget.controller.selectReplyTarget(restoreReplyTarget, notify: false);
        widget.controller.consumeFocusRequest();
      }
      if (hasImagesToRestore) {
        widget.controller.addStagedImages(sentImages, notify: false);
      }
      _restoreComposerFocus();
    }
    if (hasTextToRestore &&
        _pendingSendHistoryAdded &&
        _pendingSendHistoryPrompt == restoreText.trim()) {
      widget.controller.removeLastRecordedPrompt(restoreText, sessionId: slot);
    }
    _pendingSendHistoryPrompt = null;
    _pendingSendHistoryAdded = false;
    _lastSentDispatchText = null;
    _lastSentRawDraftText = null;
    _lastSentReplyTarget = null;
    _lastSentImages = null;
  }

  void _onFocusChanged() {
    final focused = _composerFocus.hasFocus;
    if (focused && _activeMention != null && !_mentionDismissed) {
      widget.onOverlayOpened?.call();
    }
    if (focused == _isFocused || !mounted) return;
    setState(() => _isFocused = focused);
  }

  @override
  void initState() {
    super.initState();
    _maybeRestoreFailedDraft();
    _syncTextControllerListener();
    _syncActiveReplyTicketOverrides();
    widget.controller.addListener(_onControllerChanged);
    _composerFocus.addListener(_onFocusChanged);
    _composerFocus.onKeyEvent = _handleComposerKeyEvent;
    _attachPasteListener();
    _contextMentions = extractComposerContextMentions(
      text: _textController.text,
      projects: widget.gov.projects,
      roles: widget.gov.roles,
      plans: widget.plans.plans,
      skills: widget.gov.skills,
      allowedBuiltinCommands: _allowedBuiltinSlashCommands,
    );
    widget.controller.consumePrefillReset();
    if (widget.controller.consumeFocusRequest()) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _composerFocus.requestFocus();
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _isCurrentRoute = ModalRoute.isCurrentOf(context) ?? true;
    _isBackgroundBlocked = ModalOverlayShell.isBackgroundBlockedOf(context);
    if ((!_isCurrentRoute || _isBackgroundBlocked) && _isDraggingFiles) {
      _isDraggingFiles = false;
    }
  }

  @override
  void didUpdateWidget(covariant WorkbenchComposer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
      _syncTextControllerListener();
      widget.controller.consumePrefillReset();
      _resetMentionStateForSessionChange();
      if (widget.controller.consumeFocusRequest()) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _composerFocus.requestFocus();
        });
      }
    } else {
      _syncTextControllerListener();
      if (widget.controller.consumePrefillReset()) {
        _resetMentionStateForSessionChange();
      } else if (!listEquals(oldWidget.gov.projects, widget.gov.projects) ||
          !listEquals(oldWidget.gov.roles, widget.gov.roles) ||
          !listEquals(oldWidget.gov.skills, widget.gov.skills) ||
          !listEquals(oldWidget.plans.plans, widget.plans.plans) ||
          oldWidget.conn.user?.admin != widget.conn.user?.admin ||
          oldWidget.detail.ticket?.id != widget.detail.ticket?.id ||
          oldWidget.detail.openTicketId != widget.detail.openTicketId ||
          oldWidget.onSubmitOverride != widget.onSubmitOverride) {
        _contextMentions = extractComposerContextMentions(
          text: _textController.text,
          projects: widget.gov.projects,
          roles: widget.gov.roles,
          plans: widget.plans.plans,
          skills: widget.gov.skills,
          allowedBuiltinCommands: _allowedBuiltinSlashCommands,
        );
      }
    }
    if (oldWidget.pasteboardImages != widget.pasteboardImages ||
        oldWidget.controller != widget.controller ||
        widget.controller.currentSessionId != _pasteListenerSessionId) {
      _attachPasteListener();
    }
    _syncActiveReplyTicketOverrides();
    _maybeRestoreFailedDraft();
    final currentFailedNonce = _effectiveFailedDraftNonce;
    final oldSending =
        oldWidget.sendingOverride ||
        (!oldWidget.ignoreSessionSending && oldWidget.session.sending);
    if (_isSending && _isDraggingFiles) {
      _isDraggingFiles = false;
    }
    if (!_isSending &&
        oldSending &&
        currentFailedNonce == _lastSeenFailedDraftNonce) {
      _lastSentReplyTarget = null;
      _lastSentImages = null;
      _lastSentDispatchText = null;
      _lastSentRawDraftText = null;
      _pendingSendHistoryPrompt = null;
      _pendingSendHistoryAdded = false;
    }
  }

  @override
  void dispose() {
    _pasteEpoch++;
    _cancelPasteListener?.call();
    _cancelPasteListener = null;
    _attachedTextController?.removeListener(_onComposerChanged);
    _attachedTextController = null;
    widget.controller.removeListener(_onControllerChanged);
    _composerFocus.removeListener(_onFocusChanged);
    _composerFocus.onKeyEvent = null;
    _mentionItemKeys.clear();
    _mentionScrollController.dispose();
    _attachPopoverController.dispose();
    _attachTriggerFocusNode.dispose();
    _composerFocus.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    final resetPrefill = widget.controller.consumePrefillReset();
    final needsFocus = widget.controller.consumeFocusRequest();
    _syncTextControllerListener();
    _syncActiveReplyTicketOverrides();
    if (widget.controller.currentSessionId != _pasteListenerSessionId) {
      _attachPasteListener();
    }
    setState(() {
      if (resetPrefill) {
        _resetMentionStateForSessionChange();
      } else {
        _contextMentions = extractComposerContextMentions(
          text: _textController.text,
          projects: widget.gov.projects,
          roles: widget.gov.roles,
          plans: widget.plans.plans,
          skills: widget.gov.skills,
          allowedBuiltinCommands: _allowedBuiltinSlashCommands,
        );
      }
    });
    if (needsFocus) {
      _restoreComposerFocus();
    }
  }

  String? _resolveMentionProjectName() {
    if (_contextMentions.projects.isNotEmpty) {
      return _contextMentions.projects.first;
    }
    final scope = widget.board.selectedProjectScope?.trim();
    if (scope != null &&
        scope.isNotEmpty &&
        widget.gov.projects.any((p) => p.name == scope)) {
      return scope;
    }
    final ticketProj = widget.onSubmitOverride != null
        ? widget.detail.ticket?.project?.trim()
        : null;
    if (ticketProj != null &&
        ticketProj.isNotEmpty &&
        widget.gov.projects.any((p) => p.name == ticketProj)) {
      return ticketProj;
    }
    return null;
  }

  List<ComposerMentionItem> _visibleMentionCandidates(HubConnectionState conn) {
    final mention = _activeMention;
    if (mention == null || _mentionDismissed) {
      return const [];
    }
    final fileMode = !mention.isSlash && isFileMentionQuery(mention.query);
    final hasActiveTicket = widget.detail.openTicketId != null;
    return buildComposerMentionCandidates(
      query: mention.query,
      projects: widget.gov.projects,
      roles: widget.gov.roles,
      files: fileMode ? _mentionFileResults : const [],
      fsEntries: fileMode ? _mentionFsEntries : const [],
      plans: widget.plans.plans,
      skills: widget.gov.skills,
      includeTodosCandidate: hasActiveTicket,
      openTodoCount: widget.detail.openTodoCount,
      isSlashQuery: mention.isSlash,
      allowedBuiltinCommands: _allowedBuiltinSlashCommands,
    );
  }

  ProjectView? _findProjectByName(String? name) {
    if (name == null || name.isEmpty) return null;
    for (final p in widget.gov.projects) {
      if (p.name == name) return p;
    }
    return null;
  }

  void _maybeTriggerFileSearch(
    ProjectMentionQuery? mention,
    ComposerContextMentions mentions,
  ) {
    if (mention == null ||
        mention.isSlash ||
        !isFileMentionQuery(mention.query)) {
      _fileSearchEpoch++;
      _lastFileSearchKey = null;
      _mentionFileResults = const [];
      _mentionFsEntries = const [];
      _searchingMentionFiles = false;
      _mentionFileError = null;
      return;
    }
    final conn = context.read<ConnectionBloc>().state;
    if (!conn.isConnected) {
      _fileSearchEpoch++;
      _lastFileSearchKey = null;
      _mentionFileResults = const [];
      _mentionFsEntries = const [];
      _searchingMentionFiles = false;
      _mentionFileError = '未连接到 Hub，请重新连接后再试';
      return;
    }
    final mainSessionBloc = context.read<MainSessionBloc>();
    final term = extractFileMentionSearchTerm(mention.query);
    final projName = mentions.projects.isNotEmpty
        ? mentions.projects.first
        : _resolveMentionProjectName();
    final project = _findProjectByName(projName);
    final projectPath = project != null && project.isLocal
        ? project.path
        : null;
    final browse = splitFileBrowseTerm(term, projectPath: projectPath);
    final key = browse != null
        ? 'browse::${browse.dir}::${browse.fragment}'
        : 'search::${projName ?? ''}::$term';
    if (key == _lastFileSearchKey) return;
    _lastFileSearchKey = key;
    final epoch = ++_fileSearchEpoch;
    _searchingMentionFiles = true;
    _mentionFileError = null;
    _mentionFileResults = const [];
    _mentionFsEntries = const [];
    unawaited(() async {
      try {
        if (browse != null) {
          final listing = await mainSessionBloc.listFsEntries(path: browse.dir);
          if (!mounted || epoch != _fileSearchEpoch) return;
          if (listing == null) {
            setState(() {
              _mentionFsEntries = const [];
              _mentionFileResults = const [];
              _searchingMentionFiles = false;
              _lastFileSearchKey = null;
              _mentionFileError = '未连接到 Hub，请重新连接后再试';
            });
            return;
          }
          setState(() {
            _mentionFsEntries = filterFsEntriesForMention(
              listing.entries,
              browse.fragment,
            );
            _mentionFileResults = const [];
            _searchingMentionFiles = false;
            _mentionFileError = null;
            _mentionSelectedIndex = 0;
          });
        } else {
          final results = await mainSessionBloc.searchFiles(
            project: projName,
            query: term,
            limit: 20,
          );
          if (!mounted || epoch != _fileSearchEpoch) return;
          setState(() {
            _mentionFileResults = results;
            _mentionFsEntries = const [];
            _searchingMentionFiles = false;
            _mentionFileError = null;
            _mentionSelectedIndex = 0;
          });
        }
        _scheduleScrollSelectedMentionIntoView();
      } catch (e) {
        if (!mounted || epoch != _fileSearchEpoch) return;
        setState(() {
          _mentionFileResults = const [];
          _mentionFsEntries = const [];
          _searchingMentionFiles = false;
          _lastFileSearchKey = null;
          _mentionFileError = formatHubError(
            e,
            fallbackPrefix: browse != null ? '浏览目录失败' : '搜索文件失败',
          );
        });
      }
    }());
  }

  void _retryFileSearch() {
    final mention = _activeMention;
    if (mention == null ||
        mention.isSlash ||
        !isFileMentionQuery(mention.query)) {
      return;
    }
    setState(() {
      _mentionDismissed = false;
      _lastFileSearchKey = null;
      _mentionFileError = null;
      _maybeTriggerFileSearch(mention, _contextMentions);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _composerFocus.requestFocus();
    });
  }

  /// Rewrites the active mention's query text (keeping the caret inside the
  /// mention so the dropdown stays open) — used to descend into directories.
  void _rewriteMentionQuery(ProjectMentionQuery mention, String newQuery) {
    final value = _textController.value;
    final text = value.text;
    final start = mention.start.clamp(0, text.length);
    final end = mention.end.clamp(start, text.length);
    final nextText =
        '${text.substring(0, start)}@$newQuery${text.substring(end)}';
    final caret = start + 1 + newQuery.length;
    _textController.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: caret),
    );
  }

  String _browseQueryForDir(String dirPath) {
    final path = dirPath.endsWith('/') ? dirPath : '$dirPath/';
    if (RegExp(r'''[\s'"]''').hasMatch(path)) {
      final quote = path.contains('"') ? "'" : '"';
      return 'file:$quote$path$quote';
    }
    return 'file:$path';
  }

  void _scheduleScrollSelectedMentionIntoView() {
    if (_pendingMentionScroll) return;
    _pendingMentionScroll = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pendingMentionScroll = false;
      if (!mounted) return;
      final candidates = _visibleMentionCandidates(widget.conn);
      if (candidates.isEmpty) return;
      final safeIdx = _mentionSelectedIndex.clamp(0, candidates.length - 1);
      final ctx = _mentionItemKeys['${candidates[safeIdx].keySuffix}:$safeIdx']
          ?.currentContext;
      scrollCompletionItemIntoView(
        scrollController: _mentionScrollController,
        selectedIndex: safeIdx,
        itemCount: candidates.length,
        itemContext: ctx,
      );
    });
  }

  void _onComposerChanged() {
    final value = _textController.value;
    final cursor = value.selection.isValid && value.selection.isCollapsed
        ? value.selection.extentOffset
        : value.text.length;
    final nextMention = findActiveProjectMention(value.text, cursor);
    final nextContext = extractComposerContextMentions(
      text: value.text,
      projects: widget.gov.projects,
      roles: widget.gov.roles,
      plans: widget.plans.plans,
      skills: widget.gov.skills,
      allowedBuiltinCommands: _allowedBuiltinSlashCommands,
    );
    final nextNonEmpty = value.text.trim().isNotEmpty;
    final mentionChanged = nextMention != _activeMention;
    final contextChanged = nextContext != _contextMentions;
    final nonEmptyChanged = nextNonEmpty != _hasNonEmptyText;
    final clearNotice = _slashNotice != null && value.text.isNotEmpty;
    if (!mentionChanged &&
        !contextChanged &&
        !nonEmptyChanged &&
        !clearNotice) {
      return;
    }
    setState(() {
      if (clearNotice) _slashNotice = null;
      _hasNonEmptyText = nextNonEmpty;
      _activeMention = nextMention;
      _contextMentions = nextContext;
      if (nextMention == null) {
        _mentionItemKeys.clear();
      }
      if (mentionChanged) {
        _mentionSelectedIndex = 0;
        _mentionDismissed = false;
      }
      _maybeTriggerFileSearch(nextMention, nextContext);
    });
    if (mentionChanged && nextMention != null) {
      widget.onOverlayOpened?.call();
      _scheduleScrollSelectedMentionIntoView();
    }
  }

  void _selectComposerMention(ComposerMentionItem item) {
    final mention = _activeMention;
    if (mention == null) return;
    if (item.isFileTrigger) {
      _rewriteMentionQuery(mention, 'file:');
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _composerFocus.requestFocus();
      });
      return;
    }
    final fsEntry = item.fsEntry;
    if (item.kind == ComposerMentionKind.fsEntry &&
        fsEntry != null &&
        fsEntry.isDir) {
      _rewriteMentionQuery(mention, _browseQueryForDir(fsEntry.path));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _composerFocus.requestFocus();
      });
      return;
    }
    final token = item.tokenToInsert(allProjects: widget.gov.projects);
    if (token.isEmpty) return;
    final updated = applyMentionToken(_textController.value, mention, token);
    _textController.value = updated;
    final nextContext = extractComposerContextMentions(
      text: updated.text,
      projects: widget.gov.projects,
      roles: widget.gov.roles,
      plans: widget.plans.plans,
      skills: widget.gov.skills,
      allowedBuiltinCommands: _allowedBuiltinSlashCommands,
    );
    setState(() {
      _activeMention = null;
      _mentionSelectedIndex = 0;
      _mentionDismissed = false;
      _contextMentions = nextContext;
      _fileSearchEpoch++;
      _lastFileSearchKey = null;
      _mentionFileResults = const [];
      _mentionFsEntries = const [];
      _searchingMentionFiles = false;
      _mentionFileError = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _composerFocus.requestFocus();
    });
  }

  void _removeContextMention(ComposerMentionKind kind, String target) {
    final cleaned = removeMentionTokenFromText(
      _textController.text,
      kind: kind,
      target: target,
    );
    final nextText = cleaned.isEmpty ? '' : '$cleaned ';
    _textController.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextText.length),
    );
    setState(() {
      _activeMention = null;
      _mentionSelectedIndex = 0;
      _mentionDismissed = false;
      _fileSearchEpoch++;
      _lastFileSearchKey = null;
      _mentionFileResults = const [];
      _mentionFsEntries = const [];
      _searchingMentionFiles = false;
      _mentionFileError = null;
      _contextMentions = extractComposerContextMentions(
        text: nextText,
        projects: widget.gov.projects,
        roles: widget.gov.roles,
        plans: widget.plans.plans,
        skills: widget.gov.skills,
        allowedBuiltinCommands: _allowedBuiltinSlashCommands,
      );
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _composerFocus.requestFocus();
    });
  }

  /// Intercepts Cmd/Ctrl+V on desktop: Flutter's Clipboard API exposes text
  /// only, so pasted images are read through [PasteboardImagesPort] and staged
  /// as thumbnails; clipboard text is inserted manually at the caret.
  ///
  /// On Web, returns [KeyEventResult.ignored] so the browser dispatches its
  /// native DOM `paste` event for both images (handled by the paste listener)
  /// and plain text.
  KeyEventResult _handlePasteKey({required bool isRepeat}) {
    if (_isSending) return KeyEventResult.ignored;
    if (widget.isWebOverride ?? kIsWeb) {
      return KeyEventResult.ignored;
    }
    // Always claim the key — even repeats — so the default paste action never
    // duplicates text under our async paste; act only once per gesture.
    if (!isRepeat) unawaited(_handlePaste());
    return KeyEventResult.handled;
  }

  static const int maxStagedImages = 6;
  static const int maxStagedImageBytes = 4 << 20;
  static const int maxStagedTotalBytes = 12 << 20;

  ImagePickerPort get _imagePicker {
    final direct = widget.imagePicker;
    if (direct != null) return direct;
    try {
      return context.read<ImagePickerPort>();
    } catch (_) {
      return const FileSelectorImagePickerPort();
    }
  }

  PasteboardImagesPort get _pasteboardImages {
    final direct = widget.pasteboardImages;
    if (direct != null) return direct;
    try {
      return context.read<PasteboardImagesPort>();
    } catch (_) {
      return const NativePasteboardImagesPort();
    }
  }

  bool get _canAcceptWebPaste =>
      mounted &&
      _composerFocus.hasFocus &&
      _isCurrentRoute &&
      !_isBackgroundBlocked &&
      !_isSending;

  void _attachPasteListener() {
    _pasteEpoch++;
    _cancelPasteListener?.call();
    _pasteListenerSessionId = widget.controller.currentSessionId;
    _cancelPasteListener = _pasteboardImages.listenForPasteImages(
      _handleWebPasteImages,
      shouldHandle: () => _canAcceptWebPaste,
      onPasteAccepted: () {
        final targetSessionId = widget.controller.currentSessionId;
        final targetController = widget.controller;
        final targetEpoch = _pasteEpoch;
        return () =>
            _canAcceptWebPaste &&
            _pasteEpoch == targetEpoch &&
            identical(widget.controller, targetController) &&
            widget.controller.currentSessionId == targetSessionId;
      },
      maxImageBytes: maxStagedImageBytes,
    );
  }

  void _handleWebPasteImages(List<PasteboardImage> images) {
    if (images.isEmpty || !_canAcceptWebPaste) return;
    _stagePickedImages([
      for (final img in images)
        PickedImageFile(
          name: img.name,
          bytes: img.bytes,
          mimeType: img.mimeType,
          unreadable: img.unreadable,
          tooLarge: img.tooLarge,
        ),
    ]);
  }

  ComposerImageStagingResult _stagePickedImages(List<PickedImageFile> images) {
    final result = stageComposerImages(
      existing: _stagedImages,
      incoming: images,
      maxImages: maxStagedImages,
      maxImageBytes: maxStagedImageBytes,
      maxTotalBytes: maxStagedTotalBytes,
    );
    if (result.staged.isNotEmpty || result.error != null) {
      widget.controller.addStagedImages(result.staged, notify: false);
      setState(() {
        _pasteError = result.error;
      });
    }
    return result;
  }

  void _clearDraggingFiles() {
    if (!_isDraggingFiles) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      _isDraggingFiles = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
      return;
    }
    setState(() => _isDraggingFiles = false);
  }

  Future<void> _handleDroppedFiles(List<DropItem> files) async {
    if (files.isEmpty || _isSending) return;
    final targetSessionId = widget.controller.currentSessionId;
    var skippedDirectory = false;
    final imageFiles = <XFile>[];
    final nonImageFiles = <DropItem>[];
    for (final item in files) {
      if (item is DropItemDirectory) {
        skippedDirectory = true;
        continue;
      }
      final candidateName = item.name.isNotEmpty ? item.name : item.path;
      final imageMime = normalizeSupportedImageMimeType(
        mimeType: item.mimeType,
        fileName: candidateName,
      );
      if (imageMime != null) {
        imageFiles.add(item);
      } else {
        nonImageFiles.add(item);
      }
    }

    final errors = <String>[];
    if (skippedDirectory) {
      errors.add('暂不支持直接拖入文件夹，请拖入单个文件或使用 @file: 搜索工作区文件');
    }
    var stagedAny = false;
    var insertedAny = false;

    if (imageFiles.isNotEmpty) {
      final picked = await readPickedXFiles(
        imageFiles,
        maxImageBytes: maxStagedImageBytes,
      );
      if (!mounted ||
          _isSending ||
          widget.controller.currentSessionId != targetSessionId) {
        return;
      }
      final result = _stagePickedImages(picked);
      stagedAny = result.staged.isNotEmpty;
      if (result.error != null) {
        errors.add(result.error!);
      }
    }

    if (nonImageFiles.isNotEmpty) {
      final isWeb = widget.isWebOverride ?? kIsWeb;
      final isDesktop =
          defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.linux ||
          defaultTargetPlatform == TargetPlatform.windows;
      if (isWeb || !isDesktop) {
        errors.add('当前环境不支持直接拖入本地文件，请使用 @file: 搜索工作区文件');
      } else if (!canInsertDroppedLocalFilePath(
        hubUrl: widget.conn.hubUrl,
        isWebOverride: widget.isWebOverride,
      )) {
        errors.add('当前连接的是远程 Hub，不支持直接拖入本地文件，请使用 @file: 搜索工作区文件');
      } else {
        var skippedUnusablePath = false;
        for (final file in nonImageFiles) {
          if (!isUsableDroppedLocalFilePath(file.path)) {
            skippedUnusablePath = true;
            continue;
          }
          final token = formatFileMentionToken(file.path);
          if (token.isNotEmpty) {
            widget.controller.insertToken('$token ');
            insertedAny = true;
          } else {
            skippedUnusablePath = true;
          }
        }
        if (skippedUnusablePath) {
          errors.add('部分拖入文件缺少可用本地路径，请使用 @file: 搜索工作区文件');
        }
      }
    }

    if (!mounted || widget.controller.currentSessionId != targetSessionId) {
      return;
    }
    if (errors.isNotEmpty) {
      setState(() => _pasteError = errors.join('；'));
    } else if ((stagedAny || insertedAny) && _pasteError != null) {
      setState(() => _pasteError = null);
    }
    if (stagedAny || insertedAny || errors.isNotEmpty) {
      _composerFocus.requestFocus();
    }
  }

  Future<void> _handlePaste() async {
    final images = await _pasteboardImages.readImages();
    if (!mounted) return;
    if (images.isEmpty) {
      // An image copied as a file carries its name as clipboard text too — pasting
      // both would litter the message with a filename, so text only pastes when the
      // clipboard had no image.
      await _pasteClipboardText();
      return;
    }
    _stagePickedImages([
      for (final img in images)
        PickedImageFile(name: '', bytes: img.bytes, mimeType: img.mimeType),
    ]);
  }

  Future<void> _pasteClipboardText() async {
    final clip = await Clipboard.getData(Clipboard.kTextPlain);
    final text = clip?.text;
    if (!mounted || text == null || text.isEmpty) return;
    final value = _textController.value;
    final sel = value.selection;
    final start = sel.isValid
        ? sel.start.clamp(0, value.text.length)
        : value.text.length;
    final end = sel.isValid ? sel.end.clamp(start, value.text.length) : start;
    final nextText = value.text.replaceRange(start, end, text);
    _textController.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: start + text.length),
    );
  }

  KeyEventResult _handleComposerEnterKey({required bool isRepeat}) {
    if (isRepeat) {
      return KeyEventResult.handled;
    }
    // Never intercept Enter while a CJK/dead-key IME composition is active.
    final composing = _textController.value.composing;
    if (composing.isValid && !composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    if (HardwareKeyboard.instance.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    _sendMessage();
    return KeyEventResult.handled;
  }

  RenderEditable? _findComposerRenderEditable() {
    final root = _composerFieldContainerKey.currentContext?.findRenderObject();
    if (root == null) return null;
    RenderEditable? found;
    void visit(RenderObject child) {
      if (found != null) return;
      if (child is RenderEditable) {
        found = child;
        return;
      }
      child.visitChildren(visit);
    }

    visit(root);
    return found;
  }

  bool _isCaretOnVisualBoundary({
    required String text,
    required int offset,
    required TextAffinity affinity,
    required bool checkFirstLine,
  }) {
    if (text.isEmpty) return true;
    final editable = _findComposerRenderEditable();
    if (editable != null && editable.hasSize) {
      final currentRect = editable.getLocalRectForCaret(
        TextPosition(offset: offset, affinity: affinity),
      );
      final boundaryPos = checkFirstLine
          ? const TextPosition(offset: 0)
          : TextPosition(offset: text.length);
      final boundaryRect = editable.getLocalRectForCaret(boundaryPos);
      return (currentRect.top - boundaryRect.top).abs() < 1.0;
    }
    return checkFirstLine
        ? !text.substring(0, offset).contains('\n')
        : !text.substring(offset).contains('\n');
  }

  KeyEventResult _handleComposerHistoryKey(LogicalKeyboardKey key) {
    if (_isSending) return KeyEventResult.ignored;
    if (HardwareKeyboard.instance.isShiftPressed ||
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isAltPressed ||
        HardwareKeyboard.instance.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    final value = _textController.value;
    if (value.composing.isValid && !value.composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    final sel = value.selection;
    if (sel.isValid && !sel.isCollapsed) {
      return KeyEventResult.ignored;
    }
    if (widget.controller.canCycleHistoryDirectly) {
      if (key == LogicalKeyboardKey.arrowUp) {
        return widget.controller.recallPreviousPrompt()
            ? KeyEventResult.handled
            : KeyEventResult.ignored;
      }
      if (key == LogicalKeyboardKey.arrowDown) {
        return widget.controller.recallNextPrompt()
            ? KeyEventResult.handled
            : KeyEventResult.ignored;
      }
      return KeyEventResult.ignored;
    }
    final text = value.text;
    final offset = sel.isValid
        ? sel.extentOffset.clamp(0, text.length)
        : text.length;
    final affinity = sel.isValid ? sel.affinity : TextAffinity.downstream;
    if (key == LogicalKeyboardKey.arrowUp) {
      final onFirstLine = _isCaretOnVisualBoundary(
        text: text,
        offset: offset,
        affinity: affinity,
        checkFirstLine: true,
      );
      if (!onFirstLine) return KeyEventResult.ignored;
      return widget.controller.recallPreviousPrompt()
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      final onLastLine = _isCaretOnVisualBoundary(
        text: text,
        offset: offset,
        affinity: affinity,
        checkFirstLine: false,
      );
      if (!onLastLine) return KeyEventResult.ignored;
      return widget.controller.recallNextPrompt()
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _handleComposerKeyEvent(FocusNode node, KeyEvent event) {
    final isRepeat = event is KeyRepeatEvent;
    if (event is! KeyDownEvent && !isRepeat) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final isPrimaryMod =
        HardwareKeyboard.instance.isMetaPressed ||
        HardwareKeyboard.instance.isControlPressed;
    if (key == LogicalKeyboardKey.keyV && isPrimaryMod) {
      return _handlePasteKey(isRepeat: isRepeat);
    }
    if (!isRepeat &&
        isPrimaryMod &&
        HardwareKeyboard.instance.isShiftPressed &&
        _showSessionControls &&
        !_isSending) {
      if (key == LogicalKeyboardKey.keyM) {
        final resolved = _resolveSessionControls();
        final next = cycleSessionPermissionOption(
          widget.controller.permissionOption,
          resolved,
        );
        widget.controller.setPermissionOption(next);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyE) {
        final resolved = _resolveSessionControls();
        final next = cycleSessionEffort(widget.controller.effort, resolved);
        widget.controller.setEffort(next);
        return KeyEventResult.handled;
      }
    }
    final candidates = _visibleMentionCandidates(widget.conn);
    final showEmptySlash = _shouldShowEmptySlashPopup(candidates);
    final mentionOpen =
        candidates.isNotEmpty ||
        showEmptySlash ||
        (_activeMention != null &&
            !_mentionDismissed &&
            !_activeMention!.isSlash &&
            isFileMentionQuery(_activeMention!.query));
    if (!mentionOpen) {
      if (key == LogicalKeyboardKey.escape &&
          widget.controller.replyTarget != null) {
        widget.controller.clearReplyTarget();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.numpadEnter) {
        return _handleComposerEnterKey(isRepeat: isRepeat);
      }
      if (key == LogicalKeyboardKey.arrowUp ||
          key == LogicalKeyboardKey.arrowDown) {
        return _handleComposerHistoryKey(key);
      }
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.escape) {
      setState(() {
        _mentionDismissed = true;
        _mentionFileError = null;
      });
      return KeyEventResult.handled;
    }
    if (candidates.isEmpty) {
      if (key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.numpadEnter) {
        return _handleComposerEnterKey(isRepeat: isRepeat);
      }
      if (key == LogicalKeyboardKey.arrowUp ||
          key == LogicalKeyboardKey.arrowDown) {
        return _handleComposerHistoryKey(key);
      }
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      setState(() {
        _mentionSelectedIndex = (_mentionSelectedIndex + 1) % candidates.length;
      });
      _scheduleScrollSelectedMentionIntoView();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      setState(() {
        _mentionSelectedIndex =
            (_mentionSelectedIndex - 1 + candidates.length) % candidates.length;
      });
      _scheduleScrollSelectedMentionIntoView();
      return KeyEventResult.handled;
    }
    if (isRepeat) {
      if (key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.numpadEnter) {
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.tab ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      if (key != LogicalKeyboardKey.tab) {
        final composing = _textController.value.composing;
        if (composing.isValid && !composing.isCollapsed) {
          return KeyEventResult.ignored;
        }
      }
      final safeIdx = _mentionSelectedIndex.clamp(0, candidates.length - 1);
      _selectComposerMention(candidates[safeIdx]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _handleComposerSubmit(String _) {
    final composing = _textController.value.composing;
    if (composing.isValid && !composing.isCollapsed) return;
    final candidates = _visibleMentionCandidates(widget.conn);
    if (candidates.isNotEmpty) {
      final safeIdx = _mentionSelectedIndex.clamp(0, candidates.length - 1);
      _selectComposerMention(candidates[safeIdx]);
      return;
    }
    _sendMessage();
  }

  bool get _isRunningSlashActionForCurrentSession =>
      _runningSlashActionSessionId != null &&
      _runningSlashActionSessionId == widget.controller.currentSessionId;

  bool get _isSending =>
      _isRunningSlashActionForCurrentSession ||
      widget.sendingOverride ||
      (!widget.ignoreSessionSending && widget.session.sending);

  bool get _showSessionControls =>
      !(widget.destinationNote?.contains('计划频道') ?? false);

  TicketSummary? _activeSessionTicket() {
    if (widget.onSubmitOverride != null) {
      return _showSessionControls ? widget.detail.ticket : null;
    }
    final target = widget.controller.replyTarget;
    if (target != null && !target.isFork && target.ticketId != null) {
      return widget.board.byId(target.ticketId);
    }
    return null;
  }

  void _syncActiveReplyTicketOverrides() {
    if (widget.onSubmitOverride != null) return;
    widget.controller.syncReplyTargetTicket(
      _activeSessionTicket(),
      notify: false,
    );
  }

  ResolvedSessionControls _resolveSessionControls() {
    return resolveSessionControls(
      profiles: widget.gov.profiles,
      roles: widget.gov.roles,
      projects: widget.gov.projects,
      defaultRole: widget.gov.defaultRole,
      activeProjectScope: widget.board.selectedProjectScope,
      draftText: _textController.text,
      openTicket: _activeSessionTicket(),
      modelCatalog: widget.gov.modelCatalog,
      isAdmin: widget.conn.user?.admin == true,
    );
  }

  T? _tryRead<T>() {
    try {
      return context.read<T>();
    } catch (_) {
      return null;
    }
  }

  String? _activeRewindTicketId() {
    final detailTicketId = widget.detail.ticket?.id.trim();
    if (detailTicketId != null && detailTicketId.isNotEmpty) {
      return detailTicketId;
    }
    final openTicketId = widget.detail.openTicketId?.trim();
    if (openTicketId != null && openTicketId.isNotEmpty) {
      return openTicketId;
    }
    return null;
  }

  String _disallowedBuiltinNotice(BuiltinSlashCommandId command) {
    switch (command) {
      case BuiltinSlashCommandId.plan:
        return '当前会话不支持 /plan，请在主会话中使用 /plan';
      case BuiltinSlashCommandId.compact:
        if (widget.onSubmitOverride != null) {
          return '当前会话不支持 /compact，请在主会话中使用 /compact';
        }
        return '仅管理员可使用 /compact 压缩主会话上下文';
      case BuiltinSlashCommandId.rewind:
        return '当前没有打开的工单详情，请在工单详情中使用 /rewind';
      case BuiltinSlashCommandId.branch:
        return '当前没有打开的工单详情，请在工单详情中使用 /branch';
      case BuiltinSlashCommandId.codeReview:
        return '当前会话暂不支持 /code-review';
      case BuiltinSlashCommandId.export:
        return '当前会话暂不支持 /export，请在主会话或工单详情中使用 /export';
    }
  }

  Future<void> _runExportSlashCommand({
    required String rawText,
    required String body,
  }) async {
    final submitSessionId = widget.controller.currentSessionId;
    final isMainSession = widget.onSubmitOverride == null;
    final ticketId = isMainSession ? null : _activeRewindTicketId();
    if (!widget.conn.isConnected) {
      setState(() {
        _slashNotice = (message: '尚未连接到 Hub，无法导出转录', isError: true);
      });
      _restoreComposerFocus();
      return;
    }
    final detailBloc = ticketId != null ? _tryRead<TicketDetailBloc>() : null;
    final mainBloc = ticketId == null ? _tryRead<MainSessionBloc>() : null;
    if (ticketId != null && detailBloc == null) {
      setState(() {
        _slashNotice = (message: '工单详情未就绪，无法导出转录', isError: true);
      });
      _restoreComposerFocus();
      return;
    }
    if (ticketId == null && mainBloc == null) {
      setState(() {
        _slashNotice = (message: '主会话未就绪，无法导出转录', isError: true);
      });
      _restoreComposerFocus();
      return;
    }

    Future<TranscriptExportResult> loader({
      required bool includeTimestamps,
      required bool includeToolSummaries,
    }) {
      if (ticketId != null) {
        return detailBloc!.exportTicket(
          ticketId,
          includeTimestamps: includeTimestamps,
          includeToolSummaries: includeToolSummaries,
        );
      }
      return mainBloc!.exportConversation(
        includeTimestamps: includeTimestamps,
        includeToolSummaries: includeToolSummaries,
      );
    }

    final rawFilename = body.trim();
    if (rawFilename.isEmpty) {
      widget.controller.recordSentPrompt(rawText);
      _textController.clear();
      setState(() {
        _slashNotice = null;
      });
      await showExportTranscriptDialog(context, loader: loader);
      if (mounted) _restoreComposerFocus();
      return;
    }

    String safeFilename;
    try {
      safeFilename = sanitizeTranscriptExportFilename(
        rawFilename,
        rejectTraversal: true,
      );
    } on ArgumentError catch (e) {
      setState(() {
        _slashNotice = (
          message: e.message?.toString() ?? '文件名无效',
          isError: true,
        );
      });
      _restoreComposerFocus();
      return;
    }

    final epoch = ++_slashActionEpoch;
    setState(() {
      _runningSlashActionSessionId = submitSessionId;
      _slashNotice = null;
    });
    try {
      final result = await loader(
        includeTimestamps: true,
        includeToolSummaries: true,
      );
      if (!mounted) return;
      final savedPath = await activeTranscriptSaver.saveMarkdown(
        filename: safeFilename,
        content: result.markdown,
      );
      if (!mounted) return;
      if (widget.controller.currentSessionId != submitSessionId) {
        if (epoch == _slashActionEpoch) {
          setState(() => _runningSlashActionSessionId = null);
        }
        return;
      }
      widget.controller.recordSentPrompt(rawText);
      _textController.clear();
      setState(() {
        if (epoch == _slashActionEpoch) _runningSlashActionSessionId = null;
        _slashNotice = (
          message: savedPath != null
              ? '已导出转录到 $savedPath（${result.messageCount} 条消息）'
              : '已取消导出转录',
          isError: false,
        );
      });
      _restoreComposerFocus();
    } catch (e) {
      if (!mounted) return;
      if (widget.controller.currentSessionId != submitSessionId) {
        if (epoch == _slashActionEpoch) {
          setState(() => _runningSlashActionSessionId = null);
        }
        return;
      }
      setState(() {
        if (epoch == _slashActionEpoch) _runningSlashActionSessionId = null;
        _slashNotice = (
          message: formatHubError(e, fallbackPrefix: '导出转录失败'),
          isError: true,
        );
      });
      _restoreComposerFocus();
    }
  }

  Future<void> _runCompactSlashCommand({
    required String rawText,
    required String instructions,
  }) async {
    final submitSessionId = widget.controller.currentSessionId;
    final govBloc = _tryRead<GovernanceBloc>();
    if (!widget.conn.isConnected || govBloc == null) {
      setState(() {
        _slashNotice = (message: '尚未连接到 Hub，无法压缩主会话上下文', isError: true);
      });
      _restoreComposerFocus();
      return;
    }
    final epoch = ++_slashActionEpoch;
    setState(() {
      _runningSlashActionSessionId = submitSessionId;
      _slashNotice = null;
    });
    try {
      final ctx = await govBloc.compactMainSession(
        instructions: instructions.isEmpty ? null : instructions,
      );
      if (!mounted) return;
      final detailBloc = _tryRead<TicketDetailBloc>();
      if (detailBloc != null &&
          (detailBloc.state.contextTarget == 'main' ||
              (detailBloc.state.openTicketId == null &&
                  detailBloc.state.contextSnapshot != null))) {
        detailBloc.add(const TicketContextRequested(target: 'main'));
      }
      if (widget.controller.currentSessionId != submitSessionId) {
        if (epoch == _slashActionEpoch) {
          setState(() => _runningSlashActionSessionId = null);
        }
        return;
      }
      widget.controller.recordSentPrompt(rawText);
      _textController.clear();
      final summary = ctx != null && ctx.estimatedTokens > 0
          ? '已压缩主会话上下文（当前约 ${ctx.estimatedTokens} tokens）'
          : '已压缩主会话上下文';
      setState(() {
        if (epoch == _slashActionEpoch) _runningSlashActionSessionId = null;
        _hasNonEmptyText = false;
        _activeMention = null;
        _mentionSelectedIndex = 0;
        _mentionDismissed = false;
        _pasteError = null;
        _slashNotice = (message: summary, isError: false);
      });
      _restoreComposerFocus();
    } catch (e) {
      if (!mounted) return;
      if (widget.controller.currentSessionId != submitSessionId) {
        if (epoch == _slashActionEpoch) {
          setState(() => _runningSlashActionSessionId = null);
        }
        return;
      }
      setState(() {
        if (epoch == _slashActionEpoch) _runningSlashActionSessionId = null;
        _slashNotice = (
          message: formatHubError(e, fallbackPrefix: '压缩主会话上下文失败'),
          isError: true,
        );
      });
      _restoreComposerFocus();
    }
  }

  TicketSummary _resolveRewindTicketSummary(String ticketId) {
    final detailTicket = widget.detail.ticket;
    if (detailTicket != null && detailTicket.id == ticketId) {
      return detailTicket;
    }
    return widget.board.byId(ticketId) ??
        TicketSummary(
          id: ticketId,
          shortName: ticketId,
          title: ticketId,
          phase: TicketPhase.idle,
        );
  }

  Future<void> _runRewindSlashCommand({
    required String rawText,
    required String body,
  }) async {
    final ticketId = _activeRewindTicketId();
    if (ticketId == null) {
      setState(() {
        _slashNotice = (
          message: '当前没有打开的工单详情，请在工单详情中使用 /rewind',
          isError: true,
        );
      });
      _restoreComposerFocus();
      return;
    }
    final submitSessionId = widget.controller.currentSessionId;
    final detailBloc = _tryRead<TicketDetailBloc>();
    if (!widget.conn.isConnected || detailBloc == null) {
      setState(() {
        _slashNotice = (message: '尚未连接到 Hub，无法回退检查点', isError: true);
      });
      _restoreComposerFocus();
      return;
    }
    final checkpointId = body.isEmpty ? null : body.split(RegExp(r'\s+')).first;
    if (checkpointId == null) {
      widget.controller.recordSentPrompt(rawText);
      _textController.clear();
      setState(() {
        _hasNonEmptyText = false;
        _activeMention = null;
        _mentionSelectedIndex = 0;
        _mentionDismissed = false;
        _pasteError = null;
        _slashNotice = null;
      });
      await showCheckpointRewindDialog(
        context,
        ticket: _resolveRewindTicketSummary(ticketId),
      );
      if (mounted && widget.controller.currentSessionId == submitSessionId) {
        _restoreComposerFocus();
      }
      return;
    }

    final confirmed = await showConfirmActionDialog(
      context,
      title: '确定恢复到检查点 $checkpointId？',
      description:
          '系统会在恢复前自动创建一个回退前安全检查点，然后把工单 $ticketId 的工作区文件恢复到检查点 $checkpointId 的状态（不会修改 Git 分支提交历史与暂存区，恢复后请重新检查 git status）。',
      confirmLabel: '确认恢复',
      destructive: true,
      confirmButtonKey: const Key('shell.rewindDialog.confirmRestore'),
    );
    if (!mounted) return;
    if (!confirmed || widget.controller.currentSessionId != submitSessionId) {
      if (widget.controller.currentSessionId == submitSessionId) {
        _restoreComposerFocus();
      }
      return;
    }

    final epoch = ++_slashActionEpoch;
    setState(() {
      _runningSlashActionSessionId = submitSessionId;
      _slashNotice = null;
    });
    try {
      final result = await detailBloc.rewindTicketNow(
        ticketId: ticketId,
        checkpointId: checkpointId,
      );
      if (!mounted) return;
      if (widget.controller.currentSessionId != submitSessionId) {
        if (epoch == _slashActionEpoch) {
          setState(() => _runningSlashActionSessionId = null);
        }
        return;
      }
      widget.controller.recordSentPrompt(rawText);
      _textController.clear();
      final restoredId = result.restoredCheckpoint.id.isNotEmpty
          ? result.restoredCheckpoint.id
          : '最近检查点';
      final safetySuffix = result.safetyCheckpoint.id.isNotEmpty
          ? '（安全备份：${result.safetyCheckpoint.id}）'
          : '';
      setState(() {
        if (epoch == _slashActionEpoch) _runningSlashActionSessionId = null;
        _hasNonEmptyText = false;
        _activeMention = null;
        _mentionSelectedIndex = 0;
        _mentionDismissed = false;
        _pasteError = null;
        _slashNotice = (
          message: '已将工单 $ticketId 回退至检查点 $restoredId$safetySuffix',
          isError: false,
        );
      });
      _restoreComposerFocus();
    } catch (e) {
      if (!mounted) return;
      if (widget.controller.currentSessionId != submitSessionId) {
        if (epoch == _slashActionEpoch) {
          setState(() => _runningSlashActionSessionId = null);
        }
        return;
      }
      setState(() {
        if (epoch == _slashActionEpoch) _runningSlashActionSessionId = null;
        _slashNotice = (
          message: formatHubError(e, fallbackPrefix: '回退检查点失败'),
          isError: true,
        );
      });
      _restoreComposerFocus();
    }
  }

  Future<void> _runBranchSlashCommand({
    required String rawText,
    required String body,
  }) async {
    final ticketId = _activeRewindTicketId();
    if (ticketId == null) {
      setState(() {
        _slashNotice = (
          message: '当前没有打开的工单详情，请在工单详情中使用 /branch',
          isError: true,
        );
      });
      _restoreComposerFocus();
      return;
    }
    final submitSessionId = widget.controller.currentSessionId;
    final detailBloc = _tryRead<TicketDetailBloc>();
    if (!widget.conn.isConnected || detailBloc == null) {
      setState(() {
        _slashNotice = (message: '尚未连接到 Hub，无法创建分支工单', isError: true);
      });
      _restoreComposerFocus();
      return;
    }
    final branchName = body.trim().isEmpty ? null : body.trim();
    final epoch = ++_slashActionEpoch;
    setState(() {
      _runningSlashActionSessionId = submitSessionId;
      _slashNotice = null;
    });
    try {
      final result = await detailBloc.branchTicketNow(
        ticketId: ticketId,
        name: branchName,
      );
      if (!mounted) return;
      if (widget.controller.currentSessionId != submitSessionId) {
        if (epoch == _slashActionEpoch) {
          setState(() => _runningSlashActionSessionId = null);
        }
        return;
      }
      widget.controller.recordSentPrompt(rawText);
      _textController.clear();
      setState(() {
        if (epoch == _slashActionEpoch) _runningSlashActionSessionId = null;
        _hasNonEmptyText = false;
        _activeMention = null;
        _mentionSelectedIndex = 0;
        _mentionDismissed = false;
        _pasteError = null;
        _slashNotice = (
          message: '已创建分支工单 ${result.ticket.id}（父工单：$ticketId）',
          isError: false,
        );
      });
      openTicketInRightPanel(context, result.ticket.id);
      _restoreComposerFocus();
    } catch (e) {
      if (!mounted) return;
      if (widget.controller.currentSessionId != submitSessionId) {
        if (epoch == _slashActionEpoch) {
          setState(() => _runningSlashActionSessionId = null);
        }
        return;
      }
      setState(() {
        if (epoch == _slashActionEpoch) _runningSlashActionSessionId = null;
        _slashNotice = (
          message: formatHubError(e, fallbackPrefix: '创建分支工单失败'),
          isError: true,
        );
      });
      _restoreComposerFocus();
    }
  }

  Future<void> _runSkillSlashCommand({
    required String rawText,
    required LocalSkillSummaryView skill,
    required String arguments,
    required List<ImageAttachmentView> images,
    required ComposerReplyTarget? replyTarget,
  }) async {
    final submitSessionId = widget.controller.currentSessionId;
    final govBloc = _tryRead<GovernanceBloc>();
    if (!widget.conn.isConnected || govBloc == null) {
      setState(() {
        _slashNotice = (
          message: '尚未连接到 Hub，无法读取本地技能 /${skill.name}',
          isError: true,
        );
      });
      _restoreComposerFocus();
      return;
    }
    final skillPath = skill.files.contains('SKILL.md')
        ? 'SKILL.md'
        : (skill.files.isNotEmpty ? skill.files.first : 'SKILL.md');
    final epoch = ++_slashActionEpoch;
    setState(() {
      _runningSlashActionSessionId = submitSessionId;
      _slashNotice = null;
    });
    try {
      final file = await govBloc.readSkillFile(
        name: skill.name,
        path: skillPath,
      );
      if (!mounted) return;
      if (widget.controller.currentSessionId != submitSessionId) {
        if (epoch == _slashActionEpoch) {
          setState(() => _runningSlashActionSessionId = null);
        }
        return;
      }
      if (file == null || file.content.trim().isEmpty) {
        setState(() {
          if (epoch == _slashActionEpoch) _runningSlashActionSessionId = null;
          _slashNotice = (
            message: '未能读取技能 ${skill.name} 的指令文件（$skillPath）',
            isError: true,
          );
        });
        _restoreComposerFocus();
        return;
      }
      final expandedPrompt = formatExpandedSkillPrompt(
        skillName: skill.name,
        skillContent: file.content,
        arguments: arguments,
      );
      if (epoch == _slashActionEpoch) _runningSlashActionSessionId = null;
      _dispatchComposedMessage(
        dispatchText: expandedPrompt,
        historyText: rawText,
        images: images,
        target: replyTarget,
      );
    } catch (e) {
      if (!mounted) return;
      if (widget.controller.currentSessionId != submitSessionId) {
        if (epoch == _slashActionEpoch) {
          setState(() => _runningSlashActionSessionId = null);
        }
        return;
      }
      setState(() {
        if (epoch == _slashActionEpoch) _runningSlashActionSessionId = null;
        _slashNotice = (
          message: formatHubError(e, fallbackPrefix: '读取技能 ${skill.name} 失败'),
          isError: true,
        );
      });
      _restoreComposerFocus();
    }
  }

  Future<void> _runCodeReviewSlashCommand({
    required String rawText,
    required String body,
    required List<ImageAttachmentView> images,
    required ComposerReplyTarget? replyTarget,
  }) async {
    final submitSessionId = widget.controller.currentSessionId;
    final parsedArgs = parseCodeReviewArguments(body);

    // Resolve repository path and diff scope from open Git Diff tab, mentioned
    // project, or default dock context.
    String? repoPath;
    String? repoLabel;
    var scope = 'working';
    String? baseRef;
    String? sourceRef;
    String? targetRef;
    String? compareMode;

    final dockState = _tryRead<RightDockCubit>()?.state;
    RightPanelTab? diffTab;
    if (dockState != null) {
      if (dockState.activeTab?.kind == RightPanelTabKind.diff) {
        diffTab = dockState.activeTab;
      } else {
        for (final t in dockState.tabs) {
          if (t.kind == RightPanelTabKind.diff) {
            diffTab = t;
            break;
          }
        }
      }
    }
    if (diffTab != null) {
      if (diffTab.diffTargets.isNotEmpty) {
        final primary = diffTab.diffTargets.first;
        repoPath = primary.repoPath.trim();
        repoLabel = primary.label?.trim().isNotEmpty == true
            ? primary.label!.trim()
            : diffTab.projectName?.trim();
        scope = primary.scope;
        sourceRef = primary.sourceRef;
        targetRef = primary.targetRef;
        compareMode = primary.compareMode;
      } else if (diffTab.rootPath?.trim().isNotEmpty == true) {
        repoPath = diffTab.rootPath!.trim();
        repoLabel = diffTab.projectName?.trim();
      }
    }

    if (repoPath == null || repoPath.isEmpty) {
      final mentions = extractComposerContextMentions(
        text: rawText,
        projects: widget.gov.projects,
        roles: widget.gov.roles,
        plans: widget.plans.plans,
      );
      if (mentions.projects.isNotEmpty) {
        final mentionedName = mentions.projects.first;
        for (final p in widget.gov.projects) {
          if (p.isLocal &&
              p.name == mentionedName &&
              (p.path?.trim().isNotEmpty ?? false)) {
            repoPath = p.path!.trim();
            repoLabel = p.name;
            break;
          }
        }
      }
    }

    if (repoPath == null || repoPath.isEmpty) {
      final selectedTicket = _tryRead<TicketDetailBloc>()?.state.ticket;
      final resolved = resolveDefaultDockContext(
        selectedTicket: selectedTicket,
        selectedProjectScope: widget.board.selectedProjectScope,
        projects: widget.gov.projects,
      );
      repoPath = resolved.path?.trim();
      repoLabel = resolved.projectName?.trim();
    }

    final changedFiles = <String>[];
    String? reviewMdPath;
    String? reviewMdContent;

    final fs =
        _tryRead<ConnectionBloc>()?.currentSession.repositories?.workspaceFs;
    if (widget.conn.isConnected &&
        fs != null &&
        repoPath != null &&
        repoPath.isNotEmpty) {
      final epoch = ++_slashActionEpoch;
      setState(() {
        _runningSlashActionSessionId = submitSessionId;
        _slashNotice = null;
      });
      try {
        final status = await fs.gitStatus(
          path: repoPath,
          scope: scope,
          sourceRef: sourceRef,
          targetRef: targetRef,
          compareMode: compareMode,
        );
        if (!mounted ||
            epoch != _slashActionEpoch ||
            widget.controller.currentSessionId != submitSessionId) {
          if (mounted && epoch == _slashActionEpoch) {
            setState(() => _runningSlashActionSessionId = null);
          }
          return;
        }
        if (status.repoRoot.trim().isNotEmpty) {
          repoPath = status.repoRoot.trim();
        }
        baseRef = status.baseRef ?? baseRef;
        for (final f in status.files) {
          if (f.path.trim().isNotEmpty) changedFiles.add(f.path.trim());
        }
      } catch (_) {
        if (!mounted ||
            epoch != _slashActionEpoch ||
            widget.controller.currentSessionId != submitSessionId) {
          if (mounted && epoch == _slashActionEpoch) {
            setState(() => _runningSlashActionSessionId = null);
          }
          return;
        }
        // Proceed with the best available context when git status fails.
      }
      if (repoPath != null && repoPath.isNotEmpty) {
        try {
          final mdPath = '${repoPath.replaceAll(RegExp(r'/+$'), '')}/REVIEW.md';
          final preview = await fs.readFile(path: mdPath, maxBytes: 16384);
          final trimmedReview = preview.content?.trim() ?? '';
          if (trimmedReview.isNotEmpty) {
            reviewMdPath = mdPath;
            reviewMdContent = trimmedReview;
          }
        } catch (_) {
          // REVIEW.md is optional.
        }
      }
      if (!mounted || epoch != _slashActionEpoch) return;
      _runningSlashActionSessionId = null;
      if (widget.controller.currentSessionId != submitSessionId) {
        setState(() {});
        return;
      }
    }

    final prompt = formatAiCodeReviewPrompt(
      repoPath: repoPath,
      repoLabel: repoLabel,
      scope: scope,
      baseRef: baseRef,
      sourceRef: sourceRef,
      targetRef: targetRef,
      compareMode: compareMode,
      changedFiles: changedFiles,
      autoFix: parsedArgs.autoFix,
      focusNotes: parsedArgs.focusNotes,
      reviewMdPath: reviewMdPath,
      reviewMdContent: reviewMdContent,
    );

    _dispatchComposedMessage(
      dispatchText: prompt,
      historyText: rawText,
      images: images,
      target: replyTarget,
    );
  }

  void _sendMessage() {
    final text = _textController.text.trim();
    final images = List<ImageAttachmentView>.unmodifiable(_stagedImages);
    if ((text.isEmpty && images.isEmpty) || _isSending) return;
    final target = widget.controller.replyTarget;
    final parsedSlash = parseLeadingSlashInvocation(
      text,
      skills: widget.gov.skills,
      allowedBuiltinCommands: _allowedBuiltinSlashCommands,
    );
    if (parsedSlash != null) {
      if (parsedSlash.builtinCommand == BuiltinSlashCommandId.compact) {
        unawaited(
          _runCompactSlashCommand(
            rawText: text,
            instructions: parsedSlash.body,
          ),
        );
        return;
      }
      if (parsedSlash.builtinCommand == BuiltinSlashCommandId.rewind) {
        unawaited(
          _runRewindSlashCommand(rawText: text, body: parsedSlash.body),
        );
        return;
      }
      if (parsedSlash.builtinCommand == BuiltinSlashCommandId.branch) {
        unawaited(
          _runBranchSlashCommand(rawText: text, body: parsedSlash.body),
        );
        return;
      }
      if (parsedSlash.builtinCommand == BuiltinSlashCommandId.codeReview) {
        unawaited(
          _runCodeReviewSlashCommand(
            rawText: text,
            body: parsedSlash.body,
            images: images,
            replyTarget: target,
          ),
        );
        return;
      }
      if (parsedSlash.builtinCommand == BuiltinSlashCommandId.export) {
        unawaited(
          _runExportSlashCommand(rawText: text, body: parsedSlash.body),
        );
        return;
      }
      if (parsedSlash.isSkill) {
        unawaited(
          _runSkillSlashCommand(
            rawText: text,
            skill: parsedSlash.skill!,
            arguments: parsedSlash.body,
            images: images,
            replyTarget: target,
          ),
        );
        return;
      }
    } else {
      final disallowedBuiltin = parseLeadingSlashInvocation(
        text,
        skills: const [],
        allowedBuiltinCommands: allBuiltinSlashCommands,
      )?.builtinCommand;
      if (disallowedBuiltin != null) {
        setState(() {
          _slashNotice = (
            message: _disallowedBuiltinNotice(disallowedBuiltin),
            isError: true,
          );
        });
        _restoreComposerFocus();
        return;
      }
    }
    final dispatchText = injectOpenTodosIntoMessage(text, widget.detail.todos);
    _dispatchComposedMessage(
      dispatchText: dispatchText,
      historyText: text,
      images: images,
      target: target,
    );
  }

  void _dispatchComposedMessage({
    required String dispatchText,
    required String historyText,
    required List<ImageAttachmentView> images,
    required ComposerReplyTarget? target,
  }) {
    _lastSentReplyTarget = target;
    _lastSentImages = images.isNotEmpty ? images : null;
    _lastSentDispatchText = dispatchText;
    _lastSentRawDraftText = historyText;
    final overrides = _showSessionControls
        ? resolveSessionOverridePayload(
            selectedPermission: widget.controller.permissionOption,
            selectedEffort: widget.controller.effort,
            resolved: _resolveSessionControls(),
            openTicket: _activeSessionTicket(),
            permissionTouched: widget.controller.isPermissionTouched(),
            effortTouched: widget.controller.isEffortTouched(),
          )
        : SessionOverridePayload.empty;
    widget.controller.setLastSubmissionOverrides(overrides);
    final override = widget.onSubmitOverride;
    if (override != null) {
      final handled = override(
        text: dispatchText,
        draftText: historyText,
        images: images,
        replyTarget: target,
      );
      if (handled) {
        _pendingSendHistoryPrompt = historyText;
        _pendingSendHistoryAdded = widget.controller.recordSentPrompt(
          historyText,
        );
        if (target != null) widget.controller.clearReplyTarget(notify: false);
        widget.controller.clearStagedImages(notify: false);
        _textController.clear();
        setState(() {
          _hasNonEmptyText = false;
          _activeMention = null;
          _mentionSelectedIndex = 0;
          _mentionDismissed = false;
          _pasteError = null;
          _slashNotice = null;
        });
        widget.onMessageSent();
        return;
      }
    }
    final board = widget.board;
    if (target != null) {
      final targetTicket = board.byId(target.ticketId);
      if (target.isPlanTarget) {
        context.read<MainSessionBloc>().add(
          MainSessionAskSubmitted(
            text: dispatchText,
            draftText: historyText,
            scope: board.selectedProjectScope,
            replyToId: target.conversationId,
            fork: false,
            images: images,
            permissionMode: overrides.permissionMode,
            sandboxPolicy: overrides.sandboxPolicy,
            effort: overrides.effort,
          ),
        );
      } else if (!target.isFork && target.ticketId != null) {
        context.read<MainSessionBloc>().add(
          MainSessionReplySubmitted(
            ticketId: target.ticketId!,
            text: dispatchText,
            draftText: historyText,
            reopen: targetTicket?.phase.isInactive == true,
            replyToId: target.conversationId,
            to: 'main',
            images: images,
            permissionMode: overrides.permissionMode,
            sandboxPolicy: overrides.sandboxPolicy,
            effort: overrides.effort,
            clearPermissionMode: overrides.clearPermissionMode,
            clearSandboxPolicy: overrides.clearSandboxPolicy,
            clearEffort: overrides.clearEffort,
          ),
        );
      } else {
        context.read<MainSessionBloc>().add(
          MainSessionAskSubmitted(
            text: dispatchText,
            draftText: historyText,
            scope: board.selectedProjectScope,
            replyToId: target.conversationId,
            fork: true,
            images: images,
            permissionMode: overrides.permissionMode,
            sandboxPolicy: overrides.sandboxPolicy,
            effort: overrides.effort,
          ),
        );
      }
      widget.controller.clearReplyTarget();
    } else {
      context.read<MainSessionBloc>().add(
        MainSessionAskSubmitted(
          text: dispatchText,
          draftText: historyText,
          scope: board.selectedProjectScope,
          images: images,
          permissionMode: overrides.permissionMode,
          sandboxPolicy: overrides.sandboxPolicy,
          effort: overrides.effort,
        ),
      );
    }
    _pendingSendHistoryPrompt = historyText;
    _pendingSendHistoryAdded = widget.controller.recordSentPrompt(historyText);
    widget.controller.clearStagedImages(notify: false);
    _textController.clear();
    setState(() {
      _hasNonEmptyText = false;
      _activeMention = null;
      _mentionSelectedIndex = 0;
      _mentionDismissed = false;
      _pasteError = null;
      _slashNotice = null;
    });
    widget.onMessageSent();
  }

  Future<void> _pickImageAttachments() async {
    try {
      final picked = await _imagePicker.pickImages(
        maxImageBytes: maxStagedImageBytes,
      );
      if (!mounted) return;
      if (picked.isEmpty) {
        _composerFocus.requestFocus();
        return;
      }
      _stagePickedImages(picked);
      _composerFocus.requestFocus();
    } on MissingPluginException {
      if (!mounted) return;
      setState(() {
        _pasteError = '当前环境无法打开图片选择器';
      });
      _composerFocus.requestFocus();
    } on PlatformException {
      if (!mounted) return;
      setState(() {
        _pasteError = '打开图片选择器失败，请重试';
      });
      _composerFocus.requestFocus();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _pasteError = '读取所选图片失败，请重试';
      });
      _composerFocus.requestFocus();
    }
  }

  Future<void> _pickLocalAttachment() async {
    if (!NativeDirectoryPicker.shouldPreferNative(hubUrl: widget.conn.hubUrl)) {
      setState(() {
        _pasteError = '当前会话不支持选择本地文件，请使用 @file: 搜索工作区文件';
      });
      _composerFocus.requestFocus();
      return;
    }
    try {
      final path = await NativeDirectoryPicker.pickFile(prompt: '选择文件');
      if (!mounted) return;
      if (path == null || path.trim().isEmpty) {
        _composerFocus.requestFocus();
        return;
      }
      final token = formatFileMentionToken(path);
      if (token.isNotEmpty) {
        widget.controller.insertToken('$token ');
      }
    } on MissingPluginException {
      if (!mounted) return;
      setState(() {
        _pasteError = '无法打开本地文件选择器，请重试或使用 @file: 搜索工作区文件';
      });
      _composerFocus.requestFocus();
    } on PlatformException {
      if (!mounted) return;
      setState(() {
        _pasteError = '无法打开本地文件选择器，请重试或使用 @file: 搜索工作区文件';
      });
      _composerFocus.requestFocus();
    }
  }

  void _handleAttachMenuSelected(String action) {
    switch (action) {
      case 'image':
        unawaited(_pickImageAttachments());
      case 'file':
        unawaited(_pickLocalAttachment());
      case 'workspace_file':
        widget.controller.insertToken('@file:');
      case 'mention':
        widget.controller.insertToken('@');
    }
  }

  void _applySelectedRole(String? roleName) {
    var text = _textController.text;
    for (final role in widget.gov.roles) {
      final token = '@${role.name}';
      text = text.replaceAll(
        RegExp('(^|\\s)${RegExp.escape(token)}(?=\\s|\$)'),
        r'$1',
      );
    }
    text = text.replaceAll(RegExp(r' {2,}'), ' ').trimLeft();
    final nextText = roleName == null
        ? text
        : (text.isEmpty ? '@$roleName ' : '@$roleName $text');
    _textController.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextText.length),
    );
    _composerFocus.requestFocus();
  }

  List<SaMenuEntry> _attachMenuItems() {
    final canAttachLocalFile = NativeDirectoryPicker.shouldPreferNative(
      hubUrl: widget.conn.hubUrl,
    );
    return <SaMenuEntry>[
      SaMenuItem(
        key: const Key('shell.composer.attachImage'),
        icon: const Icon(LucideIcons.image, size: 15),
        label: '插入图片',
        onSelected: () => _handleAttachMenuSelected('image'),
      ),
      if (canAttachLocalFile)
        SaMenuItem(
          key: const Key('shell.composer.attachLocalFile'),
          icon: const Icon(LucideIcons.paperclip, size: 15),
          label: '添加本地文件',
          onSelected: () => _handleAttachMenuSelected('file'),
        ),
      SaMenuItem(
        key: const Key('shell.composer.attachWorkspaceFile'),
        icon: const Icon(LucideIcons.fileText, size: 15),
        label: '搜索工作区文件 (@file:)',
        onSelected: () => _handleAttachMenuSelected('workspace_file'),
      ),
      SaMenuItem(
        key: const Key('shell.composer.mentionAction'),
        icon: const Icon(LucideIcons.atSign, size: 15),
        label: '提及项目或角色 (@)',
        onSelected: () => _handleAttachMenuSelected('mention'),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final conn = widget.conn;
    final target = widget.controller.replyTarget;
    final targetTicket = widget.board.byId(target?.ticketId);
    final targetTicketInactive = targetTicket?.phase.isInactive == true;
    final targetTicketArchived = targetTicket?.phase.isArchived == true;
    final sending = _isSending;
    final hasText =
        _hasNonEmptyText ||
        _textController.text.trim().isNotEmpty ||
        _stagedImages.isNotEmpty;
    final mentionCandidates = _visibleMentionCandidates(conn);
    final isSlashMention = _activeMention?.isSlash == true;
    final activeFileMentionError =
        (_activeMention != null &&
            !_mentionDismissed &&
            !isSlashMention &&
            isFileMentionQuery(_activeMention!.query))
        ? _mentionFileError
        : null;
    final showEmptyFileMention =
        !_searchingMentionFiles &&
        activeFileMentionError == null &&
        mentionCandidates.isEmpty &&
        _activeMention != null &&
        !_mentionDismissed &&
        !isSlashMention &&
        isFileMentionQuery(_activeMention!.query);
    final showEmptySlashMention = _shouldShowEmptySlashPopup(mentionCandidates);
    final hint =
        widget.hintOverride ??
        (target != null
            ? (target.isFork
                  ? '输入新任务内容（Enter 发送 · Shift+Enter 换行）…'
                  : targetTicketArchived
                  ? '输入回复，发送后将自动取消归档并继续…'
                  : targetTicketInactive
                  ? '输入回复，发送后将重新打开原工单并继续…'
                  : '输入回复内容（Enter 发送 · Shift+Enter 换行）…')
            : (widget.gov.projects.isNotEmpty || widget.gov.roles.isNotEmpty
                  ? '说说你想做什么（Enter 发送 · Shift+Enter 换行 · @ 指定项目或角色）…'
                  : '说说你想做什么（Enter 发送 · Shift+Enter 换行）…'));

    final tokens = context.visualTokens;
    final sa = context.saTokens;
    final dropEnabled = !sending && _isCurrentRoute && !_isBackgroundBlocked;
    final showDropOverlay = _isDraggingFiles && dropEnabled;

    final horizontalPadding = MediaQuery.sizeOf(context).width < 600
        ? 14.0
        : 24.0;
    final composerMaxWidth = widget.maxWidth ?? AppVisualTokens.readingMaxWidth;
    final destinationBadge = widget.destinationBadge?.trim();
    final destinationMeta = widget.destinationMeta?.trim();
    final destinationNote = widget.destinationNote?.trim();
    final showDestinationChrome =
        (destinationBadge != null && destinationBadge.isNotEmpty) ||
        (destinationNote != null && destinationNote.isNotEmpty);
    const cardRadius = SaTokens.radiusLg;
    final borderColor = showDropOverlay
        ? tokens.statusInfoBorder
        : (_isFocused ? sa.outline : sa.outlineVariant);
    return Container(
      padding: EdgeInsets.fromLTRB(horizontalPadding, 4, horizontalPadding, 14),
      child: Align(
        alignment: Alignment.center,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: composerMaxWidth),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (mentionCandidates.isNotEmpty ||
                  _searchingMentionFiles ||
                  activeFileMentionError != null ||
                  showEmptyFileMention ||
                  showEmptySlashMention)
                ComposerMentionPopup(
                  conn: conn,
                  gov: widget.gov,
                  candidates: mentionCandidates,
                  query: _activeMention?.query ?? '',
                  selectedIndex: _mentionSelectedIndex,
                  searchingFiles: _searchingMentionFiles,
                  isSlashMode: isSlashMention,
                  fileSearchError: activeFileMentionError,
                  onRetryFileSearch: activeFileMentionError != null
                      ? _retryFileSearch
                      : null,
                  scrollController: _mentionScrollController,
                  itemKeyFor: (suffix) => _mentionItemKeys.putIfAbsent(
                    suffix,
                    () => GlobalKey(debugLabel: 'mention:$suffix'),
                  ),
                  onSelect: _selectComposerMention,
                ),
              AccessiblePopoverMenu(
                controller: _attachPopoverController,
                childFocusNode: _attachTriggerFocusNode,
                alignEnd: false,
                popupGap: 8,
                entriesBuilder: (_) => _attachMenuItems(),
                triggerBuilder: (_, _, _, _) => Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    DropTarget(
                      enable: dropEnabled,
                      onDragEntered: (_) {
                        if (!dropEnabled || _isDraggingFiles) return;
                        setState(() => _isDraggingFiles = true);
                      },
                      onDragExited: (_) {
                        _clearDraggingFiles();
                      },
                      onDragDone: (details) {
                        _clearDraggingFiles();
                        if (!dropEnabled) return;
                        unawaited(_handleDroppedFiles(details.files));
                      },
                      child: AnimatedContainer(
                        key: const Key('shell.composerCard'),
                        duration: const Duration(milliseconds: 140),
                        decoration: BoxDecoration(
                          color: sa.surface,
                          borderRadius: BorderRadius.circular(cardRadius),
                        ),
                        foregroundDecoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(cardRadius),
                          border: Border.all(color: borderColor),
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(cardRadius),
                          child: Stack(
                            children: [
                              AnimatedOpacity(
                                duration: const Duration(milliseconds: 140),
                                opacity: showDropOverlay ? 0.35 : 1.0,
                                child: Material(
                                  type: MaterialType.transparency,
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      if (showDestinationChrome)
                                        Container(
                                          key: const Key(
                                            'shell.composerDestinationBar',
                                          ),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 7,
                                          ),
                                          decoration: BoxDecoration(
                                            color: sa.surfaceContainer,
                                            border: Border(
                                              bottom: BorderSide(
                                                color: sa.outlineVariant,
                                              ),
                                            ),
                                          ),
                                          child: Row(
                                            children: [
                                              Expanded(
                                                child: Row(
                                                  children: [
                                                    if (destinationBadge !=
                                                            null &&
                                                        destinationBadge
                                                            .isNotEmpty) ...[
                                                      Flexible(
                                                        flex: 2,
                                                        child: Text(
                                                          destinationBadge,
                                                          maxLines: 1,
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                          style:
                                                              buildMonoTextStyle(
                                                                fontSize: 12,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w500,
                                                                color: sa
                                                                    .onSurface,
                                                              ),
                                                        ),
                                                      ),
                                                      if (destinationMeta !=
                                                              null &&
                                                          destinationMeta
                                                              .isNotEmpty) ...[
                                                        const SizedBox(
                                                          width: 6,
                                                        ),
                                                        Text(
                                                          '·',
                                                          style: TextStyle(
                                                            fontSize: 12,
                                                            color: sa
                                                                .onSurfaceVariant,
                                                          ),
                                                        ),
                                                        const SizedBox(
                                                          width: 6,
                                                        ),
                                                        Flexible(
                                                          child: Text(
                                                            destinationMeta,
                                                            maxLines: 1,
                                                            overflow:
                                                                TextOverflow
                                                                    .ellipsis,
                                                            style: buildMonoTextStyle(
                                                              fontSize: 12,
                                                              color: sa
                                                                  .onSurfaceVariant,
                                                            ),
                                                          ),
                                                        ),
                                                      ],
                                                    ],
                                                  ],
                                                ),
                                              ),
                                              if (destinationNote != null &&
                                                  destinationNote
                                                      .isNotEmpty) ...[
                                                const SizedBox(width: 8),
                                                Flexible(
                                                  child: Text(
                                                    destinationNote,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    textAlign: TextAlign.right,
                                                    style: TextStyle(
                                                      fontSize: 12,
                                                      color:
                                                          sa.onSurfaceVariant,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ],
                                          ),
                                        ),
                                      if (target != null)
                                        _ComposerReplyHeader(
                                          target: target,
                                          targetTicketInactive:
                                              targetTicketInactive,
                                          onJumpToMessage:
                                              target.jumpTargetId != null
                                              ? () => widget.onJumpToMessage(
                                                  target.jumpTargetId!,
                                                )
                                              : null,
                                          onToggleReplyMode:
                                              widget.controller.toggleReplyMode,
                                          onClearReplyTarget: widget
                                              .controller
                                              .clearReplyTarget,
                                        ),
                                      if (!_contextMentions.isEmpty)
                                        ComposerContextChips(
                                          mentions: _contextMentions,
                                          openTodoCount:
                                              widget.detail.openTodoCount,
                                          onRemove: _removeContextMention,
                                          padding: const EdgeInsets.fromLTRB(
                                            12,
                                            10,
                                            12,
                                            0,
                                          ),
                                        ),
                                      if (_slashNotice != null)
                                        _ComposerSlashNotice(
                                          message: _slashNotice!.message,
                                          isError: _slashNotice!.isError,
                                          onDismiss: () {
                                            setState(() => _slashNotice = null);
                                            _composerFocus.requestFocus();
                                          },
                                        ),
                                      if (_stagedImages.isNotEmpty ||
                                          _pasteError != null)
                                        _ComposerImageStaging(
                                          images: _stagedImages,
                                          error: _pasteError,
                                          onRemove: (index) {
                                            widget.controller
                                                .removeStagedImageAt(
                                                  index,
                                                  notify: false,
                                                );
                                            setState(() {
                                              if (_stagedImages.isEmpty) {
                                                _pasteError = null;
                                              }
                                            });
                                            // Tapping the remove button costs the field its focus;
                                            // hand it back so the user can keep typing and pasting.
                                            _composerFocus.requestFocus();
                                          },
                                          onDismissError: () {
                                            setState(() => _pasteError = null);
                                            _composerFocus.requestFocus();
                                          },
                                        ),
                                      Listener(
                                        behavior: HitTestBehavior.translucent,
                                        onPointerDown: sending
                                            ? null
                                            : (_) {
                                                _attachPopoverController.hide();
                                                _composerFocus.requestFocus();
                                              },
                                        child: Semantics(
                                          key: _composerFieldContainerKey,
                                          label: '消息输入框',
                                          child: SaTextField(
                                            key: const Key(
                                              'shell.composerField',
                                            ),
                                            controller: _textController,
                                            focusNode: _composerFocus,
                                            enabled: !sending,
                                            bare: true,
                                            minLines: 2,
                                            maxLines: 6,
                                            keyboardType:
                                                TextInputType.multiline,
                                            textInputAction:
                                                TextInputAction.newline,
                                            onTapOutside: (_) =>
                                                _composerFocus.unfocus(),
                                            onSubmitted: _handleComposerSubmit,
                                            hint: hint,
                                            contentPadding:
                                                const EdgeInsets.fromLTRB(
                                                  14,
                                                  12,
                                                  14,
                                                  10,
                                                ),
                                            textStyle: const TextStyle(
                                              fontSize: 13.5,
                                              height: 1.5,
                                            ),
                                          ),
                                        ),
                                      ),
                                      Container(
                                        decoration: BoxDecoration(
                                          border: Border(
                                            top: BorderSide(
                                              color: sa.outlineVariant,
                                            ),
                                          ),
                                        ),
                                        padding: const EdgeInsets.fromLTRB(
                                          8,
                                          6,
                                          8,
                                          8,
                                        ),
                                        child: Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.center,
                                          children: [
                                            Expanded(
                                              child: SingleChildScrollView(
                                                scrollDirection:
                                                    Axis.horizontal,
                                                child: Row(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.center,
                                                  children: [
                                                    AccessiblePopoverTrigger(
                                                      controller:
                                                          _attachPopoverController,
                                                      focusNode:
                                                          _attachTriggerFocusNode,
                                                      builder:
                                                          (
                                                            context,
                                                            isAttachMenuOpen,
                                                            attachFocusNode,
                                                            toggleAttachMenu,
                                                          ) => AppIconButton.compact(
                                                            key: const Key(
                                                              'shell.composer.attachMenuButton',
                                                            ),
                                                            focusNode:
                                                                attachFocusNode,
                                                            expanded:
                                                                isAttachMenuOpen,
                                                            semanticLabel:
                                                                '插入图片、文件或 @提及',
                                                            borderRadius:
                                                                BorderRadius.circular(
                                                                  AppVisualTokens
                                                                      .radiusFull,
                                                                ),
                                                            constraints:
                                                                const BoxConstraints.tightFor(
                                                                  width: 32,
                                                                  height: 32,
                                                                ),
                                                            padding:
                                                                EdgeInsets.zero,
                                                            onPress: sending
                                                                ? null
                                                                : () {
                                                                    if (!isAttachMenuOpen) {
                                                                      widget
                                                                          .onOverlayOpened
                                                                          ?.call();
                                                                    }
                                                                    toggleAttachMenu();
                                                                  },
                                                            child: Icon(
                                                              LucideIcons.plus,
                                                              size: 18,
                                                              color: sending
                                                                  ? tokens
                                                                        .textTertiary
                                                                  : tokens
                                                                        .textSecondary,
                                                            ),
                                                          ),
                                                    ),
                                                    if (widget
                                                            .onSubmitOverride ==
                                                        null) ...[
                                                      const SizedBox(width: 4),
                                                      ComposerRoutingBar(
                                                        isTicketMode: false,
                                                        openTicket: null,
                                                        draftText:
                                                            _textController
                                                                .text,
                                                        roles: widget.gov.roles,
                                                        projects:
                                                            widget.gov.projects,
                                                        defaultRole: widget
                                                            .gov
                                                            .defaultRole,
                                                        activeProjectScope: widget
                                                            .board
                                                            .selectedProjectScope,
                                                        onSelectRole:
                                                            _applySelectedRole,
                                                      ),
                                                    ],
                                                    if (_showSessionControls) ...[
                                                      const SizedBox(width: 4),
                                                      ComposerSessionControls(
                                                        resolved:
                                                            _resolveSessionControls(),
                                                        selectedPermission: widget
                                                            .controller
                                                            .permissionOption,
                                                        selectedEffort: widget
                                                            .controller
                                                            .effort,
                                                        disabled: sending,
                                                        onSelectPermission:
                                                            (opt) => widget
                                                                .controller
                                                                .setPermissionOption(
                                                                  opt,
                                                                ),
                                                        onSelectEffort: (eff) =>
                                                            widget.controller
                                                                .setEffort(eff),
                                                        onOverlayOpened: widget
                                                            .onOverlayOpened,
                                                      ),
                                                    ],
                                                  ],
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            AppIconButton.compact(
                                              key: const Key(
                                                'shell.composerSendButton',
                                              ),
                                              semanticLabel: sending
                                                  ? '正在发送'
                                                  : '发送消息',
                                              tooltip: sending
                                                  ? '正在发送…'
                                                  : (hasText
                                                        ? '发送消息 (Enter)'
                                                        : '请输入消息内容'),
                                              borderRadius:
                                                  BorderRadius.circular(
                                                    AppVisualTokens.radiusFull,
                                                  ),
                                              constraints:
                                                  const BoxConstraints.tightFor(
                                                    width: 32,
                                                    height: 32,
                                                  ),
                                              padding: EdgeInsets.zero,
                                              backgroundColor:
                                                  (sending || hasText)
                                                  ? tokens.actionBg
                                                  : tokens.actionDisabledBg,
                                              hoverBackgroundColor:
                                                  (sending || hasText)
                                                  ? tokens.actionBgHover
                                                  : tokens.actionDisabledBg,
                                              onPress: (sending || !hasText)
                                                  ? null
                                                  : _sendMessage,
                                              child: sending
                                                  ? const SizedBox(
                                                      width: 14,
                                                      height: 14,
                                                      child: ExcludeSemantics(
                                                        child: SaSpinner(
                                                          size:
                                                              SaSpinnerSize.sm,
                                                          inverted: true,
                                                        ),
                                                      ),
                                                    )
                                                  : Icon(
                                                      LucideIcons.arrowUp,
                                                      size: 16,
                                                      color: hasText
                                                          ? tokens.actionFg
                                                          : tokens
                                                                .actionDisabledFg,
                                                    ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              if (showDropOverlay)
                                Positioned.fill(
                                  child: _ComposerDropOverlay(tokens: tokens),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ComposerReplyHeader extends StatefulWidget {
  final ComposerReplyTarget target;
  final bool targetTicketInactive;
  final VoidCallback? onJumpToMessage;
  final VoidCallback onToggleReplyMode;
  final VoidCallback onClearReplyTarget;

  const _ComposerReplyHeader({
    required this.target,
    required this.targetTicketInactive,
    required this.onJumpToMessage,
    required this.onToggleReplyMode,
    required this.onClearReplyTarget,
  });

  @override
  State<_ComposerReplyHeader> createState() => _ComposerReplyHeaderState();
}

class _ComposerReplyHeaderState extends State<_ComposerReplyHeader> {
  bool _hovered = false;

  void _setHovered(bool next) {
    if (_hovered == next || !mounted) return;
    setState(() => _hovered = next);
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final target = widget.target;
    final clickable = widget.onJumpToMessage != null;
    final activeHover = clickable && _hovered;
    final preview = stripMarkdownForPreview(target.preview);

    final quoteLabel = CompactInteractiveChip(
      key: const Key('shell.composerReplyQuote'),
      enabled: clickable,
      onTap: widget.onJumpToMessage,
      onHoverChanged: _setHovered,
      alignment: AlignmentDirectional.centerStart,
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
      semanticLabel: preview.isNotEmpty
          ? '跳转到回复 ${target.author}：$preview'
          : '跳转到回复 ${target.author}',
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          children: [
            Icon(
              LucideIcons.cornerUpLeft,
              size: 13,
              color: activeHover ? tokens.textPrimary : tokens.textTertiary,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: '回复 ${target.author}',
                      style: theme.typography.body.xs.copyWith(
                        fontWeight: FontWeight.w600,
                        color: tokens.textPrimary,
                      ),
                    ),
                    if (preview.isNotEmpty) ...[
                      TextSpan(
                        text: '  ·  ',
                        style: theme.typography.body.xs.copyWith(
                          color: tokens.textTertiary,
                        ),
                      ),
                      TextSpan(
                        text: preview,
                        style: theme.typography.body.xs.copyWith(
                          color: activeHover
                              ? tokens.textPrimary
                              : tokens.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );

    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: context.visualTokens.hairline),
        ),
      ),
      child: SaAnimatedSurface(
        key: const Key('shell.composerReplyBar'),
        baseColor: context.visualTokens.elevated,
        color: activeHover
            ? context.visualTokens.hover
            : context.visualTokens.subtleTint,
        borderWidth: 0,
        duration: const Duration(milliseconds: 130),
        curve: Curves.easeOut,
        padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: clickable
                  ? AppTooltip(message: '点击定位原消息', child: quoteLabel)
                  : quoteLabel,
            ),
            if (target.isPlanTarget) ...[
              const SizedBox(width: 8),
              Flexible(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 180),
                  child: Container(
                    key: const Key('shell.composerReplyPlanBadge'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: context.visualTokens.subtleTint,
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusXs,
                      ),
                      border: Border.all(color: context.visualTokens.hairline),
                    ),
                    child: Text(
                      target.planSlug != null && target.planSlug!.isNotEmpty
                          ? '处理计划 · @plan:${target.planSlug}'
                          : '处理计划',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.typography.body.xs.copyWith(
                        color: theme.colors.mutedForeground,
                      ),
                    ),
                  ),
                ),
              ),
            ] else if (target.ticketId != null) ...[
              const SizedBox(width: 8),
              AppTooltip(
                message: target.isFork
                    ? '点击切换为在原工单继续'
                    : composerForkReplyTooltip,
                child: SaButton.custom(
                  key: const Key('shell.composerReplyModeToggle'),
                  variant: target.isFork
                      ? SaButtonVariant.secondary
                      : SaButtonVariant.outline,
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  leading: Icon(
                    target.isFork
                        ? LucideIcons.gitFork
                        : (widget.targetTicketInactive
                              ? LucideIcons.rotateCcw
                              : LucideIcons.cornerDownRight),
                    size: 12,
                  ),
                  onPressed: widget.onToggleReplyMode,
                  child: Text(
                    target.isFork
                        ? composerForkReplyLabel
                        : widget.targetTicketInactive
                        ? '重开并继续'
                        : '同工单继续',
                  ),
                ),
              ),
            ],
            const SizedBox(width: 4),
            AppIconButton(
              key: const Key('shell.composerReplyCancel'),
              semanticLabel: '取消引用回复',
              tooltip: '取消引用回复 (Esc)',
              variant: SaButtonVariant.ghost,
              size: SaButtonSize.xs,
              onPress: widget.onClearReplyTarget,
              child: const Icon(LucideIcons.x, size: 13),
            ),
          ],
        ),
      ),
    );
  }
}

/// Temporary staging area inside the composer card: pasted images waiting to be
/// sent, each as a small thumbnail with a delete button, plus an optional
/// inline note when pasting hit a size or count limit.
class _ComposerImageStaging extends StatelessWidget {
  final List<ImageAttachmentView> images;
  final String? error;
  final ValueChanged<int> onRemove;
  final VoidCallback onDismissError;

  const _ComposerImageStaging({
    required this.images,
    required this.error,
    required this.onRemove,
    required this.onDismissError,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    return Padding(
      key: const Key('shell.composerImageStaging'),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    LucideIcons.triangleAlert,
                    size: 12,
                    color: theme.colors.destructive,
                  ),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      error!,
                      style: theme.typography.body.xs.copyWith(
                        color: theme.colors.destructive,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  AppIconButton(
                    key: const Key('shell.composerPasteErrorDismiss'),
                    semanticLabel: '关闭附件错误提示',
                    variant: SaButtonVariant.ghost,
                    size: SaButtonSize.xs,
                    onPress: onDismissError,
                    child: const Icon(LucideIcons.x, size: 11),
                  ),
                ],
              ),
            ),
          if (images.isNotEmpty)
            SizedBox(
              height: 72,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: images.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (context, index) {
                  final image = images[index];
                  return SizedBox(
                    width: 72,
                    height: 72,
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(
                              AppVisualTokens.radiusSm,
                            ),
                            child: Container(
                              color: theme.colors.secondary,
                              child: Image.memory(
                                image.decodeBytes(),
                                fit: BoxFit.cover,
                                semanticLabel: imageAttachmentSemanticLabel(
                                  image,
                                  index: index,
                                  total: images.length,
                                  prefix: '待发送图片附件',
                                ),
                                gaplessPlayback: true,
                                errorBuilder: (_, _, _) => Center(
                                  child: Icon(
                                    LucideIcons.image,
                                    size: 20,
                                    color: theme.colors.mutedForeground,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          top: 0,
                          right: 0,
                          child: FocusableInteractiveControl(
                            key: Key('shell.composerImageRemove.$index'),
                            onTap: () => onRemove(index),
                            shape: BoxShape.circle,
                            semanticLabel: '移除第 ${index + 1} 张图片附件',
                            child: MinTargetBox(
                              child: Container(
                                width: 20,
                                height: 20,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: context.visualTokens.elevatedSubtle,
                                  border: Border.all(
                                    color: context.visualTokens.borderSubtle,
                                  ),
                                ),
                                child: Center(
                                  child: Icon(
                                    LucideIcons.x,
                                    size: 11,
                                    color: theme.colors.foreground,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

/// Translucent file drop-zone overlay rendered over the composer card without
/// shifting its layout while the user drags images or local files over it.
class _ComposerDropOverlay extends StatelessWidget {
  final AppVisualTokens tokens;

  const _ComposerDropOverlay({required this.tokens});

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    return IgnorePointer(
      child: Container(
        key: const Key('shell.composerDropOverlay'),
        decoration: BoxDecoration(
          color: tokens.statusInfoSurface,
          borderRadius: BorderRadius.circular(AppVisualTokens.radius2xl),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: AppVisualTokens.accentSurface(tokens.statusInfo),
                  ),
                  child: Icon(
                    LucideIcons.fileUp,
                    size: 18,
                    color: tokens.statusInfo,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  '释放以添加图片或文件',
                  style: theme.typography.body.sm.copyWith(
                    fontWeight: FontWeight.w600,
                    color: tokens.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '支持图片附件或本地文件引用',
                  style: theme.typography.body.xs.copyWith(
                    color: tokens.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ComposerSlashNotice extends StatelessWidget {
  final String message;
  final bool isError;
  final VoidCallback onDismiss;

  const _ComposerSlashNotice({
    required this.message,
    required this.isError,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final bg = isError ? tokens.dangerSurface : tokens.statusSuccessSurface;
    final border = isError ? tokens.alertBorder : tokens.statusSuccessBorder;
    final fg = isError ? tokens.dangerText : tokens.statusSuccess;
    return Padding(
      key: const Key('shell.composer.slashNotice'),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
          border: Border.all(color: border),
        ),
        child: Row(
          children: [
            Icon(
              isError ? LucideIcons.circleAlert : LucideIcons.circleCheck,
              size: 14,
              color: fg,
            ),
            const SizedBox(width: 7),
            Expanded(
              child: LiveStatusRegion(
                label: message,
                kind: isError ? LiveStatusKind.alert : LiveStatusKind.status,
                child: Text(
                  message,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: theme.typography.body.xs.copyWith(
                    color: fg,
                    height: 1.35,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 4),
            AppIconButton(
              key: const Key('shell.composer.slashNoticeDismiss'),
              semanticLabel: '关闭命令提示',
              variant: SaButtonVariant.ghost,
              size: SaButtonSize.xs,
              onPress: onDismiss,
              child: Icon(LucideIcons.x, size: 12, color: fg),
            ),
          ],
        ),
      ),
    );
  }
}
