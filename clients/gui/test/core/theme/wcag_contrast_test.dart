import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_material_theme.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/person_source_avatar.dart';
import 'package:superagent_gui/core/widgets/role_avatar.dart';
import 'package:superagent_gui/core/widgets/status_indicators.dart';
import 'package:superagent_gui/features/conversation/ui/conversation_minimap.dart';
import 'package:superagent_gui/features/conversation/ui/lazy_conversation_list.dart';
import 'package:superagent_gui/features/file_browser/ui/code_syntax_highlighter.dart';

/// WCAG 2.2 relative luminance (https://www.w3.org/TR/WCAG22/#dfn-relative-luminance).
double _relativeLuminance(Color color) {
  double linearize(double channel) {
    return channel <= 0.04045
        ? channel / 12.92
        : math.pow((channel + 0.055) / 1.055, 2.4).toDouble();
  }

  final r = linearize(color.r);
  final g = linearize(color.g);
  final b = linearize(color.b);
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

/// Composites [foreground] over opaque [background] and computes WCAG 2.2
/// contrast ratio (https://www.w3.org/TR/WCAG22/#dfn-contrast-ratio).
double _contrastRatio(Color foreground, Color background) {
  final effectiveFg = foreground.a < 1.0
      ? Color.alphaBlend(foreground, background)
      : foreground;
  final l1 = _relativeLuminance(effectiveFg);
  final l2 = _relativeLuminance(background);
  final lighter = math.max(l1, l2);
  final darker = math.min(l1, l2);
  return (lighter + 0.05) / (darker + 0.05);
}

void main() {
  const modes =
      <({String name, Brightness brightness, AppVisualTokens tokens})>[
        (
          name: 'light',
          brightness: Brightness.light,
          tokens: AppVisualTokens.light,
        ),
        (
          name: 'dark',
          brightness: Brightness.dark,
          tokens: AppVisualTokens.dark,
        ),
      ];

  group('WCAG 2.2 AA contrast — AppVisualTokens', () {
    test('borderFocus meets >= 3.0:1 non-text contrast on all surfaces (including minimap dots)', () {
      for (final mode in modes) {
        final t = mode.tokens;
        final surfaces = <(String, Color)>[
          ('canvas', t.canvas),
          ('panel', t.panel),
          ('card', t.card),
          ('softCard', t.softCard),
          ('elevated', t.elevated),
          ('active', t.active),
        ];
        for (final (surfaceName, surface) in surfaces) {
          final ratio = _contrastRatio(t.borderFocus, surface);
          expect(
            ratio,
            greaterThanOrEqualTo(3.0),
            reason:
                '[${mode.name}] borderFocus on $surfaceName: '
                '${ratio.toStringAsFixed(2)}:1 < 3.0:1',
          );
        }
      }
    });

    test('buildAppMaterialTheme sets an explicit focusColor meeting >= 3.0:1 non-text contrast in light and dark themes', () {
      final themes =
          <({String name, AppThemeData theme, AppVisualTokens tokens})>[
            (
              name: 'light',
              theme: systemCjkLightDesktopTheme,
              tokens: AppVisualTokens.light,
            ),
            (
              name: 'dark',
              theme: systemCjkDarkDesktopTheme,
              tokens: AppVisualTokens.dark,
            ),
          ];

      for (final entry in themes) {
        final materialTheme = buildAppMaterialTheme(entry.theme);
        final focusColor = materialTheme.focusColor;
        expect(
          focusColor,
          equals(entry.tokens.borderFocus),
          reason:
              '[${entry.name}] buildAppMaterialTheme must explicitly set '
              'focusColor to AppVisualTokens.borderFocus instead of falling '
              'back to Flutter\'s 12% opacity default.',
        );
        final surfaces = <(String, Color)>[
          ('canvas', entry.tokens.canvas),
          ('panel', entry.tokens.panel),
          ('card', entry.tokens.card),
          ('softCard', entry.tokens.softCard),
          ('elevated', entry.tokens.elevated),
          ('active', entry.tokens.active),
        ];
        for (final (surfaceName, surface) in surfaces) {
          final ratio = _contrastRatio(focusColor, surface);
          expect(
            ratio,
            greaterThanOrEqualTo(3.0),
            reason:
                '[${entry.name}] buildAppMaterialTheme.focusColor on '
                '$surfaceName: ${ratio.toStringAsFixed(2)}:1 < 3.0:1',
          );
        }
      }
    });

    test('scrollIndicator tokens, minimap tick states, and scrollbar thumb states meet >= 3.0:1 contrast against canvas', () {
      for (final mode in modes) {
        final t = mode.tokens;
        final surfaces = <(String, Color)>[
          ('canvas', t.canvas),
          ('panel', t.panel),
          ('card', t.card),
          ('softCard', t.softCard),
          ('elevated', t.elevated),
        ];

        // Tokens must be fully opaque so contrast is deterministic.
        expect(t.scrollIndicatorIdle.a, 1.0);
        expect(t.scrollIndicatorActive.a, 1.0);

        final indicators = <(String, Color)>[
          ('scrollIndicatorIdle', t.scrollIndicatorIdle),
          ('scrollIndicatorActive', t.scrollIndicatorActive),
          (
            'minimap.inactive',
            ConversationMinimap.tickColorFor(
              t,
              active: false,
              hovered: false,
              focused: false,
            ),
          ),
          (
            'minimap.active',
            ConversationMinimap.tickColorFor(
              t,
              active: true,
              hovered: false,
              focused: false,
            ),
          ),
          (
            'minimap.hovered',
            ConversationMinimap.tickColorFor(
              t,
              active: false,
              hovered: true,
              focused: false,
            ),
          ),
          (
            'minimap.focused',
            ConversationMinimap.tickColorFor(
              t,
              active: false,
              hovered: false,
              focused: true,
            ),
          ),
          ('scrollbar.idle', virtualScrollbarThumbColorFor(t, active: false)),
          (
            'scrollbar.hoveredOrDragging',
            virtualScrollbarThumbColorFor(t, active: true),
          ),
        ];

        for (final (name, color) in indicators) {
          for (final (surfaceName, surface) in surfaces) {
            final ratio = _contrastRatio(color, surface);
            expect(
              ratio,
              greaterThanOrEqualTo(3.0),
              reason:
                  '[${mode.name}] $name on $surfaceName: '
                  '${ratio.toStringAsFixed(2)}:1 < 3.0:1',
            );
          }
        }
      }
    });

    test('dangerBadgeFg on dangerBadgeBg and qualifier pairs meet >= 4.5:1 contrast', () {
      for (final mode in modes) {
        final t = mode.tokens;
        final pairs = <(String, Color, Color)>[
          ('dangerBadgeFg on dangerBadgeBg', t.dangerBadgeFg, t.dangerBadgeBg),
          ('link on statusInfoSurface', t.link, t.statusInfoSurface),
          ('dangerText on dangerSurface', t.dangerText, t.dangerSurface),
        ];
        for (final (label, fg, bg) in pairs) {
          final ratio = _contrastRatio(fg, bg);
          expect(
            ratio,
            greaterThanOrEqualTo(4.5),
            reason:
                '[${mode.name}] $label: '
                '${ratio.toStringAsFixed(2)}:1 < 4.5:1',
          );
        }
      }
    });

    test(
      'text and status tokens meet >= 4.5:1 contrast on primary surfaces',
      () {
        for (final mode in modes) {
          final t = mode.tokens;
          final surfaces = <(String, Color)>[
            ('canvas', t.canvas),
            ('card', t.card),
            ('elevated', t.elevated),
          ];
          final foregrounds = <(String, Color)>[
            ('textPrimary', t.textPrimary),
            ('textSecondary', t.textSecondary),
            ('textTertiary', t.textTertiary),
            ('statusSuccess', t.statusSuccess),
            ('statusLive', t.statusLive),
            ('statusWarning', t.statusWarning),
            ('statusInfo', t.statusInfo),
            ('dangerText', t.dangerText),
          ];
          for (final (fgName, fg) in foregrounds) {
            for (final (surfaceName, surface) in surfaces) {
              final ratio = _contrastRatio(fg, surface);
              expect(
                ratio,
                greaterThanOrEqualTo(4.5),
                reason:
                    '[${mode.name}] $fgName on $surfaceName: '
                    '${ratio.toStringAsFixed(2)}:1 < 4.5:1',
              );
            }
          }
        }
      },
    );
    test('systemCjk desktop theme destructive aligns with dangerText and meets >= 4.5:1 contrast', () {
      final themes =
          <({String name, AppThemeData theme, AppVisualTokens tokens})>[
            (
              name: 'light',
              theme: systemCjkLightDesktopTheme,
              tokens: AppVisualTokens.light,
            ),
            (
              name: 'dark',
              theme: systemCjkDarkDesktopTheme,
              tokens: AppVisualTokens.dark,
            ),
          ];

      for (final entry in themes) {
        final colors = entry.theme.colors;
        final t = entry.tokens;

        expect(
          colors.destructive,
          t.dangerText,
          reason:
              '[${entry.name}] theme.colors.destructive must match '
              'AppVisualTokens.${entry.name}.dangerText',
        );

        final surfaces = <(String, Color)>[
          ('canvas', t.canvas),
          ('card', t.card),
          ('panel', t.panel),
          ('userBubble', t.userBubble),
          ('softCard', t.softCard),
          ('hover', t.hover),
          ('active', t.active),
          (
            'dangerSurface on canvas',
            Color.alphaBlend(t.dangerSurface, t.canvas),
          ),
          (
            'dangerSurface on softCard',
            Color.alphaBlend(t.dangerSurface, t.softCard),
          ),
        ];

        for (final (surfaceName, surface) in surfaces) {
          final ratio = _contrastRatio(colors.destructive, surface);
          expect(
            ratio,
            greaterThanOrEqualTo(4.5),
            reason:
                '[${entry.name}] theme.colors.destructive on $surfaceName: '
                '${ratio.toStringAsFixed(2)}:1 < 4.5:1',
          );
        }

        final fgRatio = _contrastRatio(
          colors.destructiveForeground,
          colors.destructive,
        );
        expect(
          fgRatio,
          greaterThanOrEqualTo(4.5),
          reason:
              '[${entry.name}] theme.colors.destructiveForeground on '
              'theme.colors.destructive: '
              '${fgRatio.toStringAsFixed(2)}:1 < 4.5:1',
        );
      }
    });
  });

  group('WCAG 2.2 AA contrast — statusToneColors & StatusBadge', () {
    test('every StatusTone meets >= 4.5:1 text and >= 3.0:1 icon contrast on 14% pill tints', () {
      for (final mode in modes) {
        final t = mode.tokens;
        final surfaces = <(String, Color)>[
          ('canvas', t.canvas),
          ('card', t.card),
          ('elevated', t.elevated),
        ];
        for (final tone in StatusTone.values) {
          final colors = statusToneColors(tone, t);
          for (final (surfaceName, surface) in surfaces) {
            final pillBg = Color.alphaBlend(
              colors.color.withValues(alpha: 0.14),
              surface,
            );
            final textRatio = _contrastRatio(colors.text, pillBg);
            expect(
              textRatio,
              greaterThanOrEqualTo(4.5),
              reason:
                  '[${mode.name}] StatusBadge(${tone.name}) text on 14% tint over '
                  '$surfaceName: ${textRatio.toStringAsFixed(2)}:1 < 4.5:1',
            );

            final iconOnPillRatio = _contrastRatio(colors.color, pillBg);
            expect(
              iconOnPillRatio,
              greaterThanOrEqualTo(3.0),
              reason:
                  '[${mode.name}] StatusBadge(${tone.name}) icon on 14% tint over '
                  '$surfaceName: ${iconOnPillRatio.toStringAsFixed(2)}:1 < 3.0:1',
            );

            final iconOnSurfaceRatio = _contrastRatio(colors.color, surface);
            expect(
              iconOnSurfaceRatio,
              greaterThanOrEqualTo(3.0),
              reason:
                  '[${mode.name}] StatusIcon(${tone.name}) on $surfaceName: '
                  '${iconOnSurfaceRatio.toStringAsFixed(2)}:1 < 3.0:1',
            );
          }
        }
      }
    });
  });

  group('WCAG 2.2 AA contrast — FSwitchStyle', () {
    test('track and thumb colors meet >= 3.0:1 non-text contrast', () {
      final themes =
          <({String name, AppThemeData theme, AppVisualTokens tokens})>[
            (
              name: 'light',
              theme: systemCjkLightDesktopTheme,
              tokens: AppVisualTokens.light,
            ),
            (
              name: 'dark',
              theme: systemCjkDarkDesktopTheme,
              tokens: AppVisualTokens.dark,
            ),
          ];

      for (final entry in themes) {
        final style = entry.theme.switchColors;
        final offTrack = style.offTrack;
        final onTrack = style.onTrack;
        final offThumb = style.thumbColor;
        final onThumb = style.thumbColor;

        final surfaces = <(String, Color)>[
          ('canvas', entry.tokens.canvas),
          ('card', entry.tokens.card),
          ('elevated', entry.tokens.elevated),
        ];

        for (final (surfaceName, surface) in surfaces) {
          final offRatio = _contrastRatio(offTrack, surface);
          expect(
            offRatio,
            greaterThanOrEqualTo(3.0),
            reason:
                '[${entry.name}] FSwitchStyle.offTrack on $surfaceName: '
                '${offRatio.toStringAsFixed(2)}:1 < 3.0:1',
          );

          final onRatio = _contrastRatio(onTrack, surface);
          expect(
            onRatio,
            greaterThanOrEqualTo(3.0),
            reason:
                '[${entry.name}] FSwitchStyle.onTrack on $surfaceName: '
                '${onRatio.toStringAsFixed(2)}:1 < 3.0:1',
          );
        }

        final thumbOnOffRatio = _contrastRatio(offThumb, offTrack);
        expect(
          thumbOnOffRatio,
          greaterThanOrEqualTo(3.0),
          reason:
              '[${entry.name}] FSwitchStyle.thumbColor on offTrack: '
              '${thumbOnOffRatio.toStringAsFixed(2)}:1 < 3.0:1',
        );

        final thumbOnOnRatio = _contrastRatio(onThumb, onTrack);
        expect(
          thumbOnOnRatio,
          greaterThanOrEqualTo(3.0),
          reason:
              '[${entry.name}] FSwitchStyle.thumbColor on onTrack: '
              '${thumbOnOnRatio.toStringAsFixed(2)}:1 < 3.0:1',
        );
      }
    });
  });

  group('WCAG 2.2 AA contrast — RoleAvatar & roleAccentColor', () {
    test('all 8 light and all 8 dark role palette initials meet >= 4.5:1 on 14% tints', () {
      for (final mode in modes) {
        final palette = roleAccentPaletteForBrightness(mode.brightness);
        expect(palette, hasLength(8));
        final surfaces = <(String, Color)>[
          ('canvas', mode.tokens.canvas),
          ('card', mode.tokens.card),
          ('elevated', mode.tokens.elevated),
        ];
        for (var i = 0; i < palette.length; i++) {
          final accent = palette[i];
          for (final (surfaceName, surface) in surfaces) {
            final avatarBg = Color.alphaBlend(
              accent.withValues(alpha: 0.14),
              surface,
            );
            final ratio = _contrastRatio(accent, avatarBg);
            expect(
              ratio,
              greaterThanOrEqualTo(4.5),
              reason:
                  '[${mode.name}] RoleAvatar palette[$i] on 14% tint over '
                  '$surfaceName: ${ratio.toStringAsFixed(2)}:1 < 4.5:1',
            );
          }
        }
      }
    });

    testWidgets('RoleAvatar resolves brightness-specific accent color', (
      tester,
    ) async {
      for (final brightness in Brightness.values) {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            home: const Scaffold(body: RoleAvatar(roleName: 'Coder')),
          ),
        );
        await tester.pumpAndSettle();
        final text = tester.widget<Text>(find.text('C'));
        expect(
          text.style?.color,
          roleAccentColor('Coder', brightness: brightness),
        );
      }
    });
  });

  group('WCAG 2.2 AA contrast — PersonSourceAvatar & sourceAccentColor', () {
    test('all 8 hash palette and 5 built-in source colors meet >= 4.5:1 text and >= 3.0:1 icon contrast on 12% tints', () {
      for (final mode in modes) {
        final palette = sourceAccentPaletteForBrightness(mode.brightness);
        expect(palette, hasLength(8));
        final builtIns = builtInSourceAccentColorsForBrightness(
          mode.brightness,
        );
        expect(
          builtIns.keys,
          containsAll(['lark', 'github', 'gitlab', 'webhook', 'cron']),
        );
        final surfaces = <(String, Color)>[
          ('canvas', mode.tokens.canvas),
          ('card', mode.tokens.card),
          ('elevated', mode.tokens.elevated),
        ];
        final entries = <(String, Color)>[
          for (var i = 0; i < palette.length; i++) ('palette[$i]', palette[i]),
          for (final entry in builtIns.entries)
            (
              'builtIn(${entry.key})',
              sourceAccentColor(entry.key, brightness: mode.brightness),
            ),
        ];
        for (final (name, accent) in entries) {
          for (final (surfaceName, surface) in surfaces) {
            final avatarBg = Color.alphaBlend(
              accent.withValues(alpha: 0.12),
              surface,
            );
            final ratio = _contrastRatio(accent, avatarBg);
            expect(
              ratio,
              greaterThanOrEqualTo(4.5),
              reason:
                  '[${mode.name}] SourceAvatar $name on 12% tint over '
                  '$surfaceName: ${ratio.toStringAsFixed(2)}:1 < 4.5:1',
            );
          }
        }
      }
    });

    test('plugin-supplied accentColorHex overrides clamp to >= 4.5:1 and degrade safely on malformed hex', () {
      const pluginHexSamples = <String>[
        '#FFFFFF',
        '#000000',
        '#FFFF00',
        '#FC6D26',
        '#4F46E5',
        '#808080',
        '#10FF0000',
      ];
      for (final mode in modes) {
        final surfaces = <(String, Color)>[
          ('canvas', mode.tokens.canvas),
          ('card', mode.tokens.card),
          ('elevated', mode.tokens.elevated),
        ];
        for (final hex in pluginHexSamples) {
          final accent = sourceAccentColor(
            'custom_plugin',
            accentColorHex: hex,
            brightness: mode.brightness,
          );
          for (final (surfaceName, surface) in surfaces) {
            final avatarBg = Color.alphaBlend(
              accent.withValues(alpha: 0.12),
              surface,
            );
            final ratio = _contrastRatio(accent, avatarBg);
            expect(
              ratio,
              greaterThanOrEqualTo(4.5),
              reason:
                  '[${mode.name}] clamped plugin hex $hex on 12% tint over '
                  '$surfaceName: ${ratio.toStringAsFixed(2)}:1 < 4.5:1',
            );
          }
        }

        // Malformed hex strings must fall back gracefully without throwing.
        final fallback = sourceAccentColor(
          'gitlab',
          accentColorHex: 'not-a-hex',
          brightness: mode.brightness,
        );
        expect(
          fallback,
          sourceAccentColor('gitlab', brightness: mode.brightness),
        );
      }
    });

    testWidgets('SourceAvatarBadge resolves brightness-specific accent color', (
      tester,
    ) async {
      for (final entry in <(Brightness, AppThemeData, AppVisualTokens)>[
        (Brightness.light, systemCjkLightDesktopTheme, AppVisualTokens.light),
        (Brightness.dark, systemCjkDarkDesktopTheme, AppVisualTokens.dark),
      ]) {
        final (brightness, fTheme, tokens) = entry;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness, extensions: [tokens]),
            home: AppTheme(
              data: fTheme,
              child: const Scaffold(
                body: SourceAvatarBadge(source: 'gitlab', avatar: 'GL'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final text = tester.widget<Text>(find.text('GL'));
        expect(
          text.style?.color,
          sourceAccentColor('gitlab', brightness: brightness),
        );
      }
    });
  });

  group('WCAG 2.2 AA contrast — CodeHighlightPalette', () {
    test(
      'all 5 light and all 5 dark syntax colors meet >= 4.5:1 on codeBg',
      () {
        for (final mode in modes) {
          final palette = CodeHighlightPalette.forBrightness(mode.brightness);
          final codeBg = mode.tokens.codeBg;
          final tokenColors = <(String, Color)>[
            ('keyword', palette.keyword),
            ('string', palette.string),
            ('comment', palette.comment),
            ('number', palette.number),
            ('builtin', palette.builtin),
          ];
          for (final (tokenName, fg) in tokenColors) {
            final ratio = _contrastRatio(fg, codeBg);
            expect(
              ratio,
              greaterThanOrEqualTo(4.5),
              reason:
                  '[${mode.name}] CodeHighlightPalette.$tokenName on codeBg: '
                  '${ratio.toStringAsFixed(2)}:1 < 4.5:1',
            );
          }
        }
      },
    );
  });
}
