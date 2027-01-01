import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/local_hub/local_hub_supervisor.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/connect/ui/connect_view.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/lobe_shell_view.dart';

import 'support/fake_transport.dart';

class _DelayedWhoamiTransport extends FakeTransport {
  final Completer<HubUser> whoamiCompleter = Completer<HubUser>();

  @override
  Future<HubUser> whoami() => whoamiCompleter.future;
}

class _StubLocalHubSupervisor implements LocalHubSupervisor {
  @override
  bool get isSupported => true;

  LocalHubInspection inspection;
  final LocalHubActionResult ensureResult = const LocalHubActionResult(
    ok: false,
    errorMessage: '端口已被占用',
    failureKind: LocalHubFailureKind.portConflict,
  );

  _StubLocalHubSupervisor({required this.inspection});

  @override
  Future<LocalHubInspection> inspect({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async => inspection;

  @override
  Future<LocalHubActionResult> initialize({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async => const LocalHubActionResult(ok: true);

  @override
  Future<LocalHubActionResult> ensureRunning({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async => ensureResult;

  @override
  Future<LocalHubActionResult> restart({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async => ensureResult;

  @override
  Future<LocalHubActionResult> stop({
    LocalHubPreferences prefs = const LocalHubPreferences(),
  }) async => const LocalHubActionResult(ok: true);

  @override
  Future<ConnectionConfig?> readLocalCredentials({
    LocalHubPreferences prefs = const LocalHubPreferences(),
  }) async => null;

  @override
  Future<String?> readLogTail({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int maxLines = 30,
  }) async => null;

  @override
  Future<void> syncQuitPolicy({required bool stopOnQuit}) async {}

  @override
  Future<bool> revealPath(String path) async => true;
}

void main() {
  group('web/index.html metadata and accessibility', () {
    test(
      'declares zh-CN language, zoomable viewport, and product metadata',
      () {
        final htmlFile = File('web/index.html');
        expect(htmlFile.existsSync(), isTrue);
        final html = htmlFile.readAsStringSync();

        expect(
          RegExp(r'<html\b[^>]*\blang="zh-CN"[^>]*>').hasMatch(html),
          isTrue,
          reason: 'Root <html> element must declare lang="zh-CN" (WCAG 3.1.1)',
        );
        expect(
          html.contains('<base href="\$FLUTTER_BASE_HREF">'),
          isTrue,
          reason: 'Must preserve Flutter base href placeholder',
        );

        final viewportMatch = RegExp(
          r'<meta\s+name="viewport"\s+content="([^"]+)"\s*/?>',
        ).firstMatch(html);
        expect(
          viewportMatch,
          isNotNull,
          reason: 'Must include a viewport meta tag',
        );
        final viewportContent = viewportMatch!.group(1)!;
        expect(viewportContent, contains('width=device-width'));
        expect(viewportContent, contains('initial-scale=1.0'));
        expect(viewportContent, isNot(contains('user-scalable=no')));
        expect(viewportContent, isNot(contains('maximum-scale=1.0')));

        expect(
          html,
          isNot(contains('A new Flutter project.')),
          reason: 'Must replace Flutter scaffold placeholder description',
        );

        final titleMatch = RegExp(r'<title>([^<]+)</title>').firstMatch(html);
        expect(titleMatch, isNotNull);
        final fallbackTitle = titleMatch!.group(1)!.trim();
        expect(fallbackTitle, isNotEmpty);
        expect(fallbackTitle, isNot('SuperAgent'));
        expect(fallbackTitle, contains('SuperAgent'));
      },
    );
  });

  group('SuperAgentGuiApp locale and dynamic titles', () {
    late List<String> switcherLabels;

    setUp(() {
      switcherLabels = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method ==
                'SystemChrome.setApplicationSwitcherDescription') {
              final args = call.arguments as Map<dynamic, dynamic>?;
              final label = args?['label'] as String?;
              if (label != null) {
                switcherLabels.add(label);
              }
            }
            return null;
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    testWidgets(
      'resolves Simplified Chinese locale (zh_CN) and sets ConnectView title',
      (tester) async {
        final fake = FakeTransport();
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();
        addTearDown(() {
          bloc.close();
          layoutCubit.close();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(connectionBloc: bloc, layoutCubit: layoutCubit),
        );
        await tester.pumpAndSettle();

        final connectContext = tester.element(find.byType(ConnectView));
        expect(
          Localizations.localeOf(connectContext),
          const Locale('zh', 'CN'),
        );
        expect(Localizations.localeOf(connectContext), isNotNull);

        final activeTitle = tester.widget<Title>(
          find
              .ancestor(
                of: find.byType(ConnectView),
                matching: find.byType(Title),
              )
              .first,
        );
        expect(activeTitle.title, '连接工作台 - SuperAgent');
        expect(switcherLabels.last, '连接工作台 - SuperAgent');
      },
    );

    testWidgets('updates Title while auto-connecting to a remote Hub', (
      tester,
    ) async {
      final delayed = _DelayedWhoamiTransport();
      final bloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => delayed,
      );
      final layoutCubit = ShellLayoutCubit();
      addTearDown(() {
        if (!delayed.whoamiCompleter.isCompleted) {
          delayed.whoamiCompleter.complete(delayed.user);
        }
        bloc.close();
        layoutCubit.close();
      });

      await tester.pumpWidget(
        SuperAgentGuiApp(connectionBloc: bloc, layoutCubit: layoutCubit),
      );
      await tester.pumpAndSettle();

      bloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'alice-token',
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.byKey(const Key('connect.autoReconnecting')), findsOneWidget);
      final activeTitle = tester.widget<Title>(
        find
            .ancestor(
              of: find.byKey(const Key('connect.autoReconnecting')),
              matching: find.byType(Title),
            )
            .first,
      );
      expect(activeTitle.title, '正在连接工作台 - SuperAgent');
      expect(switcherLabels.last, '正在连接工作台 - SuperAgent');
    });

    testWidgets('updates Title across local Hub bootstrap stages', (
      tester,
    ) async {
      final supervisor = _StubLocalHubSupervisor(
        inspection: const LocalHubInspection(
          supported: true,
          initialized: false,
          running: false,
          port: 8787,
          hubUrl: 'http://127.0.0.1:8787',
          dataDir: '/tmp/.superagent',
          logFile: '/tmp/.superagent/hub.log',
        ),
      );
      final fake = FakeTransport();
      final bloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
        localHubSupervisor: supervisor,
      );
      final layoutCubit = ShellLayoutCubit();
      addTearDown(() {
        bloc.close();
        layoutCubit.close();
      });

      bloc.add(const ConnectionBootstrapped());
      await tester.pumpWidget(
        SuperAgentGuiApp(connectionBloc: bloc, layoutCubit: layoutCubit),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('connect.localBootstrap')), findsOneWidget);
      final needsInitTitle = tester.widget<Title>(
        find
            .ancestor(
              of: find.byKey(const Key('connect.localBootstrap')),
              matching: find.byType(Title),
            )
            .first,
      );
      expect(needsInitTitle.title, '初始化本机服务 - SuperAgent');
      expect(switcherLabels.last, '初始化本机服务 - SuperAgent');

      // Now simulate an initialized local Hub whose start fails.
      supervisor.inspection = const LocalHubInspection(
        supported: true,
        initialized: true,
        running: false,
        port: 8787,
        hubUrl: 'http://127.0.0.1:8787',
        dataDir: '/tmp/.superagent',
        logFile: '/tmp/.superagent/hub.log',
      );
      bloc.add(const LocalHubConnectRequested());
      await tester.pumpAndSettle();

      final failedTitle = tester.widget<Title>(
        find
            .ancestor(
              of: find.byKey(const Key('connect.localBootstrap')),
              matching: find.byType(Title),
            )
            .first,
      );
      expect(failedTitle.title, '本机服务启动失败 - SuperAgent');
      expect(switcherLabels.last, '本机服务启动失败 - SuperAgent');
    });

    testWidgets(
      'updates dynamic Title in LobeShellView across NavSection transitions',
      (tester) async {
        final fake = FakeTransport();
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          bloc.close();
          layoutCubit.close();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(connectionBloc: bloc, layoutCubit: layoutCubit),
        );
        await tester.pumpAndSettle();

        bloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'alice-token',
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(LobeShellView), findsOneWidget);

        Title shellTitle() => tester.widget<Title>(
          find
              .descendant(
                of: find.byType(LobeShellView),
                matching: find.byType(Title),
              )
              .first,
        );

        expect(
          shellTitle().title,
          '${NavSection.workbench.label} - SuperAgent',
        );
        expect(
          switcherLabels.last,
          '${NavSection.workbench.label} - SuperAgent',
        );

        final expectedBySection = <NavSection, String>{
          NavSection.work: '任务 · 看板 - SuperAgent',
          NavSection.plans: '计划 - SuperAgent',
          NavSection.projects: '设置 · ${NavSection.projects.label} - SuperAgent',
          NavSection.appearance:
              '设置 · ${NavSection.appearance.label} - SuperAgent',
          NavSection.general: '设置 · ${NavSection.general.label} - SuperAgent',
          NavSection.workbench: '${NavSection.workbench.label} - SuperAgent',
        };
        for (final entry in expectedBySection.entries) {
          layoutCubit.selectSection(entry.key);
          await tester.pumpAndSettle();
          expect(shellTitle().title, entry.value);
          expect(switcherLabels.last, entry.value);
        }
      },
    );
  });
}
