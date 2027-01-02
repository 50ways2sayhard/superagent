import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/platform/transcript_saver.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_gui/features/conversation/ui/export_transcript_dialog.dart';
import 'package:superagent_gui/features/shell/ui/center/project_mention.dart';

class _FakeTranscriptSaver implements TranscriptSaverPort {
  String? lastFilename;
  String? lastContent;
  String? returnPath;

  _FakeTranscriptSaver({this.returnPath = '/tmp/conversation-2026-12-30.md'});

  @override
  Future<String?> saveMarkdown({
    required String filename,
    required String content,
  }) async {
    lastFilename = filename;
    lastContent = content;
    return returnPath;
  }
}

void main() {
  test(
    '/export slash command is registered and parsed with optional filename',
    () {
      final spec = builtinSlashCommandByName('export');
      expect(spec, isNotNull);
      expect(spec!.id, BuiltinSlashCommandId.export);
      expect(allBuiltinSlashCommands, contains(BuiltinSlashCommandId.export));

      final bare = parseLeadingSlashInvocation(
        '/export',
        skills: const [],
        allowedBuiltinCommands: allBuiltinSlashCommands,
      );
      expect(bare?.builtinCommand, BuiltinSlashCommandId.export);
      expect(bare?.body, isEmpty);

      final withFile = parseLeadingSlashInvocation(
        '/export incident-412.md',
        skills: const [],
        allowedBuiltinCommands: allBuiltinSlashCommands,
      );
      expect(withFile?.builtinCommand, BuiltinSlashCommandId.export);
      expect(withFile?.body, 'incident-412.md');
    },
  );

  test('sanitizeTranscriptExportFilename strips unsafe chars and rejects traversal when requested', () {
    expect(sanitizeTranscriptExportFilename('handoff'), 'handoff.md');
    expect(sanitizeTranscriptExportFilename('handoff.md'), 'handoff.md');
    expect(
      () => sanitizeTranscriptExportFilename(
        '../secret.md',
        rejectTraversal: true,
      ),
      throwsArgumentError,
    );
    expect(
      () => sanitizeTranscriptExportFilename(
        'dir/nested.md',
        rejectTraversal: true,
      ),
      throwsArgumentError,
    );
  });

  testWidgets(
    'ExportTranscriptDialog renders preview, updates on toggle, copies to clipboard, and saves file',
    (tester) async {
      String? clipboardText;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            final args = call.arguments as Map<dynamic, dynamic>;
            clipboardText = args['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        );
      });

      final saver = _FakeTranscriptSaver(returnPath: '/tmp/exported.md');
      final loadCalls = <(bool, bool)>[];

      await tester.pumpWidget(
        MaterialApp(
          home: AppTheme(
            data: systemCjkLightDesktopTheme,
            child: Builder(
              builder: (context) => Center(
                child: GestureDetector(
                  key: const Key('openExport'),
                  onTap: () => showExportTranscriptDialog(
                    context,
                    saver: saver,
                    loader:
                        ({
                          required includeTimestamps,
                          required includeToolSummaries,
                        }) async {
                          loadCalls.add((
                            includeTimestamps,
                            includeToolSummaries,
                          ));
                          final ts = includeTimestamps ? ' (14:02)' : '';
                          final tool = includeToolSummaries
                              ? '\n- Tool `tickets.inspect`'
                              : '';
                          return TranscriptExportResult(
                            markdown:
                                '# Conversation Transcript\n\n## User$ts\nHello world$tool\n',
                            suggestedFilename: 'conversation-2026-12-30.md',
                            messageCount: 14,
                          );
                        },
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('openExport')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('exportTranscript.dialog')), findsOneWidget);
      expect(find.text('导出转录'), findsOneWidget);
      expect(find.text('14 条消息 · Markdown 格式'), findsOneWidget);
      expect(loadCalls, [(true, true)]);
      expect(find.textContaining('## User (14:02)'), findsOneWidget);
      expect(find.textContaining('Tool `tickets.inspect`'), findsOneWidget);

      // Toggle off timestamps and verify live refresh.
      await tester.tap(
        find.byKey(const Key('exportTranscript.includeTimestamps')),
      );
      await tester.pumpAndSettle();
      expect(loadCalls.last, (false, true));
      expect(find.textContaining('## User\nHello world'), findsOneWidget);

      // Toggle off tool summaries and verify live refresh.
      await tester.tap(
        find.byKey(const Key('exportTranscript.includeToolSummaries')),
      );
      await tester.pumpAndSettle();
      expect(loadCalls.last, (false, false));
      expect(find.textContaining('Tool `tickets.inspect`'), findsNothing);

      // Copy to clipboard and immediately close the dialog to ensure the reset
      // Timer is cancelled cleanly in dispose() with no pending timer errors.
      await tester.tap(find.byKey(const Key('exportTranscript.copyButton')));
      await tester.pump();
      expect(
        clipboardText,
        '# Conversation Transcript\n\n## User\nHello world\n',
      );
      expect(find.text('已复制'), findsOneWidget);

      // Save to file via injected TranscriptSaverPort (closes dialog while copy timer is active).
      await tester.tap(find.byKey(const Key('exportTranscript.saveButton')));
      await tester.pumpAndSettle();
      expect(saver.lastFilename, 'conversation-2026-12-30.md');
      expect(
        saver.lastContent,
        '# Conversation Transcript\n\n## User\nHello world\n',
      );
      expect(find.byKey(const Key('exportTranscript.dialog')), findsNothing);
    },
  );

  testWidgets(
    'TranscriptExportResult parses truncated flag and ExportTranscriptDialog surfaces it',
    (tester) async {
      final notTruncated = TranscriptExportResult.fromJson(const {
        'markdown': '# Transcript\n',
        'suggestedFilename': 'conv.md',
        'messageCount': 3,
      });
      expect(notTruncated.truncated, isFalse);

      final truncated = TranscriptExportResult.fromJson(const {
        'markdown': '# Transcript\n\n> _[Transcript truncated]_\n',
        'suggestedFilename': 'conv.md',
        'messageCount': 50,
        'truncated': true,
      });
      expect(truncated.truncated, isTrue);

      await tester.pumpWidget(
        MaterialApp(
          home: AppTheme(
            data: systemCjkLightDesktopTheme,
            child: Builder(
              builder: (context) => Center(
                child: GestureDetector(
                  key: const Key('openTruncatedExport'),
                  onTap: () => showExportTranscriptDialog(
                    context,
                    saver: _FakeTranscriptSaver(),
                    loader: ({
                      required includeTimestamps,
                      required includeToolSummaries,
                    }) async => truncated,
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('openTruncatedExport')));
      await tester.pumpAndSettle();

      expect(find.text('50 条消息 · Markdown 格式 · 已截断'), findsOneWidget);
    },
  );
}
