import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/utils/external_url.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/core/widgets/live_status_region.dart';
import 'package:superagent_gui/core/widgets/markdown_message_body.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/inspector/ticket_inspector_pane.dart';
import 'package:superagent_ui/superagent_ui.dart';

import 'support/fake_transport.dart';

const MethodChannel _urlLauncherChannel = MethodChannel(
  'plugins.flutter.io/url_launcher',
);

List<String> _installRecordingUrlLauncherMock({bool launchResult = true}) {
  final launchedUrls = <String>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_urlLauncherChannel, (call) async {
        final args = call.arguments;
        if (args is Map && args['url'] is String) {
          launchedUrls.add(args['url'] as String);
        } else if (args is String) {
          launchedUrls.add(args);
        } else {
          launchedUrls.add(call.method);
        }
        return launchResult;
      });
  addTearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_urlLauncherChannel, null);
  });
  return launchedUrls;
}

Widget _wrapWithToastApp(Widget child) {
  return MaterialApp(
    theme: ThemeData(extensions: const [AppVisualTokens.light]),
    home: SaTheme(
      data: SaTokens.light,
      child: AppTheme(
        data: systemCjkLightDesktopTheme,
        child: ActionToastHost(child: Scaffold(body: child)),
      ),
    ),
  );
}

void _expectErrorToast(WidgetTester tester, String expectedTextSubstring) {
  final toastFinder = find.byKey(const Key('shell.actionToast'));
  expect(toastFinder, findsOneWidget);
  expect(
    find.descendant(
      of: toastFinder,
      matching: find.byIcon(LucideIcons.triangleAlert),
    ),
    findsOneWidget,
  );
  final liveFinder = find.descendant(
    of: toastFinder,
    matching: find.byType(LiveStatusRegion),
  );
  expect(liveFinder, findsOneWidget);
  final live = tester.widget<LiveStatusRegion>(liveFinder);
  expect(live.kind, LiveStatusKind.alert);
  expect(live.label, contains(expectedTextSubstring));
}

void main() {
  group('parseAllowedExternalUri', () {
    test('accepts http and https URLs with non-empty host', () {
      expect(
        parseAllowedExternalUri('https://example.com'),
        Uri.parse('https://example.com'),
      );
      expect(
        parseAllowedExternalUri('http://example.com/docs?q=1#top'),
        Uri.parse('http://example.com/docs?q=1#top'),
      );
      expect(
        parseAllowedExternalUri('  https://example.com/trimmed  '),
        Uri.parse('https://example.com/trimmed'),
      );
      expect(
        parseAllowedExternalUri('HTTPS://EXAMPLE.COM/path')?.scheme,
        'https',
      );
      expect(parseAllowedExternalUri('HTTP://127.0.0.1:7788/')?.scheme, 'http');
      expect(parseAllowedExternalUri('http://[::1]:7788/health')?.host, '::1');
    });

    test('rejects non-HTTP(S) schemes, hostless URIs, and invalid input', () {
      const rejected = [
        '',
        '   ',
        'file:///tmp/canary.txt',
        'javascript:alert(1)',
        'JAVASCRIPT:alert(1)',
        'custom-scheme://canary.invalid/test',
        'mailto:user@example.com',
        'tel:+1234567890',
        'data:text/html,<script>alert(1)</script>',
        'https://',
        'http://',
        'https:///missing-host',
        'http:?query=only',
        '//example.com/scheme-relative',
        '/local/relative/path',
        'example.com/no-scheme',
        'https://trusted.com@evil.com',
        'http://user:pass@example.com/path',
      ];
      for (final raw in rejected) {
        expect(
          parseAllowedExternalUri(raw),
          isNull,
          reason: 'Expected "$raw" to be rejected',
        );
      }
    });
  });

  group('MarkdownMessageBody external URL allowlist', () {
    testWidgets(
      'launches https links and blocks file, javascript, and custom schemes with error toast',
      (tester) async {
        final launchedUrls = _installRecordingUrlLauncherMock();

        await tester.pumpWidget(
          _wrapWithToastApp(
            const Padding(
              padding: EdgeInsets.all(16),
              child: MarkdownMessageBody(
                data:
                    '[Safe Link](https://example.com)\n\n'
                    '[File Link](file:///tmp/canary.txt)\n\n'
                    '[Script Link](javascript:alert(1))\n\n'
                    '[Custom Link](custom-scheme://canary.invalid/test)',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Legitimate https link launches cleanly with no error toast.
        await tester.tap(find.textContaining('Safe Link', findRichText: true));
        await tester.pumpAndSettle();
        expect(launchedUrls, ['https://example.com']);
        expect(find.byKey(const Key('shell.actionToast')), findsNothing);

        // Blocked schemes must never reach the platform URL launcher and must
        // surface the error toast.
        final blockedCases = <(String label, String url)>[
          ('File Link', 'file:///tmp/canary.txt'),
          ('Script Link', 'javascript:alert(1)'),
          ('Custom Link', 'custom-scheme://canary.invalid/test'),
        ];
        for (final (label, url) in blockedCases) {
          await tester.tap(find.textContaining(label, findRichText: true));
          await tester.pumpAndSettle();
          expect(launchedUrls, [
            'https://example.com',
          ], reason: 'Blocked URL "$url" must not invoke url_launcher');
          _expectErrorToast(tester, '无法打开链接：$url');

          await tester.tap(find.byKey(const Key('shell.actionToast.dismiss')));
          await tester.pump(const Duration(milliseconds: 250));
          expect(find.byKey(const Key('shell.actionToast')), findsNothing);
        }
      },
    );
  });

  group('TicketInspectorPane follow link allowlist', () {
    testWidgets(
      'launches https follow links and blocks file, javascript, and custom schemes with error toast',
      (tester) async {
        final launchedUrls = _installRecordingUrlLauncherMock();

        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport();

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final gov = GovernanceBloc(connection: conn);
        final mainSession = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detail,
        );
        final layout = ShellLayoutCubit(storage: storage);

        addTearDown(() async {
          await layout.close();
          await mainSession.close();
          await gov.close();
          await detail.close();
          await board.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));

        final selected = TicketSummary(
          id: 'T-url-guard',
          shortName: 'URL guard ticket',
          title: 'URL guard ticket',
          phase: TicketPhase.personAnswer,
          createdAt: 1000,
          updatedAt: 2000,
          follows: const [
            FollowedLink(url: 'https://example.com', closed: false),
            FollowedLink(url: 'file:///tmp/canary.txt', closed: false),
            FollowedLink(url: 'javascript:alert(1)', closed: false),
            FollowedLink(
              url: 'custom-scheme://canary.invalid/test',
              closed: false,
            ),
          ],
        );

        await tester.binding.setSurfaceSize(const Size(1200, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: board),
              BlocProvider.value(value: detail),
              BlocProvider.value(value: gov),
              BlocProvider.value(value: mainSession),
              BlocProvider.value(value: layout),
            ],
            child: _wrapWithToastApp(
              TicketInspectorPane(
                inspectorTab: layout.state.inspectorTab,
                monoFontFamily: layout.state.monoFontFamily,
                monoFontSize: layout.state.monoFontSize,
                gov: gov.state,
                detail: TicketDetailState(
                  openTicketId: selected.id,
                  ticket: selected,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 0) https://example.com launches cleanly without error toast.
        await tester.tap(find.byKey(const Key('shell.rightPanel.prLink.0')));
        await tester.pumpAndSettle();
        expect(launchedUrls, ['https://example.com']);
        expect(find.byKey(const Key('shell.actionToast')), findsNothing);

        // 1-3) Non-HTTP(S) schemes are blocked and show the error toast.
        final blockedCases = <(int idx, String url)>[
          (1, 'file:///tmp/canary.txt'),
          (2, 'javascript:alert(1)'),
          (3, 'custom-scheme://canary.invalid/test'),
        ];
        for (final (idx, url) in blockedCases) {
          await tester.tap(find.byKey(Key('shell.rightPanel.prLink.$idx')));
          await tester.pumpAndSettle();
          expect(launchedUrls, [
            'https://example.com',
          ], reason: 'Blocked follow URL "$url" must not invoke url_launcher');
          _expectErrorToast(tester, '无法打开外部链接：$url');

          await tester.tap(find.byKey(const Key('shell.actionToast.dismiss')));
          await tester.pump(const Duration(milliseconds: 250));
          expect(find.byKey(const Key('shell.actionToast')), findsNothing);
        }
      },
    );
  });
}
