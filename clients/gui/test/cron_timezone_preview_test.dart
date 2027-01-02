import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/timezone/iana_timezone.dart';
import 'package:superagent_gui/core/widgets/completion_popup.dart';
import 'package:superagent_gui/features/governance/ui/cron/cron_job_detail_view.dart';

/// WCAG relative luminance of [c] (alpha ignored).
double _luminance(Color c) {
  double channel(int v) {
    final s = v / 255.0;
    return s <= 0.03928
        ? s / 12.92
        : ((s + 0.055) / 1.055) * ((s + 0.055) / 1.055);
  }

  return 0.2126 * channel((c.r * 255).round()) +
      0.7152 * channel((c.g * 255).round()) +
      0.0722 * channel((c.b * 255).round());
}

/// WCAG contrast ratio between two opaque colors (1.0 = indistinguishable).
double _contrastRatio(Color a, Color b) {
  final la = _luminance(a);
  final lb = _luminance(b);
  final hi = la > lb ? la : lb;
  final lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

Widget _wrapForui(Widget child, {bool dark = false}) {
  final tokens = dark ? AppVisualTokens.dark : AppVisualTokens.light;
  return MaterialApp(
    theme: (dark ? ThemeData.dark() : ThemeData.light()).copyWith(
      extensions: [tokens],
    ),
    home: AppTheme(
      data: dark ? systemCjkDarkDesktopTheme : systemCjkLightDesktopTheme,
      child: Scaffold(body: child),
    ),
  );
}

void main() {
  setUpAll(() {
    ensureTimezoneDatabaseInitialized();
  });

  group('IANA timezone validation and formatting helpers', () {
    test('isValidIanaTimezone checks canonical IANA zones and trims input', () {
      expect(isValidIanaTimezone('UTC'), isTrue);
      expect(isValidIanaTimezone('  Asia/Shanghai  '), isTrue);
      expect(isValidIanaTimezone('America/New_York'), isTrue);
      expect(isValidIanaTimezone('Europe/London'), isTrue);

      expect(isValidIanaTimezone(''), isFalse);
      expect(isValidIanaTimezone('   '), isFalse);
      expect(isValidIanaTimezone('UTC+8'), isFalse);
      expect(isValidIanaTimezone('Mars/Olympus'), isFalse);
      // Client lookup is exact-case against the bundled slim database.
      expect(isValidIanaTimezone('asia/shanghai'), isFalse);
    });

    test(
      'accepts empty/null and valid IANA zones, rejects invalid strings',
      () {
        expect(validateIanaTimezone(null), isNull);
        expect(validateIanaTimezone(''), isNull);
        expect(validateIanaTimezone('   '), isNull);
        expect(validateIanaTimezone('UTC'), isNull);
        expect(validateIanaTimezone('Asia/Shanghai'), isNull);
        expect(validateIanaTimezone('America/New_York'), isNull);
        expect(validateIanaTimezone('Europe/London'), isNull);

        final errUtcOffset = validateIanaTimezone('UTC+8');
        expect(errUtcOffset, isNotNull);
        expect(errUtcOffset, contains('无效的 IANA 时区'));
        expect(errUtcOffset, contains('UTC+8'));

        final errUnknown = validateIanaTimezone('Mars/Olympus');
        expect(errUnknown, isNotNull);
        expect(errUnknown, contains('Mars/Olympus'));
      },
    );

    test(
      'listIanaTimezoneOptions returns sorted options with DST-aware offsets',
      () {
        final winter = DateTime.utc(2026, 1, 15, 12, 0);
        final summer = DateTime.utc(2026, 7, 15, 12, 0);

        final winterOpts = listIanaTimezoneOptions(referenceTime: winter);
        final summerOpts = listIanaTimezoneOptions(referenceTime: summer);

        expect(winterOpts.length, greaterThan(100));
        final ids = winterOpts.map((o) => o.id).toList();
        final sortedIds = [...ids]..sort();
        expect(ids, sortedIds);
        expect(ids, containsAll(['UTC', 'Asia/Shanghai', 'America/New_York']));

        final nyWinter = winterOpts.firstWhere(
          (o) => o.id == 'America/New_York',
        );
        final nySummer = summerOpts.firstWhere(
          (o) => o.id == 'America/New_York',
        );
        expect(nyWinter.offsetLabel, 'UTC-5');
        expect(nyWinter.offsetMinutes, -300);
        expect(nyWinter.displayLabel, 'America/New_York (UTC-5)');
        expect(nySummer.offsetLabel, 'UTC-4');
        expect(nySummer.offsetMinutes, -240);
      },
    );

    test('IanaTimezoneOption.matchesQuery matches id, offset, and label', () {
      const opt = IanaTimezoneOption(
        id: 'Asia/Shanghai',
        offsetLabel: 'UTC+8',
        offsetMinutes: 480,
      );
      expect(opt.matchesQuery(''), isTrue);
      expect(opt.matchesQuery('   '), isTrue);
      expect(opt.matchesQuery('shanghai'), isTrue);
      expect(opt.matchesQuery('ASIA/'), isTrue);
      expect(opt.matchesQuery('+8'), isTrue);
      expect(opt.matchesQuery('utc+8'), isTrue);
      expect(opt.matchesQuery('shanghai (utc+8)'), isTrue);
      expect(opt.matchesQuery('london'), isFalse);
      expect(opt.matchesQuery('-5'), isFalse);
    });

    test('formatIanaTimezoneLabel, formatIanaTimezoneOffset, and formatLocalTimezoneLabel', () {
      final winter = DateTime.utc(2026, 1, 15, 12, 0);
      final summer = DateTime.utc(2026, 7, 15, 12, 0);

      expect(
        formatIanaTimezoneOffset('America/New_York', referenceTime: winter),
        'UTC-5',
      );
      expect(
        formatIanaTimezoneOffset('America/New_York', referenceTime: summer),
        'UTC-4',
      );
      expect(formatIanaTimezoneOffset('UTC', referenceTime: winter), 'UTC+0');
      expect(formatIanaTimezoneOffset('UTC+8'), isNull);
      expect(formatIanaTimezoneOffset(''), isNull);

      expect(
        formatIanaTimezoneLabel('America/New_York', referenceTime: winter),
        'America/New_York (UTC-5)',
      );
      expect(
        formatIanaTimezoneLabel('  America/New_York  ', referenceTime: summer),
        'America/New_York (UTC-4)',
      );
      expect(
        formatIanaTimezoneLabel('UTC', referenceTime: winter),
        'UTC (UTC+0)',
      );
      expect(formatIanaTimezoneLabel('UTC+8'), 'UTC+8');

      final localLabel = formatLocalTimezoneLabel(winter);
      final expectedOffset = formatUtcOffset(winter.toLocal().timeZoneOffset);
      expect(localLabel, contains(expectedOffset));
    });

    test('formats UTC offsets and zoned preview timestamps', () {
      expect(formatUtcOffset(const Duration(hours: 8)), 'UTC+8');
      expect(formatUtcOffset(const Duration(hours: -5)), 'UTC-5');
      expect(
        formatUtcOffset(const Duration(hours: 5, minutes: 30)),
        'UTC+5:30',
      );
      expect(formatUtcOffset(Duration.zero), 'UTC+0');

      final nyLoc = resolveIanaLocation('America/New_York')!;
      final winterInstant = DateTime.utc(2026, 12, 31, 14, 0);
      expect(
        formatZonedPreviewDateTime(winterInstant, location: nyLoc),
        '2026-12-31 (周四) 09:00 EST (UTC-5)',
      );

      final summerInstant = DateTime.utc(2026, 7, 1, 13, 0);
      expect(
        formatZonedPreviewDateTime(summerInstant, location: nyLoc),
        '2026-07-01 (周三) 09:00 EDT (UTC-4)',
      );
    });
  });

  group('previewCronNextRunsLocal parity with Hub previewNextRuns', () {
    test(
      'everyMs branch returns epoch-aligned runs and enforces tz validation',
      () {
        const hourMs = 3600000;
        final now = DateTime.utc(2026, 12, 30, 12, 15);
        final res = previewCronNextRunsLocal(
          const CronJobView(
            job: 'hourly-poll',
            enabled: true,
            everyMs: hourMs,
            timezone: 'America/New_York',
          ),
          now,
          count: 3,
        );
        expect(res.error, isNull);
        expect(res.runs.map((d) => d.toUtc().toIso8601String()).toList(), [
          '2026-12-30T13:00:00.000Z',
          '2026-12-30T14:00:00.000Z',
          '2026-12-30T15:00:00.000Z',
        ]);

        final invalidTzRes = previewCronNextRunsLocal(
          const CronJobView(
            job: 'hourly-poll-bad-tz',
            enabled: true,
            everyMs: hourMs,
            timezone: 'UTC+8',
          ),
          now,
          count: 3,
        );
        expect(invalidTzRes.runs, isEmpty);
        expect(invalidTzRes.error, contains('无效的 IANA 时区'));

        final disabledRes = previewCronNextRunsLocal(
          const CronJobView(
            job: 'hourly-disabled',
            enabled: false,
            everyMs: hourMs,
          ),
          now,
          count: 3,
        );
        expect(disabledRes.runs, isEmpty);
        expect(disabledRes.error, isNull);
      },
    );

    test('rejects invalid IANA timezone immediately', () {
      final res = previewCronNextRunsLocal(
        const CronJobView(
          job: 'bad-tz',
          enabled: true,
          at: ['09:00'],
          timezone: 'UTC+8',
        ),
        DateTime.utc(2026, 12, 30, 12, 0),
      );
      expect(res.runs, isEmpty);
      expect(res.error, contains('无效的 IANA 时区'));
      expect(res.error, contains('UTC+8'));
    });

    test('daily schedule in America/New_York winter matches Hub', () {
      final res = previewCronNextRunsLocal(
        const CronJobView(
          job: 'ny-daily',
          enabled: true,
          at: ['09:00'],
          timezone: 'America/New_York',
        ),
        DateTime.utc(2026, 12, 30, 15, 0),
        count: 3,
      );
      expect(res.error, isNull);
      expect(res.runs.map((d) => d.toUtc().toIso8601String()).toList(), [
        '2026-12-31T14:00:00.000Z',
        '2027-01-01T14:00:00.000Z',
        '2027-01-02T14:00:00.000Z',
      ]);
    });

    test('weekly schedule in Europe/London across GMT->BST spring-forward matches Hub', () {
      final res = previewCronNextRunsLocal(
        const CronJobView(
          job: 'london-weekly',
          enabled: true,
          at: ['08:30'],
          weekdays: [1],
          timezone: 'Europe/London',
        ),
        DateTime.utc(2026, 3, 20, 0, 0),
        count: 2,
      );
      expect(res.error, isNull);
      expect(res.runs.map((d) => d.toUtc().toIso8601String()).toList(), [
        '2026-03-23T08:30:00.000Z',
        '2026-03-30T07:30:00.000Z',
      ]);
    });

    test('cron expression across America/New_York DST spring-forward skips nonexistent 02:30', () {
      final res = previewCronNextRunsLocal(
        const CronJobView(
          job: 'ny-cron-spring',
          enabled: true,
          cron: '30 2 * * *',
          timezone: 'America/New_York',
        ),
        DateTime.utc(2026, 3, 7, 6, 0),
        count: 3,
      );
      expect(res.error, isNull);
      expect(res.runs.map((d) => d.toUtc().toIso8601String()).toList(), [
        '2026-03-07T07:30:00.000Z',
        '2026-03-09T06:30:00.000Z',
        '2026-03-10T06:30:00.000Z',
      ]);
    });

    test('cron expression across America/New_York DST fall-back matches both 01:30 occurrences', () {
      final res = previewCronNextRunsLocal(
        const CronJobView(
          job: 'ny-cron-fallback',
          enabled: true,
          cron: '30 1 * * *',
          timezone: 'America/New_York',
        ),
        DateTime.utc(2026, 11, 1, 4, 0),
        count: 3,
      );
      expect(res.error, isNull);
      expect(res.runs.map((d) => d.toUtc().toIso8601String()).toList(), [
        '2026-11-01T05:30:00.000Z',
        '2026-11-01T06:30:00.000Z',
        '2026-11-02T06:30:00.000Z',
      ]);
    });

    test('daily at-schedule across America/New_York DST spring-forward and fall-back matches Hub', () {
      final springRes = previewCronNextRunsLocal(
        const CronJobView(
          job: 'ny-at-spring',
          enabled: true,
          at: ['02:30'],
          timezone: 'America/New_York',
        ),
        DateTime.utc(2026, 3, 7, 6, 0),
        count: 3,
      );
      expect(springRes.error, isNull);
      expect(springRes.runs.map((d) => d.toUtc().toIso8601String()).toList(), [
        '2026-03-07T07:30:00.000Z',
        '2026-03-08T07:30:00.000Z',
        '2026-03-09T06:30:00.000Z',
      ]);

      final fallRes = previewCronNextRunsLocal(
        const CronJobView(
          job: 'ny-at-fallback',
          enabled: true,
          at: ['01:30'],
          timezone: 'America/New_York',
        ),
        DateTime.utc(2026, 11, 1, 4, 0),
        count: 3,
      );
      expect(fallRes.error, isNull);
      expect(fallRes.runs.map((d) => d.toUtc().toIso8601String()).toList(), [
        '2026-11-01T05:30:00.000Z',
        '2026-11-02T06:30:00.000Z',
        '2026-11-03T06:30:00.000Z',
      ]);
    });

    test('cron expression in Asia/Tokyo weekday morning matches Hub', () {
      final res = previewCronNextRunsLocal(
        const CronJobView(
          job: 'tokyo-cron',
          enabled: true,
          cron: '0 9 * * 1-5',
          timezone: 'Asia/Tokyo',
        ),
        DateTime.utc(2026, 11, 6, 0, 30),
        count: 3,
      );
      expect(res.error, isNull);
      expect(res.runs.map((d) => d.toUtc().toIso8601String()).toList(), [
        '2026-11-09T00:00:00.000Z',
        '2026-11-10T00:00:00.000Z',
        '2026-11-11T00:00:00.000Z',
      ]);
    });
  });

  group('CronJobDetailView timezone picker, preview toggle, and interval validation', () {
    testWidgets(
      'selects Europe/London from searchable IANA dropdown, toggles 任务时区/本机时间, and clears to device default',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final scroll = ScrollController();
        addTearDown(scroll.dispose);

        await tester.pumpWidget(
          _wrapForui(
            CronJobDetailView(
              job: const CronJobView(
                job: 'weekly-audit',
                enabled: true,
                at: ['08:30'],
                weekdays: [1],
              ),
              isCreating: false,
              isAdmin: true,
              isBusy: false,
              saveError: null,
              saveSuccessNonce: 0,
              roles: const [],
              projects: const [],
              scrollController: scroll,
              onBack: () {},
              onSave: (_, {renameFrom}) {},
              onRunNow: (_) {},
              onDelete: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Initially no job timezone -> preview header shows 本机时间.
        expect(find.textContaining('未来 5 次触发预览 · 本机时间'), findsOneWidget);

        // Open searchable IANA dropdown, search for London, and select Europe/London.
        await tester.ensureVisible(
          find.byKey(const Key('shell.cron.tzDropdown')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.cron.tzDropdown')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.cron.tzPopover')), findsOneWidget);

        await tester.enterText(
          find.byKey(const Key('shell.cron.tzSearchField')),
          'London',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.cron.tzOption.Europe/London')),
        );
        await tester.pumpAndSettle();

        // Preview header immediately reflects Europe/London in 任务时区 mode.
        expect(find.text('未来 5 次触发预览 · Europe/London'), findsOneWidget);
        expect(find.textContaining('08:30'), findsWidgets);

        // Switch segmented toggle to 本机时间.
        await tester.tap(find.byKey(const Key('shell.cron.previewMode.local')));
        await tester.pumpAndSettle();
        expect(find.textContaining('未来 5 次触发预览 · 本机时间'), findsOneWidget);

        // Switch back to 任务时区.
        await tester.tap(find.byKey(const Key('shell.cron.previewMode.job')));
        await tester.pumpAndSettle();
        expect(find.text('未来 5 次触发预览 · Europe/London'), findsOneWidget);

        // Clear timezone back to device default.
        await tester.tap(find.byKey(const Key('shell.cron.tzClear')));
        await tester.pumpAndSettle();
        expect(find.textContaining('未来 5 次触发预览 · 本机时间'), findsOneWidget);
      },
    );

    testWidgets(
      'shows immediate Chinese error for invalid timezone UTC+8 and blocks save submission',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final scroll = ScrollController();
        addTearDown(scroll.dispose);
        var saveCount = 0;

        await tester.pumpWidget(
          _wrapForui(
            CronJobDetailView(
              job: const CronJobView(
                job: 'daily-digest',
                enabled: true,
                at: ['09:00'],
              ),
              isCreating: false,
              isAdmin: true,
              isBusy: false,
              saveError: null,
              saveSuccessNonce: 0,
              roles: const [],
              projects: const [],
              scrollController: scroll,
              onBack: () {},
              onSave: (_, {renameFrom}) => saveCount++,
              onRunNow: (_) {},
              onDelete: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.ensureVisible(find.byKey(const Key('shell.cron.tzField')));
        await tester.enterText(
          find.byKey(const Key('shell.cron.tzField')),
          'UTC+8',
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.cron.tzError')), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.cron.nextRunsPreview')),
            matching: find.textContaining('无效的 IANA 时区：UTC+8'),
          ),
          findsOneWidget,
        );
        // Preview header must stay consistent with the error state and NOT show 本机时间.
        expect(find.text('未来 5 次触发预览 · 无效时区'), findsOneWidget);
        expect(find.textContaining('未来 5 次触发预览 · 本机时间'), findsNothing);
        expect(
          find.byKey(const Key('shell.cron.previewModeToggle')),
          findsNothing,
        );

        await tester.ensureVisible(
          find.byKey(const Key('shell.cron.saveButton')),
        );
        await tester.tap(find.byKey(const Key('shell.cron.saveButton')));
        await tester.pumpAndSettle();

        expect(saveCount, 0);
      },
    );

    testWidgets(
      'validates interval as digits-only positive integer with safe upper bound',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final scroll = ScrollController();
        addTearDown(scroll.dispose);
        var saveCount = 0;

        await tester.pumpWidget(
          _wrapForui(
            CronJobDetailView(
              job: const CronJobView(
                job: 'poll-job',
                enabled: true,
                everyMs: 60 * 60000,
              ),
              isCreating: false,
              isAdmin: true,
              isBusy: false,
              saveError: null,
              saveSuccessNonce: 0,
              roles: const [],
              projects: const [],
              scrollController: scroll,
              onBack: () {},
              onSave: (_, {renameFrom}) => saveCount++,
              onRunNow: (_) {},
              onDelete: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        final invalidCases = <(String, String)>[
          ('0', '间隔分钟数必须为正整数'),
          ('-10', '间隔分钟数必须为正整数'),
          ('+60', '间隔分钟数必须为正整数'),
          ('abc', '间隔分钟数必须为正整数'),
          ('5256001', '间隔分钟数不能超过'),
          ('99999999999999999999', '间隔分钟数不能超过'),
        ];

        for (final (invalid, expectedMsg) in invalidCases) {
          await tester.ensureVisible(
            find.byKey(const Key('shell.cron.intervalField')),
          );
          await tester.enterText(
            find.byKey(const Key('shell.cron.intervalField')),
            invalid,
          );
          await tester.pumpAndSettle();

          expect(
            find.byKey(const Key('shell.cron.intervalError')),
            findsOneWidget,
            reason: 'Expected inline interval error for "$invalid"',
          );
          expect(
            find.descendant(
              of: find.byKey(const Key('shell.cron.nextRunsPreview')),
              matching: find.textContaining(expectedMsg),
            ),
            findsOneWidget,
            reason: 'Expected preview card error for "$invalid"',
          );

          await tester.ensureVisible(
            find.byKey(const Key('shell.cron.saveButton')),
          );
          await tester.tap(find.byKey(const Key('shell.cron.saveButton')));
          await tester.pumpAndSettle();
          expect(saveCount, 0);
        }
      },
    );

    testWidgets(
      'dark mode: IanaTimezonePicker uses CompletionPopupSurface/Row with accessible selected contrast',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final scroll = ScrollController();
        addTearDown(scroll.dispose);

        await tester.pumpWidget(
          _wrapForui(
            CronJobDetailView(
              job: const CronJobView(
                job: 'dark-tz-check',
                enabled: true,
                at: ['09:00'],
                timezone: 'Europe/London',
              ),
              isCreating: false,
              isAdmin: true,
              isBusy: false,
              saveError: null,
              saveSuccessNonce: 0,
              roles: const [],
              projects: const [],
              scrollController: scroll,
              onBack: () {},
              onSave: (_, {renameFrom}) {},
              onRunNow: (_) {},
              onDelete: (_) {},
            ),
            dark: true,
          ),
        );
        await tester.pumpAndSettle();

        await tester.ensureVisible(
          find.byKey(const Key('shell.cron.tzDropdown')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.cron.tzDropdown')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.cron.tzPopover')), findsOneWidget);
        expect(find.byType(CompletionPopupSurface), findsOneWidget);

        await tester.enterText(
          find.byKey(const Key('shell.cron.tzSearchField')),
          'London',
        );
        await tester.pumpAndSettle();

        BoxDecoration rowDecoration(Key itemKey) {
          final containers = tester.widgetList<Container>(
            find.descendant(
              of: find.byKey(itemKey),
              matching: find.byType(Container),
            ),
          );
          return containers.first.decoration! as BoxDecoration;
        }

        final selectedDeco = rowDecoration(
          const Key('shell.cron.tzOption.Europe/London'),
        );
        final unselectedDeco = rowDecoration(
          const Key('shell.cron.tzOption.default'),
        );

        final tokens = AppVisualTokens.dark;
        final ratio = _contrastRatio(selectedDeco.color!, tokens.elevated);
        expect(
          ratio,
          greaterThanOrEqualTo(1.12),
          reason:
              'Dark-mode selected IANA row must stand out from elevated '
              '(got ${ratio.toStringAsFixed(3)})',
        );
        expect(
          selectedDeco.color,
          isNot(equals(tokens.active)),
          reason: 'Must not use raw dark tokens.active on elevated surface',
        );
        expect((selectedDeco.border! as Border).top.color, tokens.borderFocus);
        expect(unselectedDeco.color, Colors.transparent);
        expect(
          (unselectedDeco.border! as Border).top.color,
          Colors.transparent,
        );
      },
    );

    testWidgets(
      'preserves 30-day interval (43200 minutes) on load and save without clamping to 10080',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final scroll = ScrollController();
        addTearDown(scroll.dispose);
        CronJobView? savedDraft;
        const thirtyDaysMs = 43200 * 60000;

        await tester.pumpWidget(
          _wrapForui(
            CronJobDetailView(
              job: const CronJobView(
                job: 'monthly-cleanup',
                enabled: true,
                everyMs: thirtyDaysMs,
              ),
              isCreating: false,
              isAdmin: true,
              isBusy: false,
              saveError: null,
              saveSuccessNonce: 0,
              roles: [
                RoleView.fromJson(const {'name': 'ops'}),
              ],
              projects: const [],
              scrollController: scroll,
              onBack: () {},
              onSave: (draft, {renameFrom}) => savedDraft = draft,
              onRunNow: (_) {},
              onDelete: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('43200'), findsOneWidget);
        expect(find.text('10080'), findsNothing);

        await tester.ensureVisible(
          find.byKey(const Key('shell.cron.saveButton')),
        );
        await tester.tap(find.byKey(const Key('shell.cron.saveButton')));
        await tester.pumpAndSettle();

        expect(savedDraft, isNotNull);
        expect(savedDraft!.everyMs, thirtyDaysMs);
      },
    );

    testWidgets(
      'clamps timezone popover within 320px viewport without overflow and supports selecting Europe/London',
      (tester) async {
        tester.view.physicalSize = const Size(320, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final scroll = ScrollController();
        addTearDown(scroll.dispose);

        await tester.pumpWidget(
          _wrapForui(
            CronJobDetailView(
              job: const CronJobView(
                job: 'narrow-reflow-audit',
                enabled: true,
                at: ['08:30'],
                weekdays: [1],
              ),
              isCreating: false,
              isAdmin: true,
              isBusy: false,
              saveError: null,
              saveSuccessNonce: 0,
              roles: const [],
              projects: const [],
              scrollController: scroll,
              onBack: () {},
              onSave: (_, {renameFrom}) {},
              onRunNow: (_) {},
              onDelete: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await tester.ensureVisible(
          find.byKey(const Key('shell.cron.tzDropdown')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.cron.tzDropdown')));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final popoverFinder = find.byKey(const Key('shell.cron.tzPopover'));
        expect(popoverFinder, findsOneWidget);

        final popoverRect = tester.getRect(popoverFinder);
        expect(popoverRect.left, greaterThanOrEqualTo(0.0));
        expect(popoverRect.right, lessThanOrEqualTo(320.0));
        expect(popoverRect.width, lessThanOrEqualTo(296.0));

        await tester.enterText(
          find.byKey(const Key('shell.cron.tzSearchField')),
          'London',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.cron.tzOption.Europe/London')),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('未来 5 次触发预览 · Europe/London'), findsOneWidget);
      },
    );
  });
}
