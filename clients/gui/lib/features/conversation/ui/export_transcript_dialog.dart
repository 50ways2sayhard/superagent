import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart' show SelectableText;
import 'package:superagent_ui/superagent_ui.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/platform/system_fonts.dart';
import '../../../core/platform/transcript_saver.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/widgets/action_feedback.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/layout_primitives.dart';
import '../../../core/widgets/semantic_heading.dart';

typedef TranscriptExportLoader = Future<TranscriptExportResult> Function({
  required bool includeTimestamps,
  required bool includeToolSummaries,
});

/// Opens the compact Export Transcript modal with filename input, timestamp and
/// tool-summary toggles, monospace Markdown preview, Save `.md` file, and Copy
/// to clipboard actions.
Future<void> showExportTranscriptDialog(
  BuildContext context, {
  required TranscriptExportLoader loader,
  String? title,
  String? initialFilename,
  TranscriptSaverPort? saver,
}) async {
  await showAppDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (dialogContext) => Semantics(
      role: SemanticsRole.dialog,
      container: true,
      explicitChildNodes: true,
      scopesRoute: true,
      namesRoute: true,
      label: title ?? 'Export transcript',
      child: SaDialog.custom(
        key: const Key('exportTranscript.dialog'),
        constraints: responsiveDialogConstraints(
          dialogContext,
          minWidth: 320,
          maxWidth: 640,
          maxHeight: 680,
        ),
        child: _ExportTranscriptDialogBody(
          title: title ?? 'Export transcript',
          loader: loader,
          initialFilename: initialFilename,
          saver: saver ?? activeTranscriptSaver,
        ),
      ),
    ),
  );
}

class _ExportTranscriptDialogBody extends StatefulWidget {
  final String title;
  final TranscriptExportLoader loader;
  final String? initialFilename;
  final TranscriptSaverPort saver;

  const _ExportTranscriptDialogBody({
    required this.title,
    required this.loader,
    this.initialFilename,
    required this.saver,
  });

  @override
  State<_ExportTranscriptDialogBody> createState() =>
      _ExportTranscriptDialogBodyState();
}

class _ExportTranscriptDialogBodyState
    extends State<_ExportTranscriptDialogBody> {
  final TextEditingController _filenameCtrl = TextEditingController();
  bool _includeTimestamps = true;
  bool _includeToolSummaries = true;
  bool _loading = true;
  bool _saving = false;
  bool _copied = false;
  bool _filenameEdited = false;
  int _loadEpoch = 0;
  String? _error;
  TranscriptExportResult? _result;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialFilename?.trim();
    if (initial != null && initial.isNotEmpty) {
      _filenameCtrl.text = initial;
      _filenameEdited = true;
    }
    _fetchTranscript();
  }

  @override
  void dispose() {
    _filenameCtrl.dispose();
    super.dispose();
  }

  Future<void> _fetchTranscript() async {
    final epoch = ++_loadEpoch;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await widget.loader(
        includeTimestamps: _includeTimestamps,
        includeToolSummaries: _includeToolSummaries,
      );
      if (!mounted || epoch != _loadEpoch) return;
      setState(() {
        _result = res;
        _loading = false;
        if (!_filenameEdited || _filenameCtrl.text.trim().isEmpty) {
          _filenameCtrl.text = res.suggestedFilename;
        }
      });
    } catch (e) {
      if (!mounted || epoch != _loadEpoch) return;
      setState(() {
        _loading = false;
        _error = formatHubError(
          e,
          fallbackPrefix: 'Failed to export transcript',
        );
      });
    }
  }

  Future<void> _copyToClipboard() async {
    final res = _result;
    if (res == null) return;
    await Clipboard.setData(ClipboardData(text: res.markdown));
    if (!mounted) return;
    setState(() => _copied = true);
    ActionToastScope.maybeOf(context)
        ?.showInfo('Transcript copied to clipboard');
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  Future<void> _saveToFile() async {
    final res = _result;
    if (res == null || _saving) return;
    String safeName;
    try {
      safeName = sanitizeTranscriptExportFilename(
        _filenameCtrl.text,
        fallback: res.suggestedFilename,
        rejectTraversal: true,
      );
    } on ArgumentError catch (e) {
      setState(() => _error = e.message?.toString() ?? 'Invalid filename');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final savedPath = await widget.saver.saveMarkdown(
        filename: safeName,
        content: res.markdown,
      );
      if (!mounted) return;
      setState(() => _saving = false);
      if (savedPath != null) {
        ActionToastScope.maybeOf(context)
            ?.showInfo('Saved transcript to $savedPath');
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = formatHubError(e, fallbackPrefix: 'Failed to save file');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final res = _result;
    final countLabel = res == null
        ? 'Markdown format'
        : '${res.messageCount} ${res.messageCount == 1 ? 'message' : 'messages'} · Markdown format';

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Modal Header
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 22, 18, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SemanticHeading(
                      level: 2,
                      child: Text(
                        widget.title,
                        style: theme.typography.body.lg.copyWith(
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                          color: tokens.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      countLabel,
                      key: const Key('exportTranscript.subtitle'),
                      style: theme.typography.body.sm.copyWith(
                        fontSize: 13,
                        color: tokens.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              AppIconButton(
                key: const Key('exportTranscript.closeButton'),
                semanticLabel: 'Close modal',
                variant: SaButtonVariant.ghost,
                size: SaButtonSize.xs,
                onPress: () => Navigator.of(context).pop(),
                child: const Icon(LucideIcons.x, size: 16),
              ),
            ],
          ),
        ),
        // Modal Body
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 4, 24, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SaTextField(
                  key: const Key('exportTranscript.filenameInput'),
                  controller: _filenameCtrl,
                  labelWidget: Text(
                    'Filename',
                    style: theme.typography.body.sm.copyWith(
                      fontWeight: FontWeight.w500,
                      color: tokens.textPrimary,
                    ),
                  ),
                  hint: 'conversation-2026-12-30.md',
                  maxLines: 1,
                  onChanged: (_) => _filenameEdited = true,
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 24,
                  runSpacing: 10,
                  children: [
                    SaCheckbox(
                      key: const Key('exportTranscript.includeTimestamps'),
                      value: _includeTimestamps,
                      labelWidget: Text(
                        'Include timestamps',
                        style: theme.typography.body.sm.copyWith(
                          color: tokens.textPrimary,
                        ),
                      ),
                      onChanged: (raw) {
                        final next = raw ?? false;
                        if (next == _includeTimestamps) return;
                        setState(() => _includeTimestamps = next);
                        _fetchTranscript();
                      },
                    ),
                    SaCheckbox(
                      key: const Key('exportTranscript.includeToolSummaries'),
                      value: _includeToolSummaries,
                      labelWidget: Text(
                        'Include tool summaries',
                        style: theme.typography.body.sm.copyWith(
                          color: tokens.textPrimary,
                        ),
                      ),
                      onChanged: (raw) {
                        final next = raw ?? false;
                        if (next == _includeToolSummaries) return;
                        setState(() => _includeToolSummaries = next);
                        _fetchTranscript();
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Text(
                  'Preview',
                  style: theme.typography.body.xs.copyWith(
                    color: tokens.textSecondary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 6),
                Container(
                  key: const Key('exportTranscript.previewBox'),
                  height: 210,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: tokens.canvas,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusMd,
                    ),
                    border: Border.all(color: tokens.borderSubtle),
                  ),
                  child: _loading
                      ? const Center(child: SaSpinner(size: SaSpinnerSize.sm))
                      : _error != null
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _error!,
                                key: const Key('exportTranscript.errorText'),
                                textAlign: TextAlign.center,
                                style: theme.typography.body.sm.copyWith(
                                  color: theme.colors.destructive,
                                ),
                              ),
                              const SizedBox(height: 10),
                              SaButton.custom(
                                variant: SaButtonVariant.outline,
                                size: SaButtonSize.xs,
                                onPressed: _fetchTranscript,
                                child: const Text('Retry'),
                              ),
                            ],
                          ),
                        )
                      : SingleChildScrollView(
                          child: SelectableText(
                            res?.markdown ?? '',
                            key: const Key('exportTranscript.preview'),
                            style: TextStyle(
                              fontFamily: defaultMonoFontFamilyFor(
                                defaultTargetPlatform,
                              ),
                              fontFamilyFallback: monoFontFallbackFor(
                                defaultTargetPlatform,
                              ),
                              fontSize: 12.5,
                              height: 1.55,
                              color: tokens.textPrimary,
                            ),
                          ),
                        ),
                ),
                if (_error != null && res != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _error!,
                    key: const Key('exportTranscript.inlineError'),
                    style: theme.typography.body.xs.copyWith(
                      color: theme.colors.destructive,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        // Modal Footer
        Container(
          padding: const EdgeInsets.fromLTRB(24, 14, 24, 16),
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: tokens.hairline)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              SaButton.custom(
                key: const Key('exportTranscript.cancelButton'),
                variant: SaButtonVariant.ghost,
                size: SaButtonSize.sm,
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Cancel'),
              ),
              const SizedBox(width: 8),
              SaButton.custom(
                key: const Key('exportTranscript.saveButton'),
                variant: SaButtonVariant.outline,
                size: SaButtonSize.sm,
                leading: const Icon(LucideIcons.download, size: 14),
                onPressed: (_loading || _saving || res == null)
                    ? null
                    : _saveToFile,
                child: Text(_saving ? 'Saving…' : 'Save .md file'),
              ),
              const SizedBox(width: 8),
              SaButton.custom(
                key: const Key('exportTranscript.copyButton'),
                variant: SaButtonVariant.primary,
                size: SaButtonSize.sm,
                leading: Icon(
                  _copied ? LucideIcons.check : LucideIcons.copy,
                  size: 14,
                ),
                onPressed: (_loading || res == null) ? null : _copyToClipboard,
                child: Text(_copied ? 'Copied' : 'Copy to clipboard'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
