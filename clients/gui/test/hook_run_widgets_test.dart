import 'dart:async';

import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/core/widgets/hook_run_widgets.dart';
import 'package:superagent_gui/core/widgets/semantic_heading.dart';
import 'package:superagent_ui/superagent_ui.dart';

HookRunView _sampleRun({
  String id = 'hr_1',
  String hookName = '清理工作区',
  String status = 'failed',
  String? logPath = '/tmp/hooks/hr_1.log',
  int? durationMs = 1250,
  String? error = 'exited with code 1',
}) {
  return HookRunView(
    id: id,
    hookId: 'clean-ws',
    hookName: hookName,
    sourceScope: 'project',
    event: 'plan.completed',
    entityId: '1',
    planId: 1,
    planSlug: 'demo',
    command: './clean.sh',
    cwd: '/tmp/driver',
    status: status,
    logPath: logPath,
    durationMs: durationMs,
    error: error,
  );
}

Widget _wrapApp(Widget child) {
  return MaterialApp(
    home: AppTheme(
      data: systemCjkLightDesktopTheme,
      child: ActionToastHost(child: Scaffold(body: child)),
    ),
  );
}

void main() {
  group('hookRunStatusBadgeVariant', () {
    test('maps failed and timed_out to error', () {
      expect(hookRunStatusBadgeVariant('failed'), SaBadgeVariant.error);
      expect(hookRunStatusBadgeVariant('timed_out'), SaBadgeVariant.error);
    });

    test('maps succeeded to neutral', () {
      expect(hookRunStatusBadgeVariant('succeeded'), SaBadgeVariant.neutral);
    });

    test('maps running, queued, and unknown statuses to outline', () {
      expect(hookRunStatusBadgeVariant('running'), SaBadgeVariant.outline);
      expect(hookRunStatusBadgeVariant('queued'), SaBadgeVariant.outline);
      expect(hookRunStatusBadgeVariant('pending'), SaBadgeVariant.outline);
    });
  });

  group('formatHookRunDuration', () {
    test('formats milliseconds as one-decimal seconds', () {
      expect(formatHookRunDuration(0), '0.0s');
      expect(formatHookRunDuration(500), '0.5s');
      expect(formatHookRunDuration(1250), '1.3s');
      expect(formatHookRunDuration(10000), '10.0s');
    });
  });

  group('showHookRunLogDialog', () {
    testWidgets(
      'renders SemanticsRole.dialog, level-2 SemanticHeading, log text, and closes',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            _wrapApp(
              Builder(
                builder: (context) => SaButton.custom(
                  key: const Key('open.log'),
                  onPressed: () => showHookRunLogDialog(
                    context,
                    title: '日志 · 清理工作区',
                    loadLog: () async => const HookRunLogView(
                      runId: 'hr_1',
                      logPath: '/tmp/hooks/hr_1.log',
                      content: 'line 1\nline 2',
                      truncated: false,
                    ),
                  ),
                  child: const Text('打开日志'),
                ),
              ),
            ),
          );

          await tester.tap(find.byKey(const Key('open.log')));
          await tester.pumpAndSettle();

          final dialogSemantics = tester.widget<Semantics>(
            find.byWidgetPredicate(
              (w) =>
                  w is Semantics &&
                  w.properties.role == SemanticsRole.dialog &&
                  w.properties.label == '日志 · 清理工作区',
            ),
          );
          expect(dialogSemantics.properties.scopesRoute, isTrue);
          expect(dialogSemantics.properties.namesRoute, isTrue);

          final heading = tester.widget<SemanticHeading>(
            find.byType(SemanticHeading),
          );
          expect(heading.level, 2);
          expect(find.text('日志 · 清理工作区'), findsOneWidget);
          expect(find.text('line 1\nline 2'), findsOneWidget);

          await tester.tap(find.text('关闭'));
          await tester.pumpAndSettle();
          expect(find.byType(SaDialog), findsNothing);
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets('shows empty fallback when log is null or empty', (
      tester,
    ) async {
      HookRunLogView? nextLog;

      await tester.pumpWidget(
        _wrapApp(
          Builder(
            builder: (context) => SaButton.custom(
              key: const Key('open.log'),
              onPressed: () => showHookRunLogDialog(
                context,
                title: '日志 · 空输出',
                loadLog: () async => nextLog,
              ),
              child: const Text('打开日志'),
            ),
          ),
        ),
      );

      // Case 1: null log
      nextLog = null;
      await tester.tap(find.byKey(const Key('open.log')));
      await tester.pumpAndSettle();
      expect(find.text('（无日志输出）'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();

      // Case 2: empty content
      nextLog = const HookRunLogView(
        runId: 'hr_1',
        logPath: '/tmp/hooks/hr_1.log',
        content: '',
        truncated: false,
      );
      await tester.tap(find.byKey(const Key('open.log')));
      await tester.pumpAndSettle();
      expect(find.text('（无日志输出）'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
    });

    testWidgets('shows ActionToastScope error toast when log loader throws', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrapApp(
          Builder(
            builder: (context) => SaButton.custom(
              key: const Key('open.log'),
              onPressed: () => showHookRunLogDialog(
                context,
                title: '日志 · 失败',
                loadLog: () async => throw Exception('log file missing'),
              ),
              child: const Text('打开日志'),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('open.log')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byType(SaDialog), findsNothing);
      expect(find.textContaining('读取日志失败'), findsOneWidget);
    });

    testWidgets(
      'does not throw when caller unmounts before log loader completes',
      (tester) async {
        final completer = Completer<HookRunLogView?>();

        await tester.pumpWidget(
          _wrapApp(
            Builder(
              builder: (context) => SaButton.custom(
                key: const Key('open.log'),
                onPressed: () => showHookRunLogDialog(
                  context,
                  title: '日志 · 卸载',
                  loadLog: () => completer.future,
                ),
                child: const Text('打开日志'),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const Key('open.log')));
        await tester.pump();

        // Unmount the opener before the async read finishes.
        await tester.pumpWidget(_wrapApp(const SizedBox.shrink()));
        completer.complete(
          const HookRunLogView(
            runId: 'hr_1',
            logPath: '/tmp/hooks/hr_1.log',
            content: 'late log',
            truncated: false,
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(SaDialog), findsNothing);
      },
    );

    testWidgets('fits within narrow 320x256 viewport without overflow', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 256);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        _wrapApp(
          Builder(
            builder: (context) => SaButton.custom(
              key: const Key('open.log'),
              onPressed: () => showHookRunLogDialog(
                context,
                title: '生命周期钩子日志 · 非常长的钩子名称用于验证窄屏折行',
                loadLog: () async => HookRunLogView(
                  runId: 'hr_1',
                  logPath: '/tmp/hooks/hr_1.log',
                  content: List.generate(30, (i) => 'log line $i').join('\n'),
                  truncated: false,
                ),
              ),
              child: const Text('打开日志'),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('open.log')));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(SaDialog), findsOneWidget);
      final dialogBox = tester.getRect(find.byType(SaDialog));
      expect(dialogBox.width, lessThanOrEqualTo(320));
      expect(dialogBox.height, lessThanOrEqualTo(256));
    });
  });

  group('HookRunRow', () {
    testWidgets(
      'renders badge, body, log action, and gates retry action by onRetry and retryEnabled',
      (tester) async {
        var logTapped = 0;
        var retryTapped = 0;

        await tester.pumpWidget(
          _wrapApp(
            Column(
              children: [
                HookRunRow(
                  key: const Key('row.retryable'),
                  run: _sampleRun(id: 'r1', status: 'failed'),
                  actionKeyPrefix: 'row.r1',
                  onViewLog: () => logTapped++,
                  onRetry: () => retryTapped++,
                  body: const Text('body r1'),
                ),
                HookRunRow(
                  key: const Key('row.noRetry'),
                  run: _sampleRun(
                    id: 'r2',
                    status: 'succeeded',
                    logPath: null,
                    error: null,
                  ),
                  actionKeyPrefix: 'row.r2',
                  onViewLog: () => logTapped++,
                  onRetry: null,
                  body: const Text('body r2'),
                ),
                HookRunRow(
                  key: const Key('row.disabledRetry'),
                  run: _sampleRun(id: 'r3', status: 'timed_out'),
                  actionKeyPrefix: 'row.r3',
                  onViewLog: () => logTapped++,
                  onRetry: () => retryTapped++,
                  retryEnabled: false,
                  body: const Text('body r3'),
                ),
              ],
            ),
          ),
        );

        // r1: failed badge + both log & retry enabled
        expect(find.text('body r1'), findsOneWidget);
        expect(find.byKey(const Key('row.r1.log')), findsOneWidget);
        expect(find.byKey(const Key('row.r1.retry')), findsOneWidget);
        await tester.tap(find.byKey(const Key('row.r1.log')));
        await tester.tap(find.byKey(const Key('row.r1.retry')));
        expect(logTapped, 1);
        expect(retryTapped, 1);

        // r2: no logPath and null onRetry -> neither button shown
        expect(find.text('body r2'), findsOneWidget);
        expect(find.byKey(const Key('row.r2.log')), findsNothing);
        expect(find.byKey(const Key('row.r2.retry')), findsNothing);

        // r3: retry button shown but disabled when retryEnabled is false
        final disabledRetry = tester.widget<SaButton>(
          find.byKey(const Key('row.r3.retry')),
        );
        expect(disabledRetry.onPressed, isNull);
      },
    );

    testWidgets(
      'respects promoteFirstActionToPrimary when collapsing below collapseBelowWidth',
      (tester) async {
        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 300,
              child: Column(
                children: [
                  HookRunRow(
                    run: _sampleRun(id: 'primary'),
                    actionKeyPrefix: 'row.primary',
                    collapseBelowWidth: 420,
                    promoteFirstActionToPrimary: true,
                    onViewLog: () {},
                    onRetry: () {},
                    body: const Text('primary row'),
                  ),
                  HookRunRow(
                    run: _sampleRun(id: 'secondary'),
                    actionKeyPrefix: 'row.secondary',
                    collapseBelowWidth: 360,
                    promoteFirstActionToPrimary: false,
                    onViewLog: () {},
                    onRetry: () {},
                    body: const Text('secondary row'),
                  ),
                ],
              ),
            ),
          ),
        );

        // promoteFirstActionToPrimary: true keeps 日志 inline and puts 重试 in moreMenu.
        expect(find.byKey(const Key('row.primary.log')), findsOneWidget);
        expect(find.byKey(const Key('row.primary.retry')), findsNothing);
        expect(find.byKey(const Key('row.primary.moreMenu')), findsOneWidget);

        // promoteFirstActionToPrimary: false puts both 日志 and 重试 in moreMenu.
        expect(find.byKey(const Key('row.secondary.log')), findsNothing);
        expect(find.byKey(const Key('row.secondary.retry')), findsNothing);
        expect(find.byKey(const Key('row.secondary.moreMenu')), findsOneWidget);
      },
    );
  });
}
