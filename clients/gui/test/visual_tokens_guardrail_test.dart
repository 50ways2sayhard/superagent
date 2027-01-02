import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/core/widgets/run_timing_bar.dart';
import 'package:superagent_gui/core/widgets/status_indicators.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/integrations/mcp_stage.dart';
import 'package:superagent_gui/features/plans/ui/plan_steps_graph.dart';
import 'package:superagent_gui/features/tickets/ui/shared/ticket_list_tile.dart';

import 'support/dart_source_utils.dart';
import 'support/fake_transport.dart';

import 'package:superagent_ui/superagent_ui.dart';

final Directory _libDir = Directory('lib');

const List<String> _migratedFeatureFiles = [
  'lib/features/tickets/ui/board/board_stage.dart',
  'lib/features/tickets/ui/shared/ticket_list_tile.dart',
  'lib/features/tickets/ui/detail/task_diagnostics_tab.dart',
  'lib/features/plans/ui/dependency_plan_view.dart',
  'lib/features/plans/ui/plan_steps_graph.dart',
  'lib/features/plans/ui/plan_detail_view.dart',
  'lib/features/terminal/ui/terminal_tab.dart',
  'lib/features/shell/ui/settings/settings_stage.dart',
  'lib/features/conversation/ui/cards/control_proposal_card.dart',
  'lib/features/tickets/ui/detail/worker_stream_tab.dart',
  'lib/features/connect/ui/connect_view.dart',
  'lib/features/governance/ui/executors/executors_section.dart',
  'lib/core/widgets/dock_guardrails.dart',
  'lib/core/widgets/dock_toolbar.dart',
  'lib/core/widgets/error_callout.dart',
  'lib/core/widgets/markdown_message_body.dart',
  'lib/core/widgets/run_timing_bar.dart',
  'lib/core/widgets/structured_search_bar.dart',
  'lib/features/conversation/ui/conversation_minimap.dart',
  'lib/features/conversation/ui/main_session_progress.dart',
  'lib/features/governance/ui/executors/executor_editor_card.dart',
  'lib/features/governance/ui/projects/github_repo_picker_panel.dart',
  'lib/features/governance/ui/projects/project_editor_card.dart',
  'lib/features/governance/ui/roles/role_editor_card.dart',
  'lib/features/governance/ui/stages/main_session_stage.dart',
  'lib/features/insights/ui/decisions_stage.dart',
  'lib/features/insights/ui/memory_editor_dialog.dart',
  'lib/features/main_session/ui/router_history_card.dart',
  'lib/features/plans/ui/plan_conversation_tab.dart',
  'lib/features/plans/ui/plan_editor_dialog.dart',
  'lib/features/plans/ui/plan_metadata_strip.dart',
  'lib/features/shell/ui/center/center_stage_header.dart',
  'lib/features/shell/ui/sidebar/left_sidebar_pane.dart',
  'lib/features/tickets/ui/detail/ticket_execution_view.dart',
];

List<File> _dartFiles(Directory dir) {
  final out = <File>[];
  for (final entity in dir.listSync(recursive: true)) {
    if (entity is File && entity.path.endsWith('.dart')) {
      out.add(entity);
    }
  }
  out.sort((a, b) => a.path.compareTo(b.path));
  return out;
}

String _stripComments(String source) => stripDartComments(source);

int _lineNumberAt(String source, int offset) {
  var line = 1;
  for (var i = 0; i < offset && i < source.length; i++) {
    if (source.codeUnitAt(i) == 0x0A) line++;
  }
  return line;
}

double _relativeLuminance(Color c) {
  double linearize(double channel) {
    return channel <= 0.03928
        ? channel / 12.92
        : math.pow((channel + 0.055) / 1.055, 2.4).toDouble();
  }

  final r = linearize(c.r);
  final g = linearize(c.g);
  final b = linearize(c.b);
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

double _contrastRatio(Color fg, Color bg) {
  final l1 = _relativeLuminance(fg);
  final l2 = _relativeLuminance(bg);
  final lighter = math.max(l1, l2);
  final darker = math.min(l1, l2);
  return (lighter + 0.05) / (darker + 0.05);
}

void main() {
  group('Static design-system guardrails', () {
    test(
      '_stripComments handles nested block comments and interpolated strings',
      () {
        const sample = r'''
/* outer /* inner TextField() */ still comment TextField() */
final a = 'prefix ${foo('bar')} // kept';
final b = 'https://example.com'; // TextField()
final c = Colors.red;
''';
        final stripped = _stripComments(sample);
        expect(stripped, isNot(contains('TextField(')));
        expect(
          stripped,
          contains("final a = 'prefix \${foo('bar')} // kept';"),
        );
        expect(stripped, contains("final b = 'https://example.com';"));
        expect(stripped, contains('final c = Colors.red;'));
        expect(stripped.split('\n').length, equals(sample.split('\n').length));
      },
    );

    test('lib/ contains zero Material AlertDialog references', () {
      final alertDialogRe = RegExp(r'\bAlertDialog\b');
      final violations = <String>[];
      for (final file in _dartFiles(_libDir)) {
        final code = _stripComments(file.readAsStringSync());
        if (alertDialogRe.hasMatch(code)) {
          violations.add(file.path);
        }
      }
      expect(
        violations,
        isEmpty,
        reason: 'Use showConfirmActionDialog (or Forui showFDialog) instead of Material AlertDialog.',
      );
    });

    test('lib/ contains zero raw Material TextField( calls', () {
      final rawTextFieldRe = RegExp(r'(?<![A-Za-z0-9_])TextField\s*\(');
      final violations = <String>[];
      for (final file in _dartFiles(_libDir)) {
        final code = _stripComments(file.readAsStringSync());
        for (final match in rawTextFieldRe.allMatches(code)) {
          violations.add('${file.path}:${_lineNumberAt(code, match.start)}');
        }
      }
      expect(
        violations,
        isEmpty,
        reason: 'Use Forui FTextField instead of raw Material TextField(.',
      );
    });

    test('migrated views contain zero _BoardPalette, hardcoded hex colors, raw Material colors, or inline alpha overrides', () {
      final hexColorRe = RegExp(r'\bColor\(\s*0x[0-9a-fA-F]+\s*\)');
      final rawColorsRe = RegExp(r'\bColors\.(?!transparent\b)[a-zA-Z]\w*');
      final inlineAlphaRe = RegExp(
        r'\.withValues\(\s*alpha\s*:',
        multiLine: true,
      );
      final boardPaletteRe = RegExp(r'\b_BoardPalette\b');
      final violations = <String>[];

      for (final relPath in _migratedFeatureFiles) {
        final file = File(relPath);
        expect(file.existsSync(), isTrue, reason: 'Missing file $relPath');
        final code = _stripComments(file.readAsStringSync());
        for (final match in boardPaletteRe.allMatches(code)) {
          violations.add(
            '$relPath:${_lineNumberAt(code, match.start)} uses _BoardPalette',
          );
        }
        for (final match in hexColorRe.allMatches(code)) {
          violations.add(
            '$relPath:${_lineNumberAt(code, match.start)} hardcodes Color(0x...)',
          );
        }
        for (final match in rawColorsRe.allMatches(code)) {
          violations.add(
            '$relPath:${_lineNumberAt(code, match.start)} uses raw Colors.*',
          );
        }
        for (final match in inlineAlphaRe.allMatches(code)) {
          violations.add(
            '$relPath:${_lineNumberAt(code, match.start)} uses inline .withValues(alpha:)',
          );
        }
      }

      expect(
        violations,
        isEmpty,
        reason: 'Migrated views must read semantic surfaces/borders/status tones from AppVisualTokens.',
      );
    });
  });

  group('AppVisualTokens', () {
    test('copyWith and lerp handle all extended semantic tokens', () {
      const a = AppVisualTokens.light;
      const b = AppVisualTokens.dark;

      final overridden = a.copyWith(
        cardHover: b.cardHover,
        hoverSubtle: b.hoverSubtle,
        panelSubtle: b.panelSubtle,
        elevatedSubtle: b.elevatedSubtle,
        selectionHighlight: b.selectionHighlight,
        subtleTint: b.subtleTint,
        searchHitSurface: b.searchHitSurface,
        diffActiveOverlay: b.diffActiveOverlay,
        scrim: b.scrim,
        focusRingSubtle: b.focusRingSubtle,
        actionBgHover: b.actionBgHover,
        linkHover: b.linkHover,
        statusInfo: b.statusInfo,
        statusInfoSurface: b.statusInfoSurface,
        statusInfoBorder: b.statusInfoBorder,
        statusSuccessSurface: b.statusSuccessSurface,
        statusSuccessBorder: b.statusSuccessBorder,
        statusWarningSurface: b.statusWarningSurface,
        statusWarningBorder: b.statusWarningBorder,
        dangerBorder: b.dangerBorder,
        dangerBadgeBg: b.dangerBadgeBg,
        dangerBadgeFg: b.dangerBadgeFg,
        alertSurface: b.alertSurface,
        alertSurfaceHover: b.alertSurfaceHover,
        alertBorder: b.alertBorder,
        alertBorderHover: b.alertBorderHover,
        alertDivider: b.alertDivider,
        diffAddedSurface: b.diffAddedSurface,
        diffAddedMarker: b.diffAddedMarker,
        diffRemovedSurface: b.diffRemovedSurface,
        diffRemovedMarker: b.diffRemovedMarker,
        streamThinking: b.streamThinking,
        streamThinkingSurface: b.streamThinkingSurface,
        streamNeutralSurface: b.streamNeutralSurface,
        timingGeneration: b.timingGeneration,
        timingReadSearch: b.timingReadSearch,
        timingCommand: b.timingCommand,
        timingTool: b.timingTool,
        segmentShadow: b.segmentShadow,
      );
      expect(overridden.cardHover, b.cardHover);
      expect(overridden.hoverSubtle, b.hoverSubtle);
      expect(overridden.panelSubtle, b.panelSubtle);
      expect(overridden.elevatedSubtle, b.elevatedSubtle);
      expect(overridden.selectionHighlight, b.selectionHighlight);
      expect(overridden.subtleTint, b.subtleTint);
      expect(overridden.searchHitSurface, b.searchHitSurface);
      expect(overridden.diffActiveOverlay, b.diffActiveOverlay);
      expect(overridden.scrim, b.scrim);
      expect(overridden.focusRingSubtle, b.focusRingSubtle);
      expect(overridden.actionBgHover, b.actionBgHover);
      expect(overridden.linkHover, b.linkHover);
      expect(overridden.statusInfo, b.statusInfo);
      expect(overridden.statusInfoSurface, b.statusInfoSurface);
      expect(overridden.statusInfoBorder, b.statusInfoBorder);
      expect(overridden.statusSuccessSurface, b.statusSuccessSurface);
      expect(overridden.statusSuccessBorder, b.statusSuccessBorder);
      expect(overridden.statusWarningSurface, b.statusWarningSurface);
      expect(overridden.statusWarningBorder, b.statusWarningBorder);
      expect(overridden.dangerBorder, b.dangerBorder);
      expect(overridden.dangerBadgeBg, b.dangerBadgeBg);
      expect(overridden.dangerBadgeFg, b.dangerBadgeFg);
      expect(overridden.alertSurface, b.alertSurface);
      expect(overridden.alertSurfaceHover, b.alertSurfaceHover);
      expect(overridden.alertBorder, b.alertBorder);
      expect(overridden.alertBorderHover, b.alertBorderHover);
      expect(overridden.alertDivider, b.alertDivider);
      expect(overridden.diffAddedSurface, b.diffAddedSurface);
      expect(overridden.diffAddedMarker, b.diffAddedMarker);
      expect(overridden.diffRemovedSurface, b.diffRemovedSurface);
      expect(overridden.diffRemovedMarker, b.diffRemovedMarker);
      expect(overridden.streamThinking, b.streamThinking);
      expect(overridden.streamThinkingSurface, b.streamThinkingSurface);
      expect(overridden.streamNeutralSurface, b.streamNeutralSurface);
      expect(overridden.timingGeneration, b.timingGeneration);
      expect(overridden.timingReadSearch, b.timingReadSearch);
      expect(overridden.timingCommand, b.timingCommand);
      expect(overridden.timingTool, b.timingTool);
      expect(overridden.segmentShadow, b.segmentShadow);

      final mid = a.lerp(b, 0.5);
      expect(mid.hoverSubtle, Color.lerp(a.hoverSubtle, b.hoverSubtle, 0.5));
      expect(mid.panelSubtle, Color.lerp(a.panelSubtle, b.panelSubtle, 0.5));
      expect(
        mid.elevatedSubtle,
        Color.lerp(a.elevatedSubtle, b.elevatedSubtle, 0.5),
      );
      expect(
        mid.selectionHighlight,
        Color.lerp(a.selectionHighlight, b.selectionHighlight, 0.5),
      );
      expect(mid.subtleTint, Color.lerp(a.subtleTint, b.subtleTint, 0.5));
      expect(
        mid.searchHitSurface,
        Color.lerp(a.searchHitSurface, b.searchHitSurface, 0.5),
      );
      expect(
        mid.diffActiveOverlay,
        Color.lerp(a.diffActiveOverlay, b.diffActiveOverlay, 0.5),
      );
      expect(mid.scrim, Color.lerp(a.scrim, b.scrim, 0.5));
      expect(
        mid.focusRingSubtle,
        Color.lerp(a.focusRingSubtle, b.focusRingSubtle, 0.5),
      );
      expect(mid.dangerBorder, Color.lerp(a.dangerBorder, b.dangerBorder, 0.5));
      expect(mid.segmentShadow, b.segmentShadow);
      expect(mid.linkHover, Color.lerp(a.linkHover, b.linkHover, 0.5));
      expect(mid.statusInfo, Color.lerp(a.statusInfo, b.statusInfo, 0.5));
      expect(
        mid.dangerBadgeBg,
        Color.lerp(a.dangerBadgeBg, b.dangerBadgeBg, 0.5),
      );
      expect(
        mid.dangerBadgeFg,
        Color.lerp(a.dangerBadgeFg, b.dangerBadgeFg, 0.5),
      );
      expect(
        mid.statusInfoBorder,
        Color.lerp(a.statusInfoBorder, b.statusInfoBorder, 0.5),
      );
      expect(mid.alertSurface, Color.lerp(a.alertSurface, b.alertSurface, 0.5));
      expect(
        mid.diffAddedSurface,
        Color.lerp(a.diffAddedSurface, b.diffAddedSurface, 0.5),
      );
      expect(
        mid.diffRemovedMarker,
        Color.lerp(a.diffRemovedMarker, b.diffRemovedMarker, 0.5),
      );
      expect(
        mid.streamThinking,
        Color.lerp(a.streamThinking, b.streamThinking, 0.5),
      );
      expect(
        mid.streamThinkingSurface,
        Color.lerp(a.streamThinkingSurface, b.streamThinkingSurface, 0.5),
      );
      expect(
        mid.timingGeneration,
        Color.lerp(a.timingGeneration, b.timingGeneration, 0.5),
      );
      expect(
        mid.timingReadSearch,
        Color.lerp(a.timingReadSearch, b.timingReadSearch, 0.5),
      );
      expect(
        mid.timingCommand,
        Color.lerp(a.timingCommand, b.timingCommand, 0.5),
      );
      expect(mid.timingTool, Color.lerp(a.timingTool, b.timingTool, 0.5));

      final end = a.lerp(b, 1.0);
      expect(end.hoverSubtle, b.hoverSubtle);
      expect(end.panelSubtle, b.panelSubtle);
      expect(end.elevatedSubtle, b.elevatedSubtle);
      expect(end.selectionHighlight, b.selectionHighlight);
      expect(end.subtleTint, b.subtleTint);
      expect(end.searchHitSurface, b.searchHitSurface);
      expect(end.diffActiveOverlay, b.diffActiveOverlay);
      expect(end.scrim, b.scrim);
      expect(end.focusRingSubtle, b.focusRingSubtle);
      expect(end.dangerBorder, b.dangerBorder);
      expect(end.segmentShadow, b.segmentShadow);
      expect(end.linkHover, b.linkHover);
      expect(end.alertSurfaceHover, b.alertSurfaceHover);
      expect(end.alertBorderHover, b.alertBorderHover);
      expect(end.streamNeutralSurface, b.streamNeutralSurface);
      expect(end.timingGeneration, b.timingGeneration);
      expect(end.timingReadSearch, b.timingReadSearch);
      expect(end.timingCommand, b.timingCommand);
      expect(end.timingTool, b.timingTool);
    });

    test('light and dark semantic foreground/surface pairs meet WCAG AA (>= 4.5:1)', () {
      for (final entry in const {
        'light': AppVisualTokens.light,
        'dark': AppVisualTokens.dark,
      }.entries) {
        final mode = entry.key;
        final t = entry.value;

        final pairs = <(String, Color, Color)>[
          ('textPrimary on panel', t.textPrimary, t.panel),
          ('textPrimary on elevated', t.textPrimary, t.elevated),
          ('textPrimary on cardHover', t.textPrimary, t.cardHover),
          ('textPrimary on hoverSubtle', t.textPrimary, t.hoverSubtle),
          ('textPrimary on alertSurface', t.textPrimary, t.alertSurface),
          ('textSecondary on panel', t.textSecondary, t.panel),
          ('textSecondary on elevated', t.textSecondary, t.elevated),
          ('textSecondary on hoverSubtle', t.textSecondary, t.hoverSubtle),
          ('textSecondary on alertSurface', t.textSecondary, t.alertSurface),
          ('textTertiary on panel', t.textTertiary, t.panel),
          ('textTertiary on elevated', t.textTertiary, t.elevated),
          ('textTertiary on cardHover', t.textTertiary, t.cardHover),
          ('textTertiary on hoverSubtle', t.textTertiary, t.hoverSubtle),
          ('textTertiary on alertSurface', t.textTertiary, t.alertSurface),
          ('statusInfo on panel', t.statusInfo, t.panel),
          ('statusInfo on elevated', t.statusInfo, t.elevated),
          (
            'statusInfo on statusInfoSurface',
            t.statusInfo,
            t.statusInfoSurface,
          ),
          ('statusWarning on panel', t.statusWarning, t.panel),
          ('statusWarning on elevated', t.statusWarning, t.elevated),
          (
            'statusWarning on statusWarningSurface',
            t.statusWarning,
            t.statusWarningSurface,
          ),
          ('dangerText on panel', t.dangerText, t.panel),
          ('dangerText on elevated', t.dangerText, t.elevated),
          ('dangerText on dangerSurface', t.dangerText, t.dangerSurface),
          ('dangerBadgeFg on dangerBadgeBg', t.dangerBadgeFg, t.dangerBadgeBg),
          ('link on statusInfoSurface', t.link, t.statusInfoSurface),
          ('dangerText on alertSurface', t.dangerText, t.alertSurface),
          (
            'diffAddedMarker on diffAddedSurface',
            t.diffAddedMarker,
            t.diffAddedSurface,
          ),
          (
            'diffRemovedMarker on diffRemovedSurface',
            t.diffRemovedMarker,
            t.diffRemovedSurface,
          ),
          ('streamThinking on card', t.streamThinking, t.card),
          (
            'streamThinking on streamThinkingSurface',
            t.streamThinking,
            t.streamThinkingSurface,
          ),
          ('actionFg on actionBg', t.actionFg, t.actionBg),
          ('actionFg on actionBgHover', t.actionFg, t.actionBgHover),
          ('linkHover on canvas', t.linkHover, t.canvas),
          ('linkHover on panel', t.linkHover, t.panel),
          ('linkHover on elevated', t.linkHover, t.elevated),
          ('linkHover on card', t.linkHover, t.card),
          (
            'statusLive on statusSuccessSurface',
            t.statusLive,
            t.statusSuccessSurface,
          ),
        ];

        for (final (label, fg, bg) in pairs) {
          final ratio = _contrastRatio(fg, bg);
          expect(
            ratio,
            greaterThanOrEqualTo(4.5),
            reason:
                '[$mode] $label contrast ${ratio.toStringAsFixed(2)}:1 < 4.5:1',
          );
        }

        final indicatorPairs = <(String, Color, Color)>[
          ('timingGeneration on canvas', t.timingGeneration, t.canvas),
          ('timingGeneration on card', t.timingGeneration, t.card),
          ('timingGeneration on elevated', t.timingGeneration, t.elevated),
          ('timingReadSearch on canvas', t.timingReadSearch, t.canvas),
          ('timingReadSearch on card', t.timingReadSearch, t.card),
          ('timingReadSearch on elevated', t.timingReadSearch, t.elevated),
          ('timingCommand on canvas', t.timingCommand, t.canvas),
          ('timingCommand on card', t.timingCommand, t.card),
          ('timingCommand on elevated', t.timingCommand, t.elevated),
          ('timingTool on canvas', t.timingTool, t.canvas),
          ('timingTool on card', t.timingTool, t.card),
          ('timingTool on elevated', t.timingTool, t.elevated),
        ];

        for (final (label, fg, bg) in indicatorPairs) {
          final ratio = _contrastRatio(fg, bg);
          expect(
            ratio,
            greaterThanOrEqualTo(3.0),
            reason:
                '[$mode] $label contrast ${ratio.toStringAsFixed(2)}:1 < 3.0:1',
          );
        }
      }
    });
  });

  group('Shared status and timing primitives', () {
    test(
      'ticketStatusVisual uses tokens.statusLive for TicketPhase.working',
      () {
        final ticket = TicketSummary.fromJson({
          'id': 'T-live-1',
          'title': 'Active task',
          'phase': 'working',
          'createdAt': 1700000000000,
          'updatedAt': 1700000000000,
        });

        for (final tokens in const [
          AppVisualTokens.light,
          AppVisualTokens.dark,
        ]) {
          final visual = ticketStatusVisual(ticket, tokens: tokens);
          expect(visual.dotColor, tokens.statusLive);
          expect(visual.isWorking, isTrue);
        }
      },
    );

    testWidgets(
      'PlanStepsGraph renders StatusDot primitives with distinct shapes per TicketPhase',
      (tester) async {
        final steps = [
          PlanStepView.fromJson({
            'stepKey': 's1',
            'title': 'Implement feature',
            'order': 0,
            'ticketPhase': 'working',
            'ticketId': 'T-1',
          }),
          PlanStepView.fromJson({
            'stepKey': 's2',
            'title': 'Approve design',
            'order': 1,
            'ticketPhase': 'person/decision',
            'ticketId': 'T-2',
          }),
          PlanStepView.fromJson({
            'stepKey': 's3',
            'title': 'Queued step',
            'order': 2,
            'ticketPhase': 'working/queued',
            'ticketId': 'T-3',
          }),
          PlanStepView.fromJson({
            'stepKey': 's4',
            'title': 'Idle step',
            'order': 3,
            'ticketPhase': 'idle',
            'ticketId': 'T-4',
          }),
        ];

        for (final entry
            in <(String, ThemeData, AppThemeData, AppVisualTokens)>[
              (
                'light',
                ThemeData.light().copyWith(
                  extensions: const [AppVisualTokens.light],
                ),
                systemCjkLightDesktopTheme,
                AppVisualTokens.light,
              ),
              (
                'dark',
                ThemeData.dark().copyWith(
                  extensions: const [AppVisualTokens.dark],
                ),
                systemCjkDarkDesktopTheme,
                AppVisualTokens.dark,
              ),
            ]) {
          final (_, matTheme, fTheme, tokens) = entry;
          await tester.pumpWidget(
            MaterialApp(
              theme: matTheme,
              home: AppTheme(
                data: fTheme,
                child: Scaffold(body: PlanStepsGraphView(steps: steps)),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final statusDots = tester
              .widgetList<StatusDot>(find.byType(StatusDot))
              .toList();
          expect(
            statusDots.map((d) => (d.tone, d.shape)).toSet(),
            containsAll([
              (StatusTone.live, StatusDotShape.circle),
              (StatusTone.attention, StatusDotShape.diamond),
              (StatusTone.warning, StatusDotShape.roundedSquare),
              (StatusTone.muted, StatusDotShape.ring),
            ]),
            reason: 'Expected PlanStepsGraph nodes to render StatusDot with distinct shapes per TicketPhase',
          );

          final livePainters = tester
              .widgetList<CustomPaint>(
                find.descendant(
                  of: find.byType(StatusDot),
                  matching: find.byType(CustomPaint),
                ),
              )
              .map((cp) => cp.painter)
              .whereType<StatusDotPainter>()
              .where(
                (p) =>
                    p.shape == StatusDotShape.circle &&
                    p.color == tokens.statusLive,
              );
          expect(
            livePainters,
            isNotEmpty,
            reason: 'Expected working step StatusDot to use tokens.statusLive',
          );
        }
      },
    );

    testWidgets(
      'RunTimingBar renders all four categories with AppVisualTokens timing colors',
      (tester) async {
        const timing = RunTimingBreakdown(
          totalMs: 10000,
          generationMs: 4000,
          readSearchMs: 2500,
          commandMs: 2000,
          toolMs: 1500,
        );

        for (final entry in <(ThemeData, AppThemeData, AppVisualTokens)>[
          (
            ThemeData.light().copyWith(
              extensions: const [AppVisualTokens.light],
            ),
            systemCjkLightDesktopTheme,
            AppVisualTokens.light,
          ),
          (
            ThemeData.dark().copyWith(extensions: const [AppVisualTokens.dark]),
            systemCjkDarkDesktopTheme,
            AppVisualTokens.dark,
          ),
        ]) {
          final (matTheme, fTheme, tokens) = entry;
          await tester.pumpWidget(
            MaterialApp(
              theme: matTheme,
              home: AppTheme(
                data: fTheme,
                child: const Scaffold(body: RunTimingBar(timing: timing)),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.textContaining('生成'), findsOneWidget);
          expect(find.textContaining('读搜'), findsOneWidget);
          expect(find.textContaining('命令'), findsOneWidget);
          expect(find.textContaining('工具'), findsOneWidget);

          final barColors = tester
              .widgetList<Container>(find.byType(Container))
              .map((c) => c.color)
              .whereType<Color>()
              .toSet();
          expect(
            barColors,
            containsAll([
              tokens.timingGeneration,
              tokens.timingReadSearch,
              tokens.timingCommand,
              tokens.timingTool,
            ]),
          );
        }
      },
    );
  });

  group('Unified Forui confirmation dialogs', () {
    testWidgets(
      'showConfirmActionDialog uses FDialog and honors optional confirmButtonKey',
      (tester) async {
        bool? customResult;
        bool? defaultResult;

        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkDarkDesktopTheme,
              child: Scaffold(
                body: Builder(
                  builder: (ctx) => Column(
                    children: [
                      SaButton.custom(
                        key: const Key('open.custom'),
                        onPressed: () async {
                          customResult = await showConfirmActionDialog(
                            ctx,
                            title: '删除测试项',
                            description: '确认删除？',
                            confirmLabel: '删除',
                            destructive: true,
                            confirmButtonKey: const Key('shell.custom.confirm'),
                          );
                        },
                        child: const Text('Open Custom'),
                      ),
                      SaButton.custom(
                        key: const Key('open.default'),
                        onPressed: () async {
                          defaultResult = await showConfirmActionDialog(
                            ctx,
                            title: '默认确认',
                            description: '确认操作？',
                            confirmLabel: '继续',
                          );
                        },
                        child: const Text('Open Default'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const Key('open.custom')));
        await tester.pumpAndSettle();

        expect(find.byType(SaDialog), findsOneWidget);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        expect(find.byKey(const Key('shell.custom.confirm')), findsOneWidget);

        await tester.tap(find.byKey(const Key('shell.custom.confirm')));
        await tester.pumpAndSettle();
        expect(customResult, isTrue);

        await tester.tap(find.byKey(const Key('open.default')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.confirmDialog.confirm')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(defaultResult, isFalse);
      },
    );

    testWidgets(
      'McpStage delete confirmation opens Forui FDialog and preserves shell.mcps.delete.confirm.<id>',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport();
        fake.currentIntegrations = [
          IntegrationView(
            id: 'fs-mcp',
            kind: 'mcp',
            name: 'Filesystem MCP',
            enabled: true,
            settings: const {
              'transport': 'stdio',
              'command': 'npx',
              'args': ['-y', '@modelcontextprotocol/server-filesystem'],
            },
            status: IntegrationRuntimeStatusView.fromJson({
              'state': 'connected',
              'toolCount': 4,
            }),
          ),
        ];

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final scrollController = ScrollController();

        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          scrollController.dispose();
          await govBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(
              extensions: const [AppVisualTokens.dark],
            ),
            home: AppTheme(
              data: systemCjkDarkDesktopTheme,
              child: ActionToastHost(
                child: MultiBlocProvider(
                  providers: [
                    BlocProvider.value(value: connBloc),
                    BlocProvider.value(value: govBloc),
                  ],
                  child: Scaffold(
                    body: BlocBuilder<ConnectionBloc, HubConnectionState>(
                      builder: (ctx, conn) =>
                          BlocBuilder<GovernanceBloc, GovernanceState>(
                            builder: (ctx, gov) => McpStage(
                              conn: conn,
                              gov: gov,
                              scrollController: scrollController,
                            ),
                          ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.mcps.row.fs-mcp')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.mcps.detail.moreMenu')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.mcps.detail.delete')));
        await tester.pumpAndSettle();

        expect(find.byType(SaDialog), findsOneWidget);
        expect(find.byType(AlertDialog), findsNothing);
        expect(
          find.byKey(const Key('shell.mcps.delete.confirm.fs-mcp')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('shell.mcps.delete.confirm.fs-mcp')),
        );
        await tester.pumpAndSettle();

        expect(fake.calls, contains('integrations/delete:fs-mcp'));
      },
    );
  });
}
