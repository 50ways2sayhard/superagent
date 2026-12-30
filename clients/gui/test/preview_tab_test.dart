import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/conversation/ui/cards/ui_action_chip_bar.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/projects/project_editor_card.dart';
import 'package:superagent_gui/features/preview/adapter/preview_webview_adapter.dart';
import 'package:superagent_gui/features/preview/state/preview_url_guard.dart';
import 'package:superagent_gui/features/preview/ui/preview_tab.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/ui_action_coordinator.dart';

import 'support/fake_transport.dart';

class _FakePreviewWebViewAdapter implements PreviewWebViewAdapter {
  final List<String> loadedUrls = <String>[];
  int reloadCount = 0;
  int backCount = 0;
  int forwardCount = 0;
  bool disposed = false;

  bool _canGoBack = false;
  bool _canGoForward = false;

  @override
  bool get isEmbeddedSupported => true;

  @override
  String? get currentUrl => loadedUrls.isEmpty ? null : loadedUrls.last;

  @override
  void Function(String url)? onUrlChanged;

  @override
  void Function(String title)? onTitleChanged;

  @override
  void Function(bool loading)? onLoadingChanged;

  @override
  void Function(String blockedUrl)? onNavigationBlocked;

  @override
  void Function(String message)? onLoadError;

  @override
  Future<void> loadUrl(String url) async {
    loadedUrls.add(url);
    _canGoBack = loadedUrls.length > 1;
    onLoadingChanged?.call(true);
    onUrlChanged?.call(url);
    onLoadingChanged?.call(false);
  }

  @override
  Future<void> reload() async {
    reloadCount += 1;
  }

  @override
  Future<void> goBack() async {
    backCount += 1;
    _canGoForward = true;
  }

  @override
  Future<void> goForward() async {
    forwardCount += 1;
  }

  @override
  Future<bool> canGoBack() async => _canGoBack;

  @override
  Future<bool> canGoForward() async => _canGoForward;

  @override
  Widget buildView({Key? key, required BuildContext context}) {
    return Container(
      key: const Key('fake.preview.webview'),
      alignment: Alignment.center,
      child: Text(
        loadedUrls.isEmpty ? 'fake:empty' : 'fake:${loadedUrls.last}',
      ),
    );
  }

  @override
  void dispose() {
    disposed = true;
  }
}

ConnectionBloc _buildConnection() => ConnectionBloc(
  clientFactory: ({required baseUrl, required token}) => FakeTransport(),
);

Widget _wrapApp(Widget child) {
  final fTheme = buildSystemCjkTheme(dark: false);
  return MaterialApp(
    theme: ThemeData.light().copyWith(
      extensions: const <ThemeExtension<dynamic>>[AppVisualTokens.light],
    ),
    home: FTheme(
      data: fTheme,
      child: Scaffold(body: child),
    ),
  );
}

void main() {
  group('preview_url_guard', () {
    test('allows localhost, 127.0.0.1, and [::1] http/https URLs', () {
      expect(
        isAllowedLoopbackUri(parsePreviewUri('http://localhost:3000')!),
        isTrue,
      );
      expect(
        isAllowedLoopbackUri(parsePreviewUri('https://127.0.0.1:8443/app')!),
        isTrue,
      );
      expect(
        isAllowedLoopbackUri(parsePreviewUri('http://[::1]:5173/')!),
        isTrue,
      );
      expect(
        isAllowedLoopbackUri(parsePreviewUri('localhost:3000/dashboard')!),
        isTrue,
      );
    });

    test('rejects non-loopback origins and non-http(s) schemes', () {
      expect(
        isAllowedLoopbackUri(parsePreviewUri('https://example.com')!),
        isFalse,
      );
      expect(
        isAllowedLoopbackUri(parsePreviewUri('http://192.168.1.5:3000')!),
        isFalse,
      );
      expect(parsePreviewUri('javascript:alert(1)'), isNull);
      expect(parsePreviewUri('file:///etc/passwd'), isNull);
      expect(parsePreviewUri('   '), isNull);
    });

    test('formatPreviewHostLabel returns compact host:port label', () {
      expect(
        formatPreviewHostLabel('http://localhost:5173/docs'),
        'localhost:5173',
      );
      expect(formatPreviewHostLabel('http://127.0.0.1:3000'), '127.0.0.1:3000');
      expect(formatPreviewHostLabel(null), '预览');
    });
  });

  group('RightDockCubit preview tabs', () {
    test('enforces max 2 concurrent preview tabs and reuses matching URL', () {
      final conn = _buildConnection();
      final cubit = RightDockCubit(connection: conn);
      addTearDown(() async {
        await cubit.close();
        await conn.close();
      });

      expect(cubit.state.canAddPreviewTab, isTrue);

      final first = cubit.openPreviewTab(url: 'http://localhost:3000');
      expect(first, isNotNull);
      expect(cubit.state.previewTabCount, 1);

      // Matching URL reuses existing tab instead of opening a duplicate.
      final reused = cubit.openPreviewTab(url: 'http://localhost:3000');
      expect(reused?.id, first?.id);
      expect(cubit.state.previewTabCount, 1);

      // Second distinct URL opens a second preview tab.
      final second = cubit.openPreviewTab(url: 'http://localhost:5173');
      expect(second, isNotNull);
      expect(second?.id, isNot(first?.id));
      expect(cubit.state.previewTabCount, 2);
      expect(cubit.state.canAddPreviewTab, isFalse);

      // Third preview URL stays within the 2-tab cap by reusing an existing tab.
      final third = cubit.openPreviewTab(url: 'http://localhost:8080');
      expect(third, isNotNull);
      expect(third?.id, second?.id);
      expect(third?.previewUrl, 'http://localhost:8080');
      expect(cubit.state.previewTabCount, 2);

      final labels = resolveRightPanelTabLabels(cubit.state.tabs);
      expect(labels[first!.id]?.title, contains('localhost:3000'));
      expect(labels[second!.id]?.title, contains('localhost:8080'));
    });
  });

  group('PreviewTab widget', () {
    testWidgets(
      'navigates loopback URLs, triggers back/forward/reload, and blocks non-loopback URLs with guardrail notice',
      (tester) async {
        final adapter = _FakePreviewWebViewAdapter();
        final openedExternal = <String>[];
        final reportedUrls = <String>[];

        await tester.binding.setSurfaceSize(const Size(1100, 760));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          _wrapApp(
            PreviewTab(
              tabId: 'preview-1',
              initialUrl: 'http://localhost:3000',
              openSeq: 1,
              adapterFactory: ({onOpenExternalUrl}) => adapter,
              onOpenExternalUrl: (url) async => openedExternal.add(url),
              onUrlChanged: reportedUrls.add,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(adapter.loadedUrls, ['http://localhost:3000']);
        expect(find.byKey(const Key('fake.preview.webview')), findsOneWidget);

        // Navigate to a second loopback URL via URL bar submission.
        await tester.enterText(
          find.byKey(const Key('shell.preview.urlField')),
          'http://127.0.0.1:5173/app',
        );
        await tester.testTextInput.receiveAction(TextInputAction.go);
        await tester.pumpAndSettle();

        expect(adapter.loadedUrls, [
          'http://localhost:3000',
          'http://127.0.0.1:5173/app',
        ]);
        expect(reportedUrls.last, 'http://127.0.0.1:5173/app');

        // Reload, Back, Forward buttons invoke adapter.
        await tester.tap(find.byKey(const Key('shell.preview.reloadButton')));
        await tester.pump();
        expect(adapter.reloadCount, 1);

        await tester.tap(find.byKey(const Key('shell.preview.backButton')));
        await tester.pump();
        expect(adapter.backCount, 1);

        await tester.tap(find.byKey(const Key('shell.preview.forwardButton')));
        await tester.pump();
        expect(adapter.forwardCount, 1);

        // Viewport presets switch cleanly without overflow.
        await tester.tap(
          find.byKey(const Key('shell.preview.viewport.tablet')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.preview.viewportFrame.tablet')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('shell.preview.viewport.mobile')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.preview.viewportFrame.mobile')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('shell.preview.viewport.desktop')),
        );
        await tester.pumpAndSettle();

        // Non-loopback URL is blocked and renders inline guardrail notice.
        await tester.enterText(
          find.byKey(const Key('shell.preview.urlField')),
          'https://example.com/admin',
        );
        await tester.testTextInput.receiveAction(TextInputAction.go);
        await tester.pumpAndSettle();

        expect(adapter.loadedUrls.length, 2);
        expect(
          find.byKey(const Key('shell.preview.guardrailNotice')),
          findsOneWidget,
        );

        // Clicking Open in External Browser inside the guardrail notice calls handler.
        await tester.tap(
          find.byKey(const Key('shell.preview.guardrailOpenExternal')),
        );
        await tester.pumpAndSettle();
        expect(openedExternal, ['https://example.com/admin']);
      },
    );

    testWidgets(
      'Dev Server popover starts previewCommand in terminal, polls previewUrl, and reloads when ready',
      (tester) async {
        final adapter = _FakePreviewWebViewAdapter();
        final startedCommands = <Map<String, String?>>[];
        var probeCount = 0;

        await tester.binding.setSurfaceSize(const Size(1100, 760));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        const project = ProjectView(
          name: 'web-app',
          kind: 'local',
          path: '/tmp/web-app',
          previewCommand: 'npm run dev',
          previewUrl: 'http://localhost:5173',
        );

        await tester.pumpWidget(
          _wrapApp(
            PreviewTab(
              tabId: 'preview-2',
              projectName: 'web-app',
              rootPath: '/tmp/web-app',
              projects: const [project],
              canStartDevServer: true,
              adapterFactory: ({onOpenExternalUrl}) => adapter,
              onStartDevServer: ({cwd, projectName, required command}) {
                startedCommands.add({
                  'cwd': cwd,
                  'projectName': projectName,
                  'command': command,
                });
              },
              probeUrl: (uri) async {
                probeCount += 1;
                return probeCount >= 2;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Open Dev Server popover.
        await tester.tap(
          find.byKey(const Key('shell.preview.devServerButton')),
        );
        await tester.pumpAndSettle();

        expect(find.text('npm run dev'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.preview.devServerStartButton')),
          findsOneWidget,
        );

        // Click Start Dev Server.
        await tester.tap(
          find.byKey(const Key('shell.preview.devServerStartButton')),
        );
        await tester.pump();

        expect(startedCommands, [
          {
            'cwd': '/tmp/web-app',
            'projectName': 'web-app',
            'command': 'npm run dev',
          },
        ]);

        // Advance one poll interval so probeUrl returns true on 2nd attempt.
        await tester.pump(const Duration(milliseconds: 900));
        await tester.pumpAndSettle();

        expect(probeCount, greaterThanOrEqualTo(2));
        expect(adapter.loadedUrls, contains('http://localhost:5173'));
      },
    );
  });

  group('ProjectView & ProjectEditorCard preview fields', () {
    test('ProjectView serializes and parses previewCommand and previewUrl', () {
      final parsed = ProjectView.fromJson({
        'name': 'demo',
        'kind': 'local',
        'path': '/tmp/demo',
        'previewCommand': 'npm run dev',
        'previewUrl': 'http://localhost:3000',
      });
      expect(parsed.previewCommand, 'npm run dev');
      expect(parsed.previewUrl, 'http://localhost:3000');

      final json = parsed.toJson();
      expect(json['previewCommand'], 'npm run dev');
      expect(json['previewUrl'], 'http://localhost:3000');
    });

    testWidgets('ProjectEditorCard saves previewCommand and previewUrl', (
      tester,
    ) async {
      ProjectView? saved;
      const project = ProjectView(
        name: 'demo',
        kind: 'local',
        path: '/tmp/demo',
      );

      await tester.binding.setSurfaceSize(const Size(900, 1100));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        _wrapApp(
          SingleChildScrollView(
            child: ProjectEditorCard(
              conn: const HubConnectionState(),
              gov: const GovernanceState(),
              initialProject: project,
              onCancel: () {},
              onSave: (p, renameFrom) {
                saved = p;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.descendant(
          of: find.byKey(const Key('shell.projects.previewCommandField')),
          matching: find.byType(EditableText),
        ),
        'pnpm dev',
      );
      await tester.enterText(
        find.descendant(
          of: find.byKey(const Key('shell.projects.previewUrlField')),
          matching: find.byType(EditableText),
        ),
        'http://localhost:4321',
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('保存项目'));
      await tester.pumpAndSettle();

      expect(saved, isNotNull);
      expect(saved!.previewCommand, 'pnpm dev');
      expect(saved!.previewUrl, 'http://localhost:4321');
    });
  });

  group('UiActionCoordinator & UiActionChipBar open_preview', () {
    testWidgets('open_preview dispatches into RightDockCubit and opens dock', (
      tester,
    ) async {
      final conn = _buildConnection();
      final layoutCubit = ShellLayoutCubit();
      final dockCubit = RightDockCubit(connection: conn);
      addTearDown(() async {
        await layoutCubit.close();
        await dockCubit.close();
        await conn.close();
      });

      late BuildContext captured;
      await tester.pumpWidget(
        MaterialApp(
          home: MultiBlocProvider(
            providers: [
              BlocProvider<ShellLayoutCubit>.value(value: layoutCubit),
              BlocProvider<RightDockCubit>.value(value: dockCubit),
            ],
            child: Builder(
              builder: (context) {
                captured = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      UiActionCoordinator.dispatch(
        captured,
        const UiActionEvent(
          actionId: 'act-preview',
          kind: 'open_preview',
          payload: {'url': 'http://localhost:3000'},
          at: 1,
        ),
        sizeClass: WindowSizeClass.expanded,
      );

      expect(layoutCubit.state.rightInspectorOpen, isTrue);
      expect(dockCubit.state.activeTab.kind, RightPanelTabKind.preview);
      expect(dockCubit.state.activeTab.previewUrl, 'http://localhost:3000');
    });

    testWidgets(
      'UiActionChipBar renders open_preview chip and dispatches open_preview on tap',
      (tester) async {
        final conn = _buildConnection();
        final layoutCubit = ShellLayoutCubit();
        final dockCubit = RightDockCubit(connection: conn);
        addTearDown(() async {
          await layoutCubit.close();
          await dockCubit.close();
          await conn.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider<ShellLayoutCubit>.value(value: layoutCubit),
              BlocProvider<RightDockCubit>.value(value: dockCubit),
            ],
            child: _wrapApp(
              const UiActionChipBar(
                messageId: 42,
                links: [
                  UiActionLink(
                    kind: 'open_preview',
                    label: 'Open Preview · localhost:3000',
                    payload: {'url': 'http://localhost:3000'},
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Open Preview · localhost:3000'), findsOneWidget);
        await tester.tap(find.text('Open Preview · localhost:3000'));
        await tester.pump();

        expect(dockCubit.state.activeTab.kind, RightPanelTabKind.preview);
        expect(dockCubit.state.activeTab.previewUrl, 'http://localhost:3000');
      },
    );
  });
}
