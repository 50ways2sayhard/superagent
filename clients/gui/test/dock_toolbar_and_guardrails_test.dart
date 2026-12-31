import 'dart:async';
import 'dart:convert';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_gui/core/theme/app_material_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/external_editor.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/app_icon_button.dart';
import 'package:superagent_gui/core/widgets/app_tooltip.dart';
import 'package:superagent_gui/core/widgets/dock_guardrails.dart';
import 'package:superagent_gui/core/widgets/dock_toolbar.dart';
import 'package:superagent_gui/core/widgets/error_callout.dart';
import 'package:superagent_gui/core/widgets/live_status_region.dart';
import 'package:superagent_gui/data/repositories/hub_repositories.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/git_diff/ui/git_diff_tab.dart';
import 'package:superagent_gui/features/git_diff/ui/inline_review_widgets.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/terminal/state/terminal_session_registry.dart';
import 'package:superagent_gui/features/terminal/ui/terminal_tab.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/inspector/context_snapshot_view.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'support/fake_repositories.dart';
import 'support/fake_terminal_adapter.dart';
import 'support/fake_transport.dart';

import 'package:superagent_ui/superagent_ui.dart';

const String _sampleDiff = '''
diff --git a/lib/git_diff_tab.dart b/lib/git_diff_tab.dart
index 1111111..2222222 100644
--- a/lib/git_diff_tab.dart
+++ b/lib/git_diff_tab.dart
@@ -10,4 +10,5 @@ class GitDiffTab extends StatelessWidget {
   Widget build(BuildContext context) {
-    return Row(children: []);
+    return DockToolbar(
+      leading: const Text('superagent'),
+    );
   }
 }
''';

class _FakeExternalEditor implements ExternalEditorPort {
  final bool supported;
  final List<String> openedPaths = [];

  _FakeExternalEditor({this.supported = true});

  @override
  bool get isSupported => supported;

  @override
  Future<bool> openInIde(String path) async {
    openedPaths.add(path);
    return true;
  }
}

class _FailingContextTransport extends FakeTransport {
  bool failContextFetch = true;
  final Map<String, Completer<SessionContextView>> pendingContextFetches = {};

  @override
  Future<SessionContextView> fetchContext({String target = 'main'}) async {
    final pending = pendingContextFetches[target];
    if (pending != null) {
      return pending.future;
    }
    if (failContextFetch) {
      throw Exception('context snapshot backend unavailable');
    }
    return super.fetchContext(target: target);
  }
}

class _TestWsChannel extends StreamChannelMixin<dynamic>
    implements WebSocketChannel {
  final StreamChannelController<dynamic> controller =
      StreamChannelController<dynamic>();
  final Completer<void> readyCompleter = Completer<void>()..complete();

  @override
  Stream<dynamic> get stream => controller.foreign.stream;

  @override
  WebSocketSink get sink => _TestWsSink(controller.foreign.sink);

  @override
  String? get protocol => null;

  @override
  int? get closeCode => null;

  @override
  String? get closeReason => null;

  @override
  Future<void> get ready => readyCompleter.future;

  void emitServerFrame(dynamic data) => controller.local.sink.add(data);

  void closeChannel() => unawaited(controller.local.sink.close());
}

class _TestWsSink implements WebSocketSink {
  final StreamSink<dynamic> _inner;
  _TestWsSink(this._inner);

  @override
  void add(dynamic data) => _inner.add(data);

  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      _inner.addError(error, stackTrace);

  @override
  Future<dynamic> addStream(Stream<dynamic> stream) => _inner.addStream(stream);

  @override
  Future<dynamic> close([int? closeCode, String? closeReason]) =>
      _inner.close();

  @override
  Future<dynamic> get done => _inner.done;
}

class _TestTerminalRepository implements TerminalRepository {
  int createCalls = 0;
  final List<String> deletedSessionIds = [];
  final List<_TestWsChannel> openedChannels = [];

  @override
  Future<TerminalSessionView> createTerminalSession({
    String? cwd,
    int cols = 80,
    int rows = 24,
    String? shell,
  }) async {
    createCalls++;
    return TerminalSessionView(
      sessionId: 'term-$createCalls',
      cwd: cwd ?? '/tmp/superagent',
      cols: cols,
      rows: rows,
      shell: shell ?? '/bin/zsh',
    );
  }

  @override
  Future<List<TerminalSessionView>> listTerminalSessions() async => const [];

  @override
  Future<void> deleteTerminalSession(String sessionId) async {
    deletedSessionIds.add(sessionId);
  }

  @override
  WebSocketChannel connectTerminalWs(String sessionId) {
    final ch = _TestWsChannel();
    openedChannels.add(ch);
    return ch;
  }
}

Widget _wrapAtWidth(double width, Widget child, {double height = 560}) {
  final fTheme = buildSystemCjkTheme(dark: false);
  return MaterialApp(
    theme: buildAppMaterialTheme(fTheme)
        .copyWith(extensions: const [AppVisualTokens.light]),
    home: AppTheme(
      data: fTheme,
      child: Scaffold(
        body: SizedBox(width: width, height: height, child: child),
      ),
    ),
  );
}

void main() {
  group('DockToolbar primitive', () {
    for (final width in [280.0, 340.0, 360.0]) {
      testWidgets(
        'renders without overflow at ${width.toInt()}px and adapts compact controls',
        (tester) async {
          var primaryTapped = 0;
          var overflowTapped = 0;
          var destructiveTapped = 0;

          await tester.pumpWidget(
            _wrapAtWidth(
              width,
              DockToolbar(
                key: const Key('test.dockToolbar'),
                leading: const Text(
                  'very-long-repository-and-branch-selector-name-for-narrow-dock',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailingActions: [
                  DockToolbarAction(
                    key: const Key('test.dockToolbar.compactable'),
                    icon: LucideIcons.minimize2,
                    label: '压缩上下文',
                    tooltip: '压缩当前上下文',
                    semanticLabel: '压缩上下文',
                    showLabelInRegular: true,
                    onPress: () => primaryTapped++,
                  ),
                ],
                overflowActions: [
                  DockToolbarAction(
                    key: const Key('test.dockToolbar.openIde'),
                    icon: LucideIcons.externalLink,
                    label: '在 IDE 中打开',
                    onPress: () => overflowTapped++,
                  ),
                  DockToolbarAction(
                    key: const Key('test.dockToolbar.revert'),
                    icon: LucideIcons.undo2,
                    label: '撤回修改',
                    destructive: true,
                    onPress: () => destructiveTapped++,
                  ),
                ],
                inlineOverflowWhenRegular: true,
                overflowButtonKey: const Key('test.dockToolbar.overflow'),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);

          if (width < kDockToolbarCompactBreakpoint) {
            // Compact mode: primary action switches to icon-only AppIconButton
            // while preserving tooltip and semantic label.
            expect(
              find.byKey(const Key('test.dockToolbar.compactable')),
              findsOneWidget,
            );
            final iconBtn = tester.widget<AppIconButton>(
              find.byKey(const Key('test.dockToolbar.compactable')),
            );
            expect(iconBtn.semanticLabel, '压缩上下文');
            expect(iconBtn.tooltip, '压缩当前上下文');
            expect(find.text('压缩上下文'), findsNothing);

            await tester.tap(
              find.byKey(const Key('test.dockToolbar.compactable')),
            );
            await tester.pumpAndSettle();
            expect(primaryTapped, 1);

            // Overflow actions collapse into FPopoverMenu trigger.
            expect(
              find.byKey(const Key('test.dockToolbar.overflow')),
              findsOneWidget,
            );
            expect(
              find.byKey(const Key('test.dockToolbar.openIde')),
              findsNothing,
            );

            await tester.tap(
              find.byKey(const Key('test.dockToolbar.overflow')),
            );
            await tester.pumpAndSettle();
            expect(
              find.byKey(const Key('test.dockToolbar.openIde')),
              findsOneWidget,
            );
            expect(
              find.byKey(const Key('test.dockToolbar.revert')),
              findsOneWidget,
            );

            await tester.tap(find.byKey(const Key('test.dockToolbar.openIde')));
            await tester.pumpAndSettle();
            expect(overflowTapped, 1);

            await tester.tap(
              find.byKey(const Key('test.dockToolbar.overflow')),
            );
            await tester.pumpAndSettle();
            await tester.tap(find.byKey(const Key('test.dockToolbar.revert')));
            await tester.pumpAndSettle();
            expect(destructiveTapped, 1);
          } else {
            // Regular mode (>= 340px): labeled button & inline overflow actions.
            expect(find.text('压缩上下文'), findsOneWidget);
            expect(
              find.byKey(const Key('test.dockToolbar.overflow')),
              findsNothing,
            );
            expect(
              find.byKey(const Key('test.dockToolbar.openIde')),
              findsOneWidget,
            );
            await tester.tap(find.byKey(const Key('test.dockToolbar.openIde')));
            await tester.pumpAndSettle();
            expect(overflowTapped, 1);
          }
        },
      );
    }

    testWidgets(
      'overflow FItem preserves semantics, tooltip, focusNode, and loading spinner; regular tooltip excludes redundant semantics',
      (tester) async {
        final overflowFocusNode = FocusNode();
        addTearDown(overflowFocusNode.dispose);
        var loadingTapped = 0;

        await tester.pumpWidget(
          _wrapAtWidth(
            280,
            DockToolbar(
              leading: const Text('Dock'),
              overflowButtonKey: const Key('test.dockToolbar.overflow'),
              overflowActions: [
                DockToolbarAction(
                  key: const Key('test.overflow.withMeta'),
                  icon: LucideIcons.externalLink,
                  label: '打开',
                  semanticLabel: '在外部编辑器打开',
                  tooltip: '使用默认 IDE 打开当前文件',
                  focusNode: overflowFocusNode,
                  onPress: () {},
                ),
                DockToolbarAction(
                  key: const Key('test.overflow.loading'),
                  icon: LucideIcons.refreshCw,
                  label: '同步中',
                  loading: true,
                  onPress: () => loadingTapped++,
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('test.dockToolbar.overflow')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        final metaFinder = find.byKey(const Key('test.overflow.withMeta'));
        final metaSemantics = tester.widget<Semantics>(
          find
              .ancestor(
                of: metaFinder,
                matching: find.byWidgetPredicate(
                  (w) => w is Semantics && w.properties.button == true,
                ),
              )
              .first,
        );
        expect(metaSemantics.properties.label, '在外部编辑器打开');
        expect(metaSemantics.properties.tooltip, '使用默认 IDE 打开当前文件');
        final metaFocus = tester.widget<Focus>(
          find.ancestor(of: metaFinder, matching: find.byType(Focus)).first,
        );
        expect(metaFocus.focusNode, same(overflowFocusNode));

        final loadingFinder = find.byKey(const Key('test.overflow.loading'));
        expect(loadingFinder, findsOneWidget);
        expect(
          find.descendant(of: loadingFinder, matching: find.byType(SaSpinner)),
          findsOneWidget,
        );
        await tester.tap(loadingFinder);
        await tester.pump();
        expect(loadingTapped, 0);

        // Regular mode: tooltip defaulting to label sets excludeFromSemantics: true;
        // custom descriptive tooltip keeps excludeFromSemantics: false.
        await tester.pumpWidget(
          _wrapAtWidth(
            360,
            DockToolbar(
              leading: const Text('Dock'),
              trailingActions: [
                DockToolbarAction(
                  key: const Key('test.regular.sameTooltip'),
                  icon: LucideIcons.refreshCw,
                  label: '刷新',
                  showLabelInRegular: true,
                  onPress: () {},
                ),
                DockToolbarAction(
                  key: const Key('test.regular.customTooltip'),
                  icon: LucideIcons.minimize2,
                  label: '压缩',
                  tooltip: '压缩当前主会话历史',
                  showLabelInRegular: true,
                  onPress: () {},
                ),
              ],
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        final sameTooltip = tester.widget<AppTooltip>(
          find.ancestor(
            of: find.byKey(const Key('test.regular.sameTooltip')),
            matching: find.byType(AppTooltip),
          ),
        );
        expect(sameTooltip.excludeFromSemantics, isTrue);

        final customTooltip = tester.widget<AppTooltip>(
          find.ancestor(
            of: find.byKey(const Key('test.regular.customTooltip')),
            matching: find.byType(AppTooltip),
          ),
        );
        expect(customTooltip.excludeFromSemantics, isFalse);
      },
    );
  });

  group('DockActionConfirm & DockStatusBanner primitives', () {
    for (final width in [280.0, 340.0, 360.0]) {
      testWidgets(
        'DockActionConfirm gates busy state, cancels safely, and runs on confirm at ${width.toInt()}px',
        (tester) async {
          var executions = 0;
          var busy = true;

          await tester.pumpWidget(
            _wrapAtWidth(
              width,
              Builder(
                builder: (context) => Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SaButton.custom(
                      key: const Key('test.confirmTrigger'),
                      onPressed: () => unawaited(
                        DockActionConfirm.confirmAndRun(
                          context,
                          title: '确认高危操作？',
                          description: '此操作不可撤销。',
                          confirmLabel: '确认执行',
                          busy: busy,
                          confirmButtonKey: const Key('test.confirmOk'),
                          onConfirmed: () => executions++,
                        ),
                      ),
                      child: const Text('触发'),
                    ),
                    SaButton.custom(
                      key: const Key('test.directTrigger'),
                      onPressed: () => unawaited(
                        DockActionConfirm.confirmAndRun(
                          context,
                          title: '无需确认',
                          description: '直接执行',
                          confirmLabel: '执行',
                          requireConfirm: false,
                          onConfirmed: () => executions++,
                        ),
                      ),
                      child: const Text('直接触发'),
                    ),
                  ],
                ),
              ),
            ),
          );

          // 1. Busy state blocks dialog and execution.
          await tester.tap(find.byKey(const Key('test.confirmTrigger')));
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
          expect(executions, 0);

          // 2. Non-busy opens dialog; cancel does not run callback.
          busy = false;
          await tester.pump();
          await tester.tap(find.byKey(const Key('test.confirmTrigger')));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
          await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
          await tester.pumpAndSettle();
          expect(executions, 0);

          // 3. Confirming executes callback.
          await tester.tap(find.byKey(const Key('test.confirmTrigger')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('test.confirmOk')));
          await tester.pumpAndSettle();
          expect(executions, 1);

          // 4. requireConfirm: false executes directly without dialog.
          await tester.tap(find.byKey(const Key('test.directTrigger')));
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
          expect(executions, 2);
        },
      );
    }

    testWidgets(
      'DockActionConfirm prevents rapid double-taps from stacking dialogs',
      (tester) async {
        var executions = 0;
        late BuildContext capturedContext;

        await tester.pumpWidget(
          _wrapAtWidth(
            340,
            Builder(
              builder: (context) {
                capturedContext = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        );

        final first = DockActionConfirm.confirmAndRun(
          capturedContext,
          title: '确认高危操作？',
          description: '此操作不可撤销。',
          confirmLabel: '确认执行',
          confirmButtonKey: const Key('test.reentrantOk'),
          onConfirmed: () => executions++,
        );
        final second = DockActionConfirm.confirmAndRun(
          capturedContext,
          title: '确认高危操作？',
          description: '此操作不可撤销。',
          confirmLabel: '确认执行',
          confirmButtonKey: const Key('test.reentrantOk'),
          onConfirmed: () => executions++,
        );
        await tester.pumpAndSettle();

        expect(await second, isFalse);
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);

        await tester.tap(find.byKey(const Key('test.reentrantOk')));
        await tester.pumpAndSettle();
        expect(await first, isTrue);
        expect(executions, 1);
      },
    );

    for (final width in [280.0, 340.0, 360.0]) {
      testWidgets(
        'DockStatusBanner renders error and info tones cleanly at ${width.toInt()}px and respects announce',
        (tester) async {
          var retries = 0;
          var restarts = 0;

          await tester.pumpWidget(
            _wrapAtWidth(
              width,
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DockStatusBanner.error(
                    key: const Key('test.errorBanner'),
                    message: '加载上下文失败：网络连接超时，请检查 Hub 服务状态后重试。',
                    actionLabel: '重试',
                    actionKey: const Key('test.errorBanner.retry'),
                    onAction: () => retries++,
                  ),
                  const SizedBox(height: 8),
                  DockStatusBanner.info(
                    key: const Key('test.infoBanner'),
                    message: '终端会话已退出 (代码 1)',
                    actionLabel: '重启终端',
                    actionKey: const Key('test.infoBanner.restart'),
                    announce: false,
                    onAction: () => restarts++,
                  ),
                ],
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(
            find.descendant(
              of: find.byKey(const Key('test.errorBanner')),
              matching: find.byType(ErrorCallout),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: find.byKey(const Key('test.errorBanner')),
              matching: find.byType(LiveStatusRegion),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: find.byKey(const Key('test.infoBanner')),
              matching: find.byType(LiveStatusRegion),
            ),
            findsNothing,
          );

          await tester.tap(find.byKey(const Key('test.errorBanner.retry')));
          await tester.tap(find.byKey(const Key('test.infoBanner.restart')));
          await tester.pumpAndSettle();
          expect(retries, 1);
          expect(restarts, 1);
        },
      );
    }
  });

  group('GitDiffTab & StickyReviewBar narrow dock adoption', () {
    for (final width in [280.0, 340.0, 360.0]) {
      testWidgets(
        'GitDiffTab top toolbar and narrow file header render without overflow at ${width.toInt()}px',
        (tester) async {
          const projPath = '/tmp/superagent-very-long-workspace';
          const projView = ProjectView(
            name: 'superagent',
            kind: 'local',
            path: projPath,
          );
          final fake = FakeTransport();
          fake.currentTickets = const [];
          fake.gitStatuses[projPath] = const GitStatusView(
            isGitRepo: true,
            repoRoot: projPath,
            branch: 'feat/dock-toolbar',
            baseRef: 'main',
            files: [
              GitChangedFileView(
                path: 'clients/gui/lib/features/git_diff/ui/git_diff_tab.dart',
                absolutePath:
                    '$projPath/clients/gui/lib/features/git_diff/ui/git_diff_tab.dart',
                status: 'M',
                added: 42,
                removed: 18,
              ),
            ],
            totalAdded: 42,
            totalRemoved: 18,
          );
          fake.gitDiffs['clients/gui/lib/features/git_diff/ui/git_diff_tab.dart'] =
              const GitFileDiffView(
                repoRoot: projPath,
                filePath:
                    'clients/gui/lib/features/git_diff/ui/git_diff_tab.dart',
                absolutePath:
                    '$projPath/clients/gui/lib/features/git_diff/ui/git_diff_tab.dart',
                status: 'M',
                added: 42,
                removed: 18,
                diff: _sampleDiff,
              );

          final conn = ConnectionBloc(
            clientFactory: ({required baseUrl, required token}) => fake,
          );
          addTearDown(conn.close);
          conn.add(
            const ConnectionRequested(
              hubUrl: 'http://127.0.0.1:7788',
              token: 'alice-token',
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));

          final fakeEditor = _FakeExternalEditor(supported: true);

          await tester.pumpWidget(
            BlocProvider<ConnectionBloc>.value(
              value: conn,
              child: _wrapAtWidth(
                width,
                GitDiffTab(
                  tab: const RightPanelTab(
                    id: 'diff-narrow',
                    kind: RightPanelTabKind.diff,
                    rootPath: projPath,
                    projectName: 'superagent',
                    ordinal: 1,
                  ),
                  layout: const ShellLayoutState(),
                  gov: const GovernanceState(projects: [projView]),
                  externalEditor: fakeEditor,
                  onQuoteFromFile: (_, {required filePath, projectName}) {},
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(
            find.byKey(const Key('shell.gitDiff.toolbar')),
            findsOneWidget,
          );

          if (width < kDockToolbarCompactBreakpoint) {
            expect(
              find.byKey(const Key('shell.gitDiff.toolbarOverflow')),
              findsOneWidget,
            );
            await tester.tap(
              find.byKey(const Key('shell.gitDiff.toolbarOverflow')),
            );
            await tester.pumpAndSettle();
            expect(
              find.byKey(const Key('shell.gitDiff.openInIdeButton')),
              findsOneWidget,
            );
            await tester.tap(
              find.byKey(const Key('shell.gitDiff.openInIdeButton')),
            );
            await tester.pumpAndSettle();
            expect(fakeEditor.openedPaths, isNotEmpty);
          } else {
            expect(
              find.byKey(const Key('shell.gitDiff.openInIdeButton')),
              findsOneWidget,
            );
          }

          // Open the changed file in narrow mode to inspect the file header.
          await tester.tap(find.text('git_diff_tab.dart').first);
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(
            find.byKey(const Key('shell.gitDiff.fileHeader')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('shell.gitDiff.narrowBackButton')),
            findsOneWidget,
          );
          expect(find.text('+42'), findsOneWidget);
          expect(find.text('-18'), findsOneWidget);

          // Filename stays legible (not crushed to 0px).
          final fileTextSize = tester.getSize(
            find.descendant(
              of: find.byKey(const Key('shell.gitDiff.fileHeader')),
              matching: find.text('git_diff_tab.dart'),
            ),
          );
          expect(fileTextSize.width, greaterThan(40));

          // Select a diff line so narrow quoteToChatButton reflects selectedLineCount.
          final diffLineFinder = find.byKey(const Key('shell.gitDiff.line.2'));
          await tester.tapAt(
            tester.getTopLeft(diffLineFinder) + const Offset(20, 8),
          );
          await tester.pumpAndSettle();

          // Secondary actions are accessible in the file header overflow menu.
          await tester.tap(
            find.byKey(const Key('shell.gitDiff.fileHeaderOverflow')),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('shell.gitDiff.fileOpenInIdeButton')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('shell.gitDiff.stageFileButton')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('shell.gitDiff.quoteToChatButton')),
            findsOneWidget,
          );
          expect(find.text('引用 (1)'), findsOneWidget);
          final quoteFinder = find.byKey(
            const Key('shell.gitDiff.quoteToChatButton'),
          );
          final quoteSemantics = tester.widget<Semantics>(
            find
                .ancestor(
                  of: quoteFinder,
                  matching: find.byWidgetPredicate(
                    (w) => w is Semantics && w.properties.button == true,
                  ),
                )
                .first,
          );
          expect(quoteSemantics.properties.label, '引用已选 1 行到对话');
          expect(
            find.byKey(const Key('shell.gitDiff.revertFileButton')),
            findsOneWidget,
          );
        },
      );
    }

    testWidgets(
      'StickyReviewBar switches to stacked layout below 340px and renders single row at 340px and 360px',
      (tester) async {
        var cleared = 0;
        var submitted = 0;

        await tester.pumpWidget(
          _wrapAtWidth(
            280,
            StickyReviewBar(
              commentCount: 3,
              fileCount: 2,
              onSubmit: () => submitted++,
              onClear: () => cleared++,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('Ctrl+Enter'), findsNothing);
        expect(find.text('Cmd+Enter'), findsNothing);

        final summaryRect = tester.getRect(
          find.byKey(const Key('shell.gitDiff.pendingCommentsSummary')),
        );
        final submitRect = tester.getRect(
          find.byKey(const Key('shell.gitDiff.submitReviewButton')),
        );
        // Stacked layout: summary row is above submit button row, and summary has ample width.
        expect(summaryRect.width, greaterThan(180));
        expect(submitRect.top, greaterThanOrEqualTo(summaryRect.bottom));

        await tester.tap(
          find.byKey(const Key('shell.gitDiff.clearReviewButton')),
        );
        await tester.tap(
          find.byKey(const Key('shell.gitDiff.submitReviewButton')),
        );
        await tester.pumpAndSettle();
        expect(cleared, 1);
        expect(submitted, 1);

        // At 340px (breakpoint boundary) and 360px, renders single row with shortcutLabel visible.
        for (final regularWidth in [340.0, 360.0]) {
          await tester.pumpWidget(
            _wrapAtWidth(
              regularWidth,
              StickyReviewBar(
                commentCount: 3,
                fileCount: 2,
                onSubmit: () => submitted++,
                onClear: () => cleared++,
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.textContaining('Enter'), findsOneWidget);
        }
      },
    );
  });

  group('ContextSnapshotView guardrails and DockToolbar adoption', () {
    for (final width in [280.0, 340.0, 360.0]) {
      testWidgets(
        'renders without overflow at ${width.toInt()}px, confirms compaction, and retries contextError',
        (tester) async {
          final fake = _FailingContextTransport();
          fake.currentTickets = const [];
          final conn = ConnectionBloc(
            clientFactory: ({required baseUrl, required token}) => fake,
          );
          final board = TicketBoardCubit(connection: conn);
          final detail = TicketDetailBloc(connection: conn, board: board);
          addTearDown(() async {
            await detail.close();
            await board.close();
            await conn.close();
          });

          conn.add(
            const ConnectionRequested(
              hubUrl: 'http://127.0.0.1:7788',
              token: 'alice-token',
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));

          await tester.pumpWidget(
            MultiBlocProvider(
              providers: [
                BlocProvider<ConnectionBloc>.value(value: conn),
                BlocProvider<TicketDetailBloc>.value(value: detail),
              ],
              child: _wrapAtWidth(
                width,
                BlocBuilder<TicketDetailBloc, TicketDetailState>(
                  builder: (context, state) => ContextSnapshotView(
                    selectedTicket: state.ticket,
                    contextSnapshot: state.contextSnapshot,
                    contextTarget: state.contextTarget,
                    loadingContext: state.loadingContext,
                    compactingContext: state.compactingContext,
                    contextError: state.contextError,
                    isAdmin: true,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          // Fetch error renders DockStatusBanner instead of empty-state card.
          expect(
            find.byKey(const Key('shell.inspector.contextErrorBanner')),
            findsOneWidget,
          );
          expect(
            find.textContaining('context snapshot backend unavailable'),
            findsOneWidget,
          );

          // Retry succeeds and clears contextError.
          fake.failContextFetch = false;
          await tester.tap(
            find.byKey(const Key('shell.inspector.contextErrorRetry')),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('shell.inspector.contextErrorBanner')),
            findsNothing,
          );
          expect(
            find.byKey(const Key('shell.inspector.contextTokenBar')),
            findsOneWidget,
          );

          // Compact button requires confirmation before dispatching compaction.
          final compactBtnFinder = find.byKey(
            const Key('shell.context.compactMainSession'),
          );
          expect(compactBtnFinder, findsOneWidget);
          if (width < kDockToolbarCompactBreakpoint) {
            expect(tester.widget(compactBtnFinder), isA<AppIconButton>());
          }

          await tester.tap(compactBtnFinder);
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
          expect(fake.calls.contains('compactMainSession'), isFalse);

          // Cancel aborts compaction.
          await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
          await tester.pumpAndSettle();
          expect(fake.calls.contains('compactMainSession'), isFalse);

          // Confirm dispatches compaction.
          await tester.tap(compactBtnFinder);
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const Key('shell.context.confirmCompactMainSession')),
          );
          await tester.pumpAndSettle();
          expect(fake.calls.contains('compactMainSession'), isTrue);
        },
      );
    }

    test('TicketDetailBloc ignores stale-ticket context errors and clears contextError on compaction success', () async {
      final fake = _FailingContextTransport();
      const ticketA = TicketSummary(
        id: 'T-A',
        shortName: 't-a',
        title: 'Ticket A',
        phase: TicketPhase.personReview,
      );
      const ticketB = TicketSummary(
        id: 'T-B',
        shortName: 't-b',
        title: 'Ticket B',
        phase: TicketPhase.personReview,
      );
      fake.currentTickets = const [ticketA, ticketB];
      final ticketAFetch = Completer<SessionContextView>();
      fake.pendingContextFetches['T-A'] = ticketAFetch;

      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      addTearDown(() async {
        await detail.close();
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'alice-token',
        ),
      );
      await pumpEventQueue();

      // 1. Stale-ticket race: fail ticket A's context fetch after switching to ticket B.
      detail.add(const TicketPanelOpened('T-A'));
      await pumpEventQueue();
      detail.add(const TicketContextRequested(target: 'ticket'));
      await pumpEventQueue();

      // Switch to ticket B before ticket A's context fetch rejects.
      detail.add(const TicketPanelOpened('T-B'));
      await pumpEventQueue();
      expect(detail.state.openTicketId, 'T-B');

      ticketAFetch.completeError(Exception('ticket A context failed'));
      await pumpEventQueue();
      expect(detail.state.openTicketId, 'T-B');
      expect(detail.state.contextError, isNull);

      // 2. Successful main-session compaction clears stale contextError.
      fake.failContextFetch = true;
      detail.add(const TicketContextRequested(target: 'main'));
      await pumpEventQueue();
      expect(detail.state.contextError, isNotNull);

      fake.failContextFetch = false;
      detail.add(const TicketMainContextCompactRequested());
      await pumpEventQueue();
      expect(detail.state.contextError, isNull);
      expect(detail.state.contextSnapshot, isNotNull);
    });
  });

  group('TerminalTab guardrails and DockToolbar adoption', () {
    for (final width in [280.0, 340.0, 360.0]) {
      testWidgets(
        'renders without overflow at ${width.toInt()}px, confirms running restart, and shows exited recovery banner',
        (tester) async {
          final repo = _TestTerminalRepository();
          final port = FakeConnectionSessionPort(
            connected: true,
            repositories: HubRepositories.fromTransport(FakeTransport()),
          );
          port.connect(
            repositories: HubRepositories(
              tickets: port.currentSession.repositories!.tickets,
              plans: port.currentSession.repositories!.plans,
              conversation: port.currentSession.repositories!.conversation,
              governance: port.currentSession.repositories!.governance,
              insights: port.currentSession.repositories!.insights,
              workspaceFs: port.currentSession.repositories!.workspaceFs,
              terminal: repo,
            ),
          );
          addTearDown(port.dispose);

          final registry = TerminalSessionRegistry(
            connection: port,
            adapterFactory: FakeTerminalEmulatorAdapter.new,
            reconnectDelay: const Duration(seconds: 2),
          );
          addTearDown(registry.dispose);

          await tester.pumpWidget(
            RepositoryProvider<TerminalSessionRegistry>.value(
              value: registry,
              child: _wrapAtWidth(
                width,
                const TerminalTab(
                  tabId: 'term-narrow',
                  cwd: '/Users/dev/workspace/superagent/clients/gui',
                  monoFontSize: 12,
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(repo.createCalls, 1);
          expect(
            find.byKey(const Key('shell.terminal.exitedBanner')),
            findsNothing,
          );

          // Running session restart requires confirmation.
          await tester.tap(
            find.byKey(const Key('shell.terminal.restartButton')),
          );
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
          expect(repo.createCalls, 1);

          // Cancel preserves running session.
          await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
          await tester.pumpAndSettle();
          expect(repo.createCalls, 1);

          // Confirm restarts running session.
          await tester.tap(
            find.byKey(const Key('shell.terminal.restartButton')),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const Key('shell.terminal.confirmRestartButton')),
          );
          await tester.pumpAndSettle();
          expect(repo.createCalls, 2);

          // Exited session displays inline DockStatusBanner with exit code and restart button.
          final activeChannel = repo.openedChannels.last;
          activeChannel.emitServerFrame(
            jsonEncode({'type': 'exit', 'code': 1}),
          );
          activeChannel.closeChannel();
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(
            find.byKey(const Key('shell.terminal.exitedBanner')),
            findsOneWidget,
          );
          expect(find.text('终端会话已退出 (代码 1)'), findsOneWidget);
          // Only one LiveStatusRegion should announce exit (toolbar, not duplicated by banner).
          expect(find.byType(LiveStatusRegion), findsOneWidget);

          // Tapping banner restart button restarts immediately without confirmation.
          await tester.tap(
            find.byKey(const Key('shell.terminal.exitedRestartButton')),
          );
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
          expect(repo.createCalls, 3);
          expect(
            find.byKey(const Key('shell.terminal.exitedBanner')),
            findsNothing,
          );
        },
      );
    }
  });
}
