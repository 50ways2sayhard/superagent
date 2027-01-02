// Frontend directory boundary & zero-cycle guard (ADR-0002):
// - `lib/core/` never imports `data/`, `features/`, or `app/`
// - `lib/data/` never imports `features/` or `app/`
// - Every file under `features/<domain>/` lives in `state/`, `ui/`, or `adapter/`
// - `features/*/ui/` files never import `core/network/`, `core/protocol/`, or `core/storage/`
// - `features/*/state/` files never import `features/*/ui/` or Flutter UI libraries
// - No feature file outside `features/connect/state/connection_bloc.dart` imports
//   `core/protocol/` or `core/network/`
// - `features/terminal/` never imports `features/shell/`
// - `features/connect/` never imports `features/shell/`
// - `features/conversation/ui/chat_scroll_coordinator.dart` never imports feature state BLoCs
// - Zero circular imports across `lib/` (excluding Dart conditional-import
//   stub pairs)
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/dart_source_utils.dart';

final Directory _libDir = Directory('lib');
final Directory _testDir = Directory('test');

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

String _relToLib(String filePath) {
  final norm = filePath.replaceAll('\\', '/');
  final idx = norm.indexOf('/lib/');
  if (idx >= 0) return norm.substring(idx + 5);
  if (norm.startsWith('lib/')) return norm.substring(4);
  return norm;
}

String _resolveImport(String fromRel, String spec) {
  if (spec.startsWith('package:superagent_gui/')) {
    return spec.substring('package:superagent_gui/'.length);
  }
  final fromParts = fromRel.split('/')..removeLast();
  final specParts = spec.split('/');
  final resolved = List<String>.from(fromParts);
  for (final seg in specParts) {
    if (seg.isEmpty || seg == '.') continue;
    if (seg == '..') {
      if (resolved.isNotEmpty) resolved.removeLast();
    } else {
      resolved.add(seg);
    }
  }
  return resolved.join('/');
}

/// Extracts internal `lib/` targets imported or exported by [source].
/// Skips `dart:*`, external `package:*`, and (when [skipConditional] is true)
/// Dart conditional imports (`if (dart.library.*)`).
List<String> _extractInternalDeps(
  String fromRel,
  String source, {
  bool skipConditional = false,
}) {
  final out = <String>[];
  final re = RegExp(
    r'''^\s*(?:import|export)\s+['"]([^'"]+)['"]([^;]*);''',
    multiLine: true,
  );
  for (final m in re.allMatches(source)) {
    final spec = m.group(1)!;
    final tail = m.group(2) ?? '';
    if (spec.startsWith('dart:')) continue;
    if (spec.startsWith('package:') &&
        !spec.startsWith('package:superagent_gui/')) {
      continue;
    }
    if (skipConditional && tail.contains('dart.library.')) continue;
    out.add(_resolveImport(fromRel, spec));
  }
  return out;
}

List<String> _extractAllSpecs(String source) {
  final out = <String>[];
  final re = RegExp(
    r'''^\s*(?:import|export)\s+['"]([^'"]+)['"][^;]*;''',
    multiLine: true,
  );
  for (final m in re.allMatches(source)) {
    out.add(m.group(1)!);
  }
  return out;
}

String? _featureLayer(String rel) {
  final parts = rel.split('/');
  if (parts.length < 4 || parts[0] != 'features') return null;
  return parts[2];
}

void main() {
  test('lib/core/ never imports data/, features/, or app/', () {
    final violations = <String>[];
    for (final file in _dartFiles(Directory('${_libDir.path}/core'))) {
      final rel = _relToLib(file.path);
      for (final dep in _extractInternalDeps(rel, file.readAsStringSync())) {
        if (dep.startsWith('data/') ||
            dep.startsWith('features/') ||
            dep.startsWith('app/')) {
          violations.add('$rel -> $dep');
        }
      }
    }
    expect(violations, isEmpty);
  });

  test('lib/data/ never imports features/ or app/', () {
    final violations = <String>[];
    for (final file in _dartFiles(Directory('${_libDir.path}/data'))) {
      final rel = _relToLib(file.path);
      for (final dep in _extractInternalDeps(rel, file.readAsStringSync())) {
        if (dep.startsWith('features/') || dep.startsWith('app/')) {
          violations.add('$rel -> $dep');
        }
      }
    }
    expect(violations, isEmpty);
  });

  test(
    'every file under features/<domain>/ lives in state/, ui/, or adapter/',
    () {
      const allowedLayers = {'state', 'ui', 'adapter'};
      final violations = <String>[];
      for (final file in _dartFiles(Directory('${_libDir.path}/features'))) {
        final rel = _relToLib(file.path);
        final layer = _featureLayer(rel);
        if (layer == null || !allowedLayers.contains(layer)) {
          violations.add(rel);
        }
      }
      expect(violations, isEmpty);
    },
  );

  test('features/*/ui/ files never import core/network/, core/protocol/, or core/storage/', () {
    final violations = <String>[];
    for (final file in _dartFiles(Directory('${_libDir.path}/features'))) {
      final rel = _relToLib(file.path);
      if (_featureLayer(rel) != 'ui') continue;
      for (final dep in _extractInternalDeps(rel, file.readAsStringSync())) {
        if (dep.startsWith('core/network/') ||
            dep.startsWith('core/protocol/') ||
            dep.startsWith('core/storage/')) {
          violations.add('$rel -> $dep');
        }
      }
    }
    expect(violations, isEmpty);
  });

  test('features/*/state/ files never import features/*/ui/ or Flutter UI libraries', () {
    const forbiddenUiPackages = {
      'package:flutter/material.dart',
      'package:flutter/widgets.dart',
      'package:flutter/cupertino.dart',
      'package:forui/forui.dart',
      'package:material_ui/material_ui.dart',
      'package:cupertino_ui/cupertino_ui.dart',
    };
    final violations = <String>[];
    for (final file in _dartFiles(Directory('${_libDir.path}/features'))) {
      final rel = _relToLib(file.path);
      if (_featureLayer(rel) != 'state') continue;
      final source = file.readAsStringSync();
      for (final spec in _extractAllSpecs(source)) {
        if (forbiddenUiPackages.contains(spec)) {
          violations.add('$rel -> $spec');
        }
      }
      for (final dep in _extractInternalDeps(rel, source)) {
        if (_featureLayer(dep) == 'ui') {
          violations.add('$rel -> $dep');
        }
      }
    }
    expect(violations, isEmpty);
  });

  test('lib/ and test/ never import deprecated package:flutter/material.dart or package:flutter/cupertino.dart', () {
    const forbiddenDeprecatedPackages = {
      'package:flutter/material.dart',
      'package:flutter/cupertino.dart',
    };
    final violations = <String>[];
    for (final dir in [_libDir, _testDir]) {
      for (final file in _dartFiles(dir)) {
        final rel = file.path.replaceAll('\\', '/');
        final source = file.readAsStringSync();
        for (final spec in _extractAllSpecs(source)) {
          if (forbiddenDeprecatedPackages.contains(spec)) {
            violations.add('$rel -> $spec');
          }
        }
      }
    }
    expect(violations, isEmpty);
  });

  test('features/ never imports core/protocol/ or core/network/ (except connection_bloc.dart)', () {
    final violations = <String>[];
    for (final file in _dartFiles(Directory('${_libDir.path}/features'))) {
      final rel = _relToLib(file.path);
      if (rel == 'features/connect/state/connection_bloc.dart') continue;
      for (final dep in _extractInternalDeps(rel, file.readAsStringSync())) {
        if (dep.startsWith('core/protocol/') ||
            dep.startsWith('core/network/')) {
          violations.add('$rel -> $dep');
        }
      }
    }
    expect(violations, isEmpty);
  });

  test('features/terminal/ never imports features/shell/', () {
    final violations = <String>[];
    for (final file in _dartFiles(
      Directory('${_libDir.path}/features/terminal'),
    )) {
      final rel = _relToLib(file.path);
      for (final dep in _extractInternalDeps(rel, file.readAsStringSync())) {
        if (dep.startsWith('features/shell/')) {
          violations.add('$rel -> $dep');
        }
      }
    }
    expect(violations, isEmpty);
  });

  test('features/connect/ never imports features/shell/', () {
    final violations = <String>[];
    for (final file in _dartFiles(
      Directory('${_libDir.path}/features/connect'),
    )) {
      final rel = _relToLib(file.path);
      for (final dep in _extractInternalDeps(rel, file.readAsStringSync())) {
        if (dep.startsWith('features/shell/')) {
          violations.add('$rel -> $dep');
        }
      }
    }
    expect(violations, isEmpty);
  });

  test('features/conversation/ui/chat_scroll_coordinator.dart never imports feature state BLoCs', () {
    const target = 'features/conversation/ui/chat_scroll_coordinator.dart';
    final file = File('${_libDir.path}/$target');
    final violations = <String>[
      for (final dep in _extractInternalDeps(target, file.readAsStringSync()))
        if (_featureLayer(dep) == 'state') '$target -> $dep',
    ];
    expect(violations, isEmpty);
  });

  test('lib/ has zero circular imports', () {
    final adj = <String, List<String>>{};
    for (final file in _dartFiles(_libDir)) {
      final rel = _relToLib(file.path);
      adj[rel] = _extractInternalDeps(
        rel,
        file.readAsStringSync(),
        skipConditional: true,
      );
    }

    // Tarjan SCC
    var nextIndex = 0;
    final indices = <String, int>{};
    final lowlink = <String, int>{};
    final onStack = <String>{};
    final stack = <String>[];
    final cycles = <List<String>>[];

    void strongConnect(String v) {
      indices[v] = nextIndex;
      lowlink[v] = nextIndex;
      nextIndex++;
      stack.add(v);
      onStack.add(v);

      for (final w in adj[v] ?? const <String>[]) {
        if (!adj.containsKey(w)) continue;
        if (!indices.containsKey(w)) {
          strongConnect(w);
          if (lowlink[w]! < lowlink[v]!) lowlink[v] = lowlink[w]!;
        } else if (onStack.contains(w)) {
          if (indices[w]! < lowlink[v]!) lowlink[v] = indices[w]!;
        }
      }

      if (lowlink[v] == indices[v]) {
        final comp = <String>[];
        while (true) {
          final w = stack.removeLast();
          onStack.remove(w);
          comp.add(w);
          if (w == v) break;
        }
        if (comp.length > 1) {
          comp.sort();
          cycles.add(comp);
        }
      }
    }

    for (final v in adj.keys) {
      if (!indices.containsKey(v)) strongConnect(v);
    }

    expect(cycles, isEmpty);
  });

  test('loops never guard an invariant nullable variable with != null before a chained/delayed field dereference (Dart 3.13.7 AOT LICM guard)', () {
    const ignoredIds = {
      'null',
      'this',
      'widget',
      'state',
      'context',
      'theme',
      'tokens',
    };
    final forHeaderRe = RegExp(r'\bfor\s*\(([^)]*)\)');
    final loopVarRe = RegExp(
      r'(?:final|var|const|[A-Z]\w*(?:<[^>]+>)?\??)\s+([a-z_]\w*)',
    );
    final localDeclRe = RegExp(
      r'\b(?:final|var|const)\s+(?:[A-Za-z_]\w*(?:<[^>]+>)?\??\s+)?([a-z_]\w*)\s*=',
    );
    final closureParamRe = RegExp(r'\(([^)]*)\)\s*(?:=>|\{)');
    final identRe = RegExp(r'\b([a-z_]\w*)\b');
    final nullCheckRe = RegExp(r'\b([a-z_]\w*)\s*!=\s*null\b');

    int countChar(String s, String ch) {
      var count = 0;
      for (var i = 0; i < s.length; i++) {
        if (s[i] == ch) count++;
      }
      return count;
    }

    final violations = <String>[];
    for (final file in _dartFiles(_libDir)) {
      final rel = _relToLib(file.path);
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        final headerMatch = forHeaderRe.firstMatch(line);
        if (headerMatch == null) continue;
        final trimmedLine = line.trimLeft();
        if (trimmedLine.startsWith('//')) continue;

        final header = headerMatch.group(1)!;
        final loopLocals = <String>{
          for (final m in loopVarRe.allMatches(header)) m.group(1)!,
        };

        final tail = line.substring(headerMatch.end);
        final hasBlock = tail.contains('{');
        final baseIndent = line.length - trimmedLine.length;
        var braceDepth = countChar(tail, '{') - countChar(tail, '}');
        var parenDepth = countChar(tail, '(') - countChar(tail, ')');
        var bracketDepth = countChar(tail, '[') - countChar(tail, ']');

        final bodyBuf = StringBuffer();
        final limit = (i + 80 < lines.length) ? i + 80 : lines.length;
        for (var j = i + 1; j < limit; j++) {
          final l = lines[j];
          final lTrim = l.trimLeft();
          if (lTrim.isEmpty) {
            bodyBuf.writeln();
            continue;
          }
          if (lTrim.startsWith('//')) {
            bodyBuf.writeln();
            continue;
          }
          if (hasBlock) {
            braceDepth += countChar(l, '{') - countChar(l, '}');
            bodyBuf.writeln(l);
            if (braceDepth <= 0) break;
          } else {
            final curIndent = l.length - lTrim.length;
            if (curIndent <= baseIndent &&
                parenDepth <= 0 &&
                bracketDepth <= 0) {
              break;
            }
            parenDepth += countChar(l, '(') - countChar(l, ')');
            bracketDepth += countChar(l, '[') - countChar(l, ']');
            bodyBuf.writeln(l);
          }
        }

        final body = bodyBuf.toString();
        if (!body.contains('!= null')) continue;

        for (final dm in localDeclRe.allMatches(body)) {
          loopLocals.add(dm.group(1)!);
        }
        for (final cm in closureParamRe.allMatches(body)) {
          for (final pm in identRe.allMatches(cm.group(1)!)) {
            loopLocals.add(pm.group(1)!);
          }
        }

        final checkedVars = <String>{
          for (final nm in nullCheckRe.allMatches(body)) nm.group(1)!,
        };
        for (final v in checkedVars) {
          if (ignoredIds.contains(v) || loopLocals.contains(v)) continue;
          final esc = RegExp.escape(v);
          final delayedRe = RegExp(
            '\\b$esc\\s*!=\\s*null\\s*&&\\s*(?:(?!\\b$esc\\.)[^;{},])*?&&[!(\\s]*\\b$esc\\.[a-zA-Z_]\\w*',
            dotAll: true,
          );
          final chainedRe = RegExp(
            '\\b$esc\\s*!=\\s*null\\s*&&[!(\\s]*\\b$esc\\.[a-zA-Z_]\\w*\\.[a-zA-Z_]\\w*',
            dotAll: true,
          );
          if (delayedRe.hasMatch(body) || chainedRe.hasMatch(body)) {
            violations.add('$rel:${i + 1} (var=$v)');
          }
        }
      }
    }

    expect(
      violations,
      isEmpty,
      reason: 'Hoist loop-invariant nullable field reads to non-nullable locals before the loop to avoid Dart 3.13.7 AOT LICM speculative null dereference.',
    );
  });

  test('direct FButton.icon( calls are forbidden outside lib/core/widgets/app_icon_button.dart', () {
    const allowedFile = 'core/widgets/app_icon_button.dart';
    final pattern = RegExp(r'\bFButton\.icon\s*\(');
    final violations = <String>[];
    for (final file in _dartFiles(_libDir)) {
      final rel = _relToLib(file.path);
      if (rel == allowedFile) continue;
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final trimmed = lines[i].trimLeft();
        if (trimmed.startsWith('//')) continue;
        if (pattern.hasMatch(lines[i])) {
          violations.add('$rel:${i + 1}');
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason: 'Use AppIconButton (lib/core/widgets/app_icon_button.dart) instead of direct FButton.icon( so every icon-only button exposes an accessible semanticLabel.',
    );
  });

  test('raw InkWell( and InkResponse( calls are forbidden in lib/ (use FocusableInteractiveControl)', () {
    final pattern = RegExp(r'\b(?:InkWell|InkResponse)\s*\(');
    final violations = <String>[];
    for (final file in _dartFiles(_libDir)) {
      final rel = _relToLib(file.path);
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final trimmed = lines[i].trimLeft();
        if (trimmed.startsWith('//')) continue;
        if (pattern.hasMatch(lines[i])) {
          violations.add('$rel:${i + 1}');
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason: 'Use FocusableInteractiveControl (lib/core/widgets/focusable_interactive_control.dart) instead of raw InkWell( or InkResponse( so every interactive control renders a WCAG 2.2 AA 2px foreground focus ring (SC 2.4.7 / SC 1.4.11).',
    );
  });

  group('AppTooltip + InkWell and FocusableInteractiveControl semantic guardrails', () {
    int findMatchingParenAware(String s, int openIndex) {
      var depth = 0;
      var i = openIndex;
      final n = s.length;
      while (i < n) {
        final ch = s[i];
        final next = i + 1 < n ? s[i + 1] : '';
        if (ch == '/' && next == '/') {
          final nl = s.indexOf('\n', i);
          i = nl == -1 ? n : nl + 1;
          continue;
        }
        if (ch == '/' && next == '*') {
          final end = s.indexOf('*/', i + 2);
          i = end == -1 ? n : end + 2;
          continue;
        }
        if (ch == "'" || ch == '"') {
          final q = ch;
          final isRaw =
              i > 0 &&
              s[i - 1] == 'r' &&
              (i < 2 || !RegExp(r'[A-Za-z0-9_]').hasMatch(s[i - 2]));
          final triple = '$q$q$q';
          if (i + 3 <= n && s.substring(i, i + 3) == triple) {
            i += 3;
            while (i < n) {
              if (!isRaw && s[i] == r'\') {
                i += 2;
                continue;
              }
              if (i + 3 <= n && s.substring(i, i + 3) == triple) {
                i += 3;
                break;
              }
              i++;
            }
          } else {
            i++;
            while (i < n) {
              if (!isRaw && s[i] == r'\') {
                i += 2;
                continue;
              }
              if (s[i] == q) {
                i++;
                break;
              }
              i++;
            }
          }
          continue;
        }
        if (ch == '(') {
          depth++;
        } else if (ch == ')') {
          depth--;
          if (depth == 0) return i;
        }
        i++;
      }
      return n - 1;
    }

    String stripCommentsAndStrings(String s) {
      final out = StringBuffer();
      var i = 0;
      final n = s.length;
      while (i < n) {
        final ch = s[i];
        final next = i + 1 < n ? s[i + 1] : '';
        if (ch == '/' && next == '/') {
          final nl = s.indexOf('\n', i);
          if (nl == -1) break;
          out.write('\n');
          i = nl + 1;
          continue;
        }
        if (ch == '/' && next == '*') {
          final end = s.indexOf('*/', i + 2);
          if (end == -1) break;
          final newlines = '\n'.allMatches(s.substring(i, end + 2)).length;
          for (var k = 0; k < newlines; k++) {
            out.write('\n');
          }
          i = end + 2;
          continue;
        }
        if (ch == "'" || ch == '"') {
          final q = ch;
          final isRaw =
              i > 0 &&
              s[i - 1] == 'r' &&
              (i < 2 || !RegExp(r'[A-Za-z0-9_]').hasMatch(s[i - 2]));
          final triple = '$q$q$q';
          final start = i;
          if (i + 3 <= n && s.substring(i, i + 3) == triple) {
            i += 3;
            while (i < n) {
              if (!isRaw && s[i] == r'\') {
                i += 2;
                continue;
              }
              if (i + 3 <= n && s.substring(i, i + 3) == triple) {
                i += 3;
                break;
              }
              i++;
            }
          } else {
            i++;
            while (i < n) {
              if (!isRaw && s[i] == r'\') {
                i += 2;
                continue;
              }
              if (s[i] == q) {
                i++;
                break;
              }
              i++;
            }
          }
          final newlines = '\n'.allMatches(s.substring(start, i)).length;
          out.write('""');
          for (var k = 0; k < newlines; k++) {
            out.write('\n');
          }
          continue;
        }
        out.write(ch);
        i++;
      }
      return out.toString();
    }

    String extractTopLevelArgs(String body) {
      final cleaned = stripCommentsAndStrings(body);
      final out = StringBuffer();
      var depth = 0;
      for (var i = 0; i < cleaned.length; i++) {
        final ch = cleaned[i];
        if (ch == '(' || ch == '[' || ch == '{') {
          depth++;
        } else if (ch == ')' || ch == ']' || ch == '}') {
          if (depth > 0) depth--;
        } else if (depth == 0) {
          out.write(ch);
        }
      }
      return out.toString();
    }

    int lineOfOffset(String s, int offset) =>
        '\n'.allMatches(s.substring(0, offset)).length + 1;

    List<String> findAppTooltipInkWellViolations(Map<String, String> sources) {
      final tooltipRe = RegExp(r'\bAppTooltip\s*\(');
      final inkWellRe = RegExp(r'\bInkWell\s*\(');
      final childVarRe = RegExp(r'\bchild\s*:\s*([A-Za-z_]\w*)\b');
      final violations = <String>[];

      for (final entry in sources.entries) {
        final rel = entry.key;
        final src = entry.value;
        final cleaned = stripCommentsAndStrings(src);
        for (final m in tooltipRe.allMatches(cleaned)) {
          final openParen = m.end - 1;
          final closeParen = findMatchingParenAware(cleaned, openParen);
          final body = cleaned.substring(openParen + 1, closeParen);
          if (inkWellRe.hasMatch(body)) {
            violations.add('$rel:${lineOfOffset(cleaned, m.start)}');
            continue;
          }
          final topArgs = extractTopLevelArgs(body);
          final childVarMatch = childVarRe.firstMatch(topArgs);
          if (childVarMatch != null) {
            final varName = childVarMatch.group(1)!;
            final windowStart = m.start > 4000 ? m.start - 4000 : 0;
            final prefix = cleaned.substring(windowStart, m.start);
            final assignRe = RegExp(
              '(?:(?:final|var|Widget)\\s+)?${RegExp.escape(varName)}\\s*=(?!=)([\\s\\S]*?);',
            );
            var holdsInkWell = false;
            for (final am in assignRe.allMatches(prefix)) {
              final rhs = am.group(1) ?? '';
              if (inkWellRe.hasMatch(rhs)) {
                holdsInkWell = true;
              } else if (!RegExp('\\b${RegExp.escape(varName)}\\b')
                  .hasMatch(rhs)) {
                holdsInkWell = false;
              }
            }
            if (holdsInkWell) {
              violations.add('$rel:${lineOfOffset(cleaned, m.start)}');
            }
          }
        }
      }
      violations.sort();
      return violations;
    }

    List<String> findFocusableControlSemanticViolations(
      Map<String, String> sources,
    ) {
      final ficRe = RegExp(r'\bFocusableInteractiveControl\s*\(');
      final guardedChildRe = RegExp(
        r'\b(AppIconButton(?:\.compact)?|FButton(?:\.\w+)?|CompactActionCluster|EditorialGhostAction|FocusableInteractiveControl|_BoardPrRefActions|_TabRenameButton|_TabCloseButton|SemanticHeading)\s*\(',
      );
      final nestedTabButtonRe = RegExp(
        r'\b(_TabRenameButton|_TabCloseButton)\s*\(',
      );
      final semanticLabelRe = RegExp(r'\bsemanticLabel\s*:');
      final excludeFalseRe = RegExp(r'\bexcludeSemantics\s*:\s*false\b');
      final buttonFalseRe = RegExp(r'\bbutton\s*:\s*false\b');
      final violations = <String>[];

      for (final entry in sources.entries) {
        final rel = entry.key;
        final cleaned = stripCommentsAndStrings(entry.value);
        for (final m in ficRe.allMatches(cleaned)) {
          final openParen = m.end - 1;
          final closeParen = findMatchingParenAware(cleaned, openParen);
          final body = cleaned.substring(openParen + 1, closeParen);
          final topArgs = extractTopLevelArgs(body);
          final hasLabel = semanticLabelRe.hasMatch(topArgs);
          final hasExcludeFalse = excludeFalseRe.hasMatch(topArgs);
          final hasButtonFalse = buttonFalseRe.hasMatch(topArgs);

          if (hasLabel && !hasExcludeFalse) {
            final childMatch = guardedChildRe.firstMatch(body);
            if (childMatch != null) {
              violations.add(
                '$rel:${lineOfOffset(cleaned, m.start)} (${childMatch.group(1)})',
              );
              continue;
            }
          }
          if (!hasButtonFalse) {
            final tabBtnMatch = nestedTabButtonRe.firstMatch(body);
            if (tabBtnMatch != null) {
              violations.add(
                '$rel:${lineOfOffset(cleaned, m.start)} (${tabBtnMatch.group(1)})',
              );
            }
          }
        }
      }
      violations.sort();
      return violations;
    }

    test('AppTooltip never wraps a raw InkWell in lib/ (direct or via local variable)', () {
      final libSources = <String, String>{
        for (final file in _dartFiles(_libDir))
          _relToLib(file.path): file.readAsStringSync(),
      };
      final violations = findAppTooltipInkWellViolations(libSources);

      expect(
        violations,
        isEmpty,
        reason: 'Use AppIconButton.compact or FocusableInteractiveControl with AppTooltip(excludeFromSemantics: true) instead of wrapping raw InkWell in AppTooltip.',
      );

      // Negative self-checks: direct wrapping and local-variable indirection.
      expect(
        findAppTooltipInkWellViolations({
          'demo/direct.dart': '''
Widget build() => AppTooltip(
  message: 'tip',
  child: InkWell(onTap: () {}, child: const Text('x')),
);
''',
        }),
        ['demo/direct.dart:1'],
      );
      expect(
        findAppTooltipInkWellViolations({
          'demo/indirect.dart': '''
Widget build() {
  Widget content = Material(
    child: InkWell(onTap: () {}, child: const Text('x')),
  );
  content = AppTooltip(message: 'tip', child: content);
  return content;
}
''',
        }),
        ['demo/indirect.dart:5'],
      );

      // Positive self-check: FocusableInteractiveControl wrapped in AppTooltip.
      expect(
        findAppTooltipInkWellViolations({
          'demo/valid.dart': '''
Widget build() {
  Widget content = FocusableInteractiveControl(
    semanticLabel: 'tip',
    onTap: () {},
    child: const Text('x'),
  );
  content = AppTooltip(
    message: 'tip',
    excludeFromSemantics: true,
    child: content,
  );
  return content;
}
''',
        }),
        isEmpty,
      );
    });

    test('FocusableInteractiveControl with semanticLabel never erases interactive children or SemanticHeading in lib/', () {
      final libSources = <String, String>{
        for (final file in _dartFiles(_libDir))
          _relToLib(file.path): file.readAsStringSync(),
      };
      final violations = findFocusableControlSemanticViolations(libSources);

      expect(
        violations,
        isEmpty,
        reason: 'Do not wrap interactive child controls or SemanticHeading inside FocusableInteractiveControl with semanticLabel (default excludeSemantics: true) or nest tab action buttons inside a button control. Decouple sibling buttons or place SemanticHeading outside the toggle.',
      );

      // Negative self-checks: semantic erasure of child button or heading, and nested tab buttons.
      expect(
        findFocusableControlSemanticViolations({
          'demo/erased_button.dart': '''
Widget build() => FocusableInteractiveControl(
  semanticLabel: 'group (2)',
  onTap: () {},
  child: Row(
    children: [
      AppIconButton(semanticLabel: 'remove', onPress: () {}, child: const SizedBox()),
    ],
  ),
);
''',
        }),
        ['demo/erased_button.dart:1 (AppIconButton)'],
      );
      expect(
        findFocusableControlSemanticViolations({
          'demo/erased_heading.dart': '''
Widget build() => FocusableInteractiveControl(
  semanticLabel: 'archived (3)',
  expanded: true,
  onTap: () {},
  child: const SemanticHeading(level: 2, child: Text('Archived')),
);
''',
        }),
        ['demo/erased_heading.dart:1 (SemanticHeading)'],
      );
      expect(
        findFocusableControlSemanticViolations({
          'demo/nested_tab_btn.dart': '''
Widget build() => FocusableInteractiveControl(
  button: true,
  excludeSemantics: false,
  onTap: () {},
  child: Row(children: [_TabRenameButton(), _TabCloseButton()]),
);
''',
        }),
        ['demo/nested_tab_btn.dart:1 (_TabRenameButton)'],
      );

      // Positive self-checks: sibling buttons and heading outside disclosure toggle.
      expect(
        findFocusableControlSemanticViolations({
          'demo/valid_siblings.dart': '''
Widget build() => Row(
  children: [
    Expanded(
      child: FocusableInteractiveControl(
        semanticLabel: 'group (2)',
        expanded: true,
        onTap: () {},
        child: const Text('group'),
      ),
    ),
    AppIconButton(semanticLabel: 'remove', onPress: () {}, child: const SizedBox()),
  ],
);
''',
          'demo/valid_heading.dart': '''
Widget build() => SemanticHeading(
  level: 2,
  child: FocusableInteractiveControl(
    semanticLabel: 'archived (3)',
    expanded: true,
    onTap: () {},
    child: const Text('Archived'),
  ),
);
''',
        }),
        isEmpty,
      );
    });
  });

  test('every FTextField, SaTextField, FSelect, SaSelect, FSwitch, SaSwitch, FCheckbox, and SaCheckbox in lib/ has a programmatic label', () {
    final controlRe = RegExp(
      r'\b(FTextField(?:\.(?:multiline|email|password))?|SaTextField|FSelect(?:<[^>()]+>)?(?:\.(?:rich|search|searchBuilder))?|SaSelect(?:<[^>()]+>)?|FSwitch|SaSwitch|FCheckbox|SaCheckbox)\s*\(',
    );
    final labelPropRe = RegExp(
      r'\b(?:label|labelWidget|semanticsLabel|semanticLabel)\s*:',
    );
    final semanticsRe = RegExp(r'\bSemantics\s*\(');
    final violations = <String>[];

    String stripLineComments(String source) {
      return source
          .split('\n')
          .map((l) => l.trimLeft().startsWith('//') ? '' : l)
          .join('\n');
    }

    int findMatchingParen(String s, int openIndex) {
      var depth = 0;
      for (var i = openIndex; i < s.length; i++) {
        final ch = s[i];
        if (ch == '(') {
          depth++;
        } else if (ch == ')') {
          depth--;
          if (depth == 0) return i;
        }
      }
      return s.length - 1;
    }

    bool hasEnclosingLabeledSemantics(String s, int offset) {
      final windowStart = offset > 800 ? offset - 800 : 0;
      final prefix = s.substring(windowStart, offset);
      for (final sm in semanticsRe.allMatches(prefix)) {
        final semOpen = windowStart + sm.end - 1;
        final semClose = findMatchingParen(s, semOpen);
        if (semClose > offset) {
          final semHeader = s.substring(semOpen + 1, offset);
          if (RegExp(r'\blabel\s*:').hasMatch(semHeader)) {
            return true;
          }
        }
      }
      return false;
    }

    int lineOfOffset(String s, int offset) =>
        '\n'.allMatches(s.substring(0, offset)).length + 1;

    for (final file in _dartFiles(_libDir)) {
      final rel = _relToLib(file.path);
      final cleaned = stripLineComments(file.readAsStringSync());
      for (final m in controlRe.allMatches(cleaned)) {
        final openParen = m.end - 1;
        final closeParen = findMatchingParen(cleaned, openParen);
        final args = cleaned.substring(openParen + 1, closeParen);
        final hasDirectLabel = labelPropRe.hasMatch(args);
        if (!hasDirectLabel &&
            !hasEnclosingLabeledSemantics(cleaned, m.start)) {
          violations.add(
            '$rel:${lineOfOffset(cleaned, m.start)} (${m.group(1)})',
          );
        }
      }
    }

    expect(
      violations,
      isEmpty,
      reason: 'Provide a native Forui label:/semanticsLabel: or wrap the control in Semantics(label: ...) so assistive technology can identify every form control (WCAG 2.2 SC 4.1.2 / 3.3.2).',
    );
  });

  test('unapproved enforceMinTargetSize: false or sub-24px minTargetSize overrides are forbidden in lib/', () {
    const allowedOptOutFiles = <String>{};
    final disableRe = RegExp(r'\benforceMinTargetSize\s*:\s*false\b');
    final subMinRe = RegExp(
      r'\bminTargetSize\s*:\s*(?:0(?:\.0+)?|1?\d(?:\.\d+)?|2[0-3](?:\.\d+)?)\b',
    );
    final violations = <String>[];

    for (final file in _dartFiles(_libDir)) {
      final rel = _relToLib(file.path);
      if (allowedOptOutFiles.contains(rel)) continue;
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final trimmed = lines[i].trimLeft();
        if (trimmed.startsWith('//')) continue;
        if (disableRe.hasMatch(lines[i]) || subMinRe.hasMatch(lines[i])) {
          violations.add('$rel:${i + 1}');
        }
      }
    }

    expect(
      violations,
      isEmpty,
      reason: 'Interactive controls must enforce the 24x24px minimum pointer target size (WCAG 2.2 SC 2.5.8). Documented normative exceptions require explicit allowlisting in test/architecture_test.dart.',
    );
  });

  test('raw InkWell in lib/ never wraps compact icons, bare text, or sub-6px vertical padding without MinTargetBox', () {
    final inkWellRe = RegExp(r'\bInkWell\s*\(');
    final minTargetGuardRe = RegExp(
      r'\bMinTargetBox\s*\(|\bminHeight\s*:\s*(?:2[4-9]|[3-9]\d|\d{3,}|AppVisualTokens\.minTargetSize)\b',
    );
    final smallAllPaddingRe = RegExp(
      r'EdgeInsets\.all\(\s*([0-5](?:\.\d+)?)\s*\)',
    );
    final smallSymVerticalRe = RegExp(
      r'EdgeInsets\.symmetric\([^)]*\bvertical\s*:\s*([0-5](?:\.\d+)?)\b',
      dotAll: true,
    );
    final onlyPaddingRe = RegExp(r'EdgeInsets\.only\(([^)]*)\)', dotAll: true);
    final violations = <String>[];

    String stripLineComments(String source) {
      return source
          .split('\n')
          .map((l) => l.trimLeft().startsWith('//') ? '' : l)
          .join('\n');
    }

    int findMatchingParen(String s, int openIndex) {
      var depth = 0;
      for (var i = openIndex; i < s.length; i++) {
        final ch = s[i];
        if (ch == '(') {
          depth++;
        } else if (ch == ')') {
          depth--;
          if (depth == 0) return i;
        }
      }
      return s.length - 1;
    }

    int lineOfOffset(String s, int offset) =>
        '\n'.allMatches(s.substring(0, offset)).length + 1;

    String? extractDirectChild(String args) {
      var depth = 0;
      for (var i = 0; i < args.length; i++) {
        final ch = args[i];
        if (ch == '(' || ch == '[' || ch == '{') {
          depth++;
        } else if (ch == ')' || ch == ']' || ch == '}') {
          depth--;
        } else if (depth == 0 && args.startsWith('child:', i)) {
          final beforeOk =
              i == 0 || !RegExp(r'[A-Za-z0-9_]').hasMatch(args[i - 1]);
          if (beforeOk) {
            return args.substring(i + 'child:'.length).trimLeft();
          }
        }
      }
      return null;
    }

    final directBareCompactRe = RegExp(r'^(?:const\s+)?(?:Text|Icon|Row)\s*\(');

    for (final file in _dartFiles(_libDir)) {
      final rel = _relToLib(file.path);
      final cleaned = stripLineComments(file.readAsStringSync());
      for (final m in inkWellRe.allMatches(cleaned)) {
        final openParen = m.end - 1;
        final closeParen = findMatchingParen(cleaned, openParen);
        final args = cleaned.substring(openParen + 1, closeParen);
        if (minTargetGuardRe.hasMatch(args)) continue;

        final directChild = extractDirectChild(args);
        if (directChild == null) continue;

        final line = lineOfOffset(cleaned, m.start);
        if (directBareCompactRe.hasMatch(directChild)) {
          violations.add('$rel:$line (bare compact child)');
          continue;
        }
        // Inspect the direct child Padding/Container padding inside InkWell.
        final childSlice = directChild.substring(
          0,
          directChild.length < 220 ? directChild.length : 220,
        );
        if (smallAllPaddingRe.hasMatch(childSlice) ||
            smallSymVerticalRe.hasMatch(childSlice)) {
          violations.add('$rel:$line (compact padding < 6px)');
          continue;
        }
        final onlyMatch = onlyPaddingRe.firstMatch(childSlice);
        if (onlyMatch != null) {
          final onlyBody = onlyMatch.group(1) ?? '';
          final topMatch = RegExp(r'\btop\s*:\s*(\d+(?:\.\d+)?)')
              .firstMatch(onlyBody);
          final bottomMatch = RegExp(r'\bbottom\s*:\s*(\d+(?:\.\d+)?)')
              .firstMatch(onlyBody);
          final verticalSum =
              (topMatch != null ? double.parse(topMatch.group(1)!) : 0.0) +
              (bottomMatch != null ? double.parse(bottomMatch.group(1)!) : 0.0);
          if (verticalSum < 12.0) {
            violations.add(
              '$rel:$line (compact EdgeInsets.only vertical padding)',
            );
          }
        }
      }
    }

    expect(
      violations,
      isEmpty,
      reason: 'Use FocusableInteractiveControl or AppIconButton.compact (or wrap with MinTargetBox) instead of raw InkWell around compact icons/text so pointer targets stay >= 24x24px (WCAG 2.2 SC 2.5.8).',
    );
  });

  test('FDialog( and SaDialog( calls in lib/ never pass a raw BoxConstraints(minWidth: ...) (use responsiveDialogConstraints)', () {
    final fDialogRe = RegExp(r'\b(?:FDialog|SaDialog(?:\.custom)?)\s*\(');
    final rawConstraintsRe = RegExp(
      r'\bconstraints\s*:\s*(?:const\s+)?BoxConstraints\s*\(',
    );
    final minWidthRe = RegExp(r'\bminWidth\s*:');
    final violations = <String>[];

    String stripLineComments(String source) {
      return source
          .split('\n')
          .map((l) => l.trimLeft().startsWith('//') ? '' : l)
          .join('\n');
    }

    int findMatchingParen(String s, int openIndex) {
      var depth = 0;
      for (var i = openIndex; i < s.length; i++) {
        final ch = s[i];
        if (ch == '(') {
          depth++;
        } else if (ch == ')') {
          depth--;
          if (depth == 0) return i;
        }
      }
      return s.length - 1;
    }

    int lineOfOffset(String s, int offset) =>
        '\n'.allMatches(s.substring(0, offset)).length + 1;

    bool isTopLevelInArgs(String args, int offset) {
      var depth = 0;
      for (var i = 0; i < offset; i++) {
        final ch = args[i];
        if (ch == '(' || ch == '[' || ch == '{') {
          depth++;
        } else if (ch == ')' || ch == ']' || ch == '}') {
          depth--;
        }
      }
      return depth == 0;
    }

    for (final file in _dartFiles(_libDir)) {
      final rel = _relToLib(file.path);
      final cleaned = stripLineComments(file.readAsStringSync());
      for (final m in fDialogRe.allMatches(cleaned)) {
        final openParen = m.end - 1;
        final closeParen = findMatchingParen(cleaned, openParen);
        final args = cleaned.substring(openParen + 1, closeParen);
        for (final cm in rawConstraintsRe.allMatches(args)) {
          if (!isTopLevelInArgs(args, cm.start)) continue;
          final bcOpen = cm.end - 1;
          final bcClose = findMatchingParen(args, bcOpen);
          final bcArgs = args.substring(bcOpen + 1, bcClose);
          if (minWidthRe.hasMatch(bcArgs)) {
            violations.add('$rel:${lineOfOffset(cleaned, m.start)}');
          }
        }
      }
    }

    expect(
      violations,
      isEmpty,
      reason: 'Use responsiveDialogConstraints(...) from lib/core/widgets/layout_primitives.dart instead of raw BoxConstraints(minWidth: ...) on FDialog so modals reflow cleanly at 320px width (WCAG 2.2 SC 1.4.10).',
    );
  });

  test('icon-only FocusableInteractiveControl in lib/ requires semanticLabel or enclosing Semantics(label:)', () {
    final controlRe = RegExp(r'\bFocusableInteractiveControl\s*\(');
    final directIconChildRe = RegExp(r'\bchild\s*:\s*(?:const\s+)?Icon\s*\(');
    final semanticLabelRe = RegExp(r'\bsemanticLabel\s*:');
    final semanticsRe = RegExp(r'\bSemantics\s*\(');

    String stripLineComments(String source) {
      return source
          .split('\n')
          .map((l) => l.trimLeft().startsWith('//') ? '' : l)
          .join('\n');
    }

    int findMatchingParen(String s, int openIndex) {
      var depth = 0;
      for (var i = openIndex; i < s.length; i++) {
        final ch = s[i];
        if (ch == '(') {
          depth++;
        } else if (ch == ')') {
          depth--;
          if (depth == 0) return i;
        }
      }
      return s.length - 1;
    }

    bool hasEnclosingLabeledSemantics(String s, int offset) {
      final windowStart = offset > 800 ? offset - 800 : 0;
      final prefix = s.substring(windowStart, offset);
      for (final sm in semanticsRe.allMatches(prefix)) {
        final semOpen = windowStart + sm.end - 1;
        final semClose = findMatchingParen(s, semOpen);
        if (semClose > offset) {
          final semHeader = s.substring(semOpen + 1, offset);
          if (RegExp(r'\blabel\s*:').hasMatch(semHeader)) {
            return true;
          }
        }
      }
      return false;
    }

    int lineOfOffset(String s, int offset) =>
        '\n'.allMatches(s.substring(0, offset)).length + 1;

    List<String> findViolations(String source, String rel) {
      final cleaned = stripLineComments(source);
      final found = <String>[];
      for (final m in controlRe.allMatches(cleaned)) {
        final openParen = m.end - 1;
        final closeParen = findMatchingParen(cleaned, openParen);
        final args = cleaned.substring(openParen + 1, closeParen);
        if (!directIconChildRe.hasMatch(args)) continue;
        final hasDirectLabel = semanticLabelRe.hasMatch(args);
        if (!hasDirectLabel &&
            !hasEnclosingLabeledSemantics(cleaned, m.start)) {
          found.add('$rel:${lineOfOffset(cleaned, m.start)}');
        }
      }
      return found;
    }

    final violations = <String>[];
    for (final file in _dartFiles(_libDir)) {
      final rel = _relToLib(file.path);
      violations.addAll(findViolations(file.readAsStringSync(), rel));
    }

    expect(
      violations,
      isEmpty,
      reason: 'Use AppIconButton.compact or provide semanticLabel:/enclosing Semantics(label: ...) on icon-only FocusableInteractiveControl (WCAG 2.2 SC 1.1.1 / 2.4.6).',
    );

    // Verify the guardrail catches unlabeled icon-only regressions.
    expect(
      findViolations(
        'FocusableInteractiveControl(onTap: () {}, child: const Icon(LucideIcons.plus))',
        'features/example/unlabeled.dart',
      ),
      ['features/example/unlabeled.dart:1'],
    );
    expect(
      findViolations(
        'Semantics(label: "Zoom in", child: FocusableInteractiveControl(onTap: () {}, child: const Icon(LucideIcons.plus)))',
        'features/example/labeled.dart',
      ),
      isEmpty,
    );
  });

  test('raw InkWell triggers paired with AnimatedDisclosure in lib/ require expanded semantics', () {
    final disclosureRe = RegExp(r'\bAnimatedDisclosure\s*\(');
    final inkWellRe = RegExp(r'\bInkWell\s*\(');
    final semanticsRe = RegExp(r'\bSemantics\s*\(');

    String stripLineComments(String source) {
      return source
          .split('\n')
          .map((l) => l.trimLeft().startsWith('//') ? '' : l)
          .join('\n');
    }

    int findMatchingDelimiter(
      String s,
      int openIndex,
      String open,
      String close,
    ) {
      var depth = 0;
      for (var i = openIndex; i < s.length; i++) {
        final ch = s[i];
        if (ch == open) {
          depth++;
        } else if (ch == close) {
          depth--;
          if (depth == 0) return i;
        }
      }
      return s.length - 1;
    }

    int findEnclosingOpenBracket(String s, int offset) {
      var depth = 0;
      for (var i = offset - 1; i >= 0; i--) {
        final ch = s[i];
        if (ch == ']') {
          depth++;
        } else if (ch == '[') {
          if (depth == 0) return i;
          depth--;
        }
      }
      return -1;
    }

    bool hasEnclosingExpandedSemantics(String s, int offset) {
      final windowStart = offset > 800 ? offset - 800 : 0;
      final prefix = s.substring(windowStart, offset);
      for (final sm in semanticsRe.allMatches(prefix)) {
        final semOpen = windowStart + sm.end - 1;
        final semClose = findMatchingDelimiter(s, semOpen, '(', ')');
        if (semClose > offset) {
          final semHeader = s.substring(semOpen + 1, offset);
          if (RegExp(r'\bexpanded\s*:').hasMatch(semHeader)) {
            return true;
          }
        }
      }
      return false;
    }

    int lineOfOffset(String s, int offset) =>
        '\n'.allMatches(s.substring(0, offset)).length + 1;

    List<String> findViolations(String source, String rel) {
      final cleaned = stripLineComments(source);
      final found = <String>{};
      for (final dm in disclosureRe.allMatches(cleaned)) {
        final openBracket = findEnclosingOpenBracket(cleaned, dm.start);
        if (openBracket < 0) continue;
        final closeBracket = findMatchingDelimiter(
          cleaned,
          openBracket,
          '[',
          ']',
        );
        final discOpen = dm.end - 1;
        final discClose = findMatchingDelimiter(cleaned, discOpen, '(', ')');

        void scanRange(int start, int end) {
          if (start >= end) return;
          final slice = cleaned.substring(start, end);
          for (final im in inkWellRe.allMatches(slice)) {
            final absOffset = start + im.start;
            if (!hasEnclosingExpandedSemantics(cleaned, absOffset)) {
              found.add('$rel:${lineOfOffset(cleaned, absOffset)}');
            }
          }
        }

        scanRange(openBracket + 1, dm.start);
        scanRange(discClose + 1, closeBracket);
      }
      return found.toList()..sort();
    }

    final violations = <String>[];
    for (final file in _dartFiles(_libDir)) {
      final rel = _relToLib(file.path);
      violations.addAll(findViolations(file.readAsStringSync(), rel));
    }

    expect(
      violations,
      isEmpty,
      reason: 'Use FocusableInteractiveControl(expanded: ...) instead of raw InkWell when toggling an AnimatedDisclosure so assistive technology announces expanded state (WCAG 2.2 SC 4.1.2).',
    );

    // Verify the guardrail catches raw InkWell disclosures even with a visual chevron.
    expect(
      findViolations(
        'Column(children: [InkWell(onTap: () {}, child: AnimatedDisclosureChevron(expanded: _open)), AnimatedDisclosure(expanded: _open, builder: (_) => const SizedBox())])',
        'features/example/disclosure.dart',
      ),
      ['features/example/disclosure.dart:1'],
    );
    expect(
      findViolations(
        'Column(children: [Semantics(expanded: _open, child: InkWell(onTap: () {}, child: const Text("More"))), AnimatedDisclosure(expanded: _open, builder: (_) => const SizedBox())])',
        'features/example/disclosure_semantic.dart',
      ),
      isEmpty,
    );
  });

  test('every ErrorCallout.custom( call in lib/ contains a LiveStatusRegion descendant unless annotated static', () {
    final customCalloutRe = RegExp(r'\bErrorCallout\.custom\s*\(');
    final liveRegionRe = RegExp(r'\bLiveStatusRegion\s*\(');
    final staticAnnotationRe = RegExp(r'//\s*live-region-static\b');

    String stripLineComments(String source) {
      return source
          .split('\n')
          .map((l) => l.trimLeft().startsWith('//') ? '' : l)
          .join('\n');
    }

    int findMatchingParen(String s, int openIndex) {
      var depth = 0;
      for (var i = openIndex; i < s.length; i++) {
        final ch = s[i];
        if (ch == '(') {
          depth++;
        } else if (ch == ')') {
          depth--;
          if (depth == 0) return i;
        }
      }
      return s.length - 1;
    }

    int lineOfOffset(String s, int offset) =>
        '\n'.allMatches(s.substring(0, offset)).length + 1;

    bool hasStaticAnnotation(List<String> rawLines, int lineNum) {
      final idx = lineNum - 1;
      if (idx >= 0 &&
          idx < rawLines.length &&
          staticAnnotationRe.hasMatch(rawLines[idx])) {
        return true;
      }
      for (var i = idx - 1; i >= 0; i--) {
        final trimmed = rawLines[i].trim();
        if (trimmed.isEmpty) continue;
        if (staticAnnotationRe.hasMatch(trimmed)) return true;
        if (!trimmed.startsWith('//')) break;
      }
      return false;
    }

    List<String> findViolations(String source, String rel) {
      final rawLines = source.split('\n');
      final cleaned = stripLineComments(source);
      final found = <String>[];
      for (final m in customCalloutRe.allMatches(cleaned)) {
        final lineNum = lineOfOffset(cleaned, m.start);
        if (hasStaticAnnotation(rawLines, lineNum)) continue;
        final openParen = m.end - 1;
        final closeParen = findMatchingParen(cleaned, openParen);
        final body = cleaned.substring(openParen + 1, closeParen);
        if (!liveRegionRe.hasMatch(body)) {
          found.add('$rel:$lineNum');
        }
      }
      return found;
    }

    final violations = <String>[];
    for (final file in _dartFiles(_libDir)) {
      final rel = _relToLib(file.path);
      if (rel == 'core/widgets/error_callout.dart') continue;
      violations.addAll(findViolations(file.readAsStringSync(), rel));
    }

    expect(
      violations,
      isEmpty,
      reason: 'Every ErrorCallout.custom( call must wrap its message text in a LiveStatusRegion descendant (keeping interactive buttons outside LiveStatusRegion) or opt out with a `// live-region-static` comment (WCAG 2.2 SC 4.1.3).',
    );

    // Self-checks: verify missing LiveStatusRegion is caught, present passes, and static opt-out passes.
    expect(
      findViolations(
        'ErrorCallout.custom(child: const Text("Silent error"))',
        'features/example/silent_banner.dart',
      ),
      ['features/example/silent_banner.dart:1'],
    );
    expect(
      findViolations(
        'ErrorCallout.custom(child: LiveStatusRegion(label: "Err", kind: LiveStatusKind.alert, child: const Text("Err")))',
        'features/example/live_banner.dart',
      ),
      isEmpty,
    );
    expect(
      findViolations(
        '// live-region-static\nErrorCallout.custom(child: const Text("Static notice"))',
        'features/example/static_banner.dart',
      ),
      isEmpty,
    );
  });

  test('raw Container widgets using dangerSurface outside approved banner primitives require LiveStatusRegion or // live-region-static', () {
    const approvedPrimitiveFiles = <String>{
      'core/widgets/action_feedback.dart',
      'core/widgets/dock_guardrails.dart',
      'core/widgets/error_callout.dart',
      'features/shell/ui/chrome/banners.dart',
    };
    final containerRe = RegExp(r'\bContainer\s*\(');
    final dangerSurfaceRe = RegExp(r'\bdangerSurface\b');
    final liveRegionRe = RegExp(r'\bLiveStatusRegion\s*\(');
    final staticAnnotationRe = RegExp(r'//\s*live-region-static\b');

    String stripLineComments(String source) {
      return source
          .split('\n')
          .map((l) => l.trimLeft().startsWith('//') ? '' : l)
          .join('\n');
    }

    int findMatchingParen(String s, int openIndex) {
      var depth = 0;
      for (var i = openIndex; i < s.length; i++) {
        final ch = s[i];
        if (ch == '(') {
          depth++;
        } else if (ch == ')') {
          depth--;
          if (depth == 0) return i;
        }
      }
      return s.length - 1;
    }

    int lineOfOffset(String s, int offset) =>
        '\n'.allMatches(s.substring(0, offset)).length + 1;

    bool hasStaticAnnotation(List<String> rawLines, int lineNum) {
      final idx = lineNum - 1;
      if (idx >= 0 &&
          idx < rawLines.length &&
          staticAnnotationRe.hasMatch(rawLines[idx])) {
        return true;
      }
      for (var i = idx - 1; i >= 0; i--) {
        final trimmed = rawLines[i].trim();
        if (trimmed.isEmpty) continue;
        if (staticAnnotationRe.hasMatch(trimmed)) return true;
        if (!trimmed.startsWith('//')) break;
      }
      return false;
    }

    String stripTopLevelChildArg(String body) {
      final childRe = RegExp(r'\bchild\s*:');
      var depth = 0;
      for (var i = 0; i < body.length; i++) {
        final ch = body[i];
        if (ch == '(' || ch == '[' || ch == '{') {
          depth++;
        } else if (ch == ')' || ch == ']' || ch == '}') {
          depth--;
        } else if (depth == 0) {
          final match = childRe.matchAsPrefix(body, i);
          if (match != null) {
            var end = match.end;
            var argDepth = 0;
            while (end < body.length) {
              final c = body[end];
              if (c == '(' || c == '[' || c == '{') {
                argDepth++;
              } else if (c == ')' || c == ']' || c == '}') {
                argDepth--;
              } else if (c == ',' && argDepth == 0) {
                break;
              }
              end++;
            }
            return body.substring(0, i) + body.substring(end);
          }
        }
      }
      return body;
    }

    List<String> findViolations(String source, String rel) {
      if (approvedPrimitiveFiles.contains(rel)) return const [];
      final rawLines = source.split('\n');
      final cleaned = stripLineComments(source);
      final found = <String>[];
      for (final m in containerRe.allMatches(cleaned)) {
        final openParen = m.end - 1;
        final closeParen = findMatchingParen(cleaned, openParen);
        final body = cleaned.substring(openParen + 1, closeParen);
        final ownArgs = stripTopLevelChildArg(body);
        if (!dangerSurfaceRe.hasMatch(ownArgs)) continue;
        final lineNum = lineOfOffset(cleaned, m.start);
        if (hasStaticAnnotation(rawLines, lineNum)) continue;
        if (!liveRegionRe.hasMatch(body)) {
          found.add('$rel:$lineNum');
        }
      }
      return found;
    }

    final violations = <String>[];
    for (final file in _dartFiles(_libDir)) {
      final rel = _relToLib(file.path);
      violations.addAll(findViolations(file.readAsStringSync(), rel));
    }

    expect(
      violations,
      isEmpty,
      reason: 'Use DockStatusBanner.error, ErrorCallout, or ShellStatusBanner (or wrap message text in LiveStatusRegion / annotate legitimate static surfaces with `// live-region-static`) instead of raw dangerSurface Container banners (WCAG 2.2 SC 4.1.3).',
    );

    // Self-checks: unguarded raw dangerSurface Container is flagged, while
    // LiveStatusRegion, // live-region-static, and approved primitives pass.
    expect(
      findViolations(
        'Container(decoration: BoxDecoration(color: tokens.dangerSurface), child: const Text("Silent error"))',
        'features/example/raw_danger_banner.dart',
      ),
      ['features/example/raw_danger_banner.dart:1'],
    );
    expect(
      findViolations(
        'Container(decoration: BoxDecoration(color: tokens.dangerSurface), child: LiveStatusRegion(label: "Err", kind: LiveStatusKind.alert, child: const Text("Err")))',
        'features/example/live_danger_banner.dart',
      ),
      isEmpty,
    );
    expect(
      findViolations(
        '// live-region-static\nContainer(decoration: BoxDecoration(color: tokens.dangerSurface), child: const Text("Static notice"))',
        'features/example/static_danger_notice.dart',
      ),
      isEmpty,
    );
    expect(
      findViolations(
        'Container(decoration: BoxDecoration(color: tokens.dangerSurface), child: const Text("Primitive"))',
        'core/widgets/dock_guardrails.dart',
      ),
      isEmpty,
    );
  });

  test('showAppDialog/showSaDialog calls in lib/ expose SemanticsRole.dialog route semantics', () {
    final dialogCallRe = RegExp(
      r'\b(show(?:App|Sa)Dialog)(?:\s*<[^>]*>)?\s*\(',
    );
    final dialogRoleRe = RegExp(r'\bSemanticsRole\.dialog\b');
    final saDialogRe = RegExp(
      r'\b(?:SaDialog(?:\.custom)?|GuardedAuthoringDialog)\s*\(',
    );
    final localDialogWidgetRe = RegExp(r'\b(_?[A-Z]\w*Dialog)\s*\(');

    String stripLineComments(String source) {
      return source
          .split('\n')
          .map((l) => l.trimLeft().startsWith('//') ? '' : l)
          .join('\n');
    }

    int findMatchingParen(String s, int openIndex) {
      var depth = 0;
      for (var i = openIndex; i < s.length; i++) {
        final ch = s[i];
        if (ch == '(') {
          depth++;
        } else if (ch == ')') {
          depth--;
          if (depth == 0) return i;
        }
      }
      return s.length - 1;
    }

    int lineOfOffset(String s, int offset) =>
        '\n'.allMatches(s.substring(0, offset)).length + 1;

    List<String> findViolations(String source, String rel) {
      if (rel == 'core/widgets/app_dialog.dart') return const [];
      final cleaned = stripLineComments(source);
      final found = <String>[];
      for (final m in dialogCallRe.allMatches(cleaned)) {
        final openParen = m.end - 1;
        final closeParen = findMatchingParen(cleaned, openParen);
        final body = cleaned.substring(openParen + 1, closeParen);
        final lineNum = lineOfOffset(cleaned, m.start);
        if (dialogRoleRe.hasMatch(body) || saDialogRe.hasMatch(body)) {
          continue;
        }
        final delegatesToLocalDialog = localDialogWidgetRe.allMatches(body).any(
          (dm) {
            final widgetName = dm.group(1)!;
            return RegExp('class\\s+${RegExp.escape(widgetName)}\\b')
                    .hasMatch(cleaned) &&
                (saDialogRe.hasMatch(cleaned) ||
                    dialogRoleRe.hasMatch(cleaned));
          },
        );
        if (!delegatesToLocalDialog) {
          found.add('$rel:$lineNum');
        }
      }
      return found;
    }

    final violations = <String>[];
    for (final file in _dartFiles(_libDir)) {
      final rel = _relToLib(file.path);
      violations.addAll(findViolations(file.readAsStringSync(), rel));
    }

    expect(
      violations,
      isEmpty,
      reason: 'Every showAppDialog/showSaDialog call must wrap its modal in SaDialog (which provides SemanticsRole.dialog) or an explicit Semantics(role: SemanticsRole.dialog, scopesRoute: true, namesRoute: true) (WCAG 2.2 SC 4.1.2).',
    );

    // Self-checks: verify unlabeled showAppDialog/showSaDialog calls are caught
    // while SaDialog and explicit SemanticsRole.dialog calls pass.
    expect(
      findViolations(
        'showAppDialog(context: context, builder: (_) => Container(child: const Text("Raw")))',
        'features/example/unlabeled_app_dialog.dart',
      ),
      ['features/example/unlabeled_app_dialog.dart:1'],
    );
    expect(
      findViolations(
        'showSaDialog(context: context, builder: (_) => Container(child: const Text("Raw")))',
        'features/example/unlabeled_sa_dialog.dart',
      ),
      ['features/example/unlabeled_sa_dialog.dart:1'],
    );
    expect(
      findViolations(
        'showAppDialog(context: context, builder: (_) => SaDialog.custom(semanticLabel: "Unsaved", namesRoute: true, child: const Text("Unsaved")))',
        'features/example/labeled_app_dialog.dart',
      ),
      isEmpty,
    );
    expect(
      findViolations(
        'showSaDialog(context: context, builder: (_) => Semantics(role: SemanticsRole.dialog, container: true, explicitChildNodes: true, scopesRoute: true, namesRoute: true, child: const Text("Unsaved")))',
        'features/example/explicit_semantics_sa_dialog.dart',
      ),
      isEmpty,
    );
  });

  test('feature ui and adapter layers reject forbidden English chrome and legacy jargon', () {
    final scopeRe = RegExp(r'^features/[^/]+/(?:ui|adapter)/');
    final forbiddenPatterns = <({String label, RegExp pattern})>[
      (label: 'Auto-verify', pattern: RegExp(r'Auto-verify')),
      (label: 'Verified badge', pattern: RegExp(r'''['"]Verified['"]''')),
      (label: 'MANAGED SERVICES', pattern: RegExp(r'MANAGED SERVICES')),
      (label: 'Edit launch.json', pattern: RegExp(r'Edit launch\.json')),
      (label: 'Dev Servers', pattern: RegExp(r'Dev Servers')),
      (label: 'Server Logs', pattern: RegExp(r'Server Logs')),
      (
        label: 'English log line counter',
        pattern: RegExp(r'\$\{[^}]+\}\s+lines\b'),
      ),
      (
        label: 'English turn counter',
        pattern: RegExp(r'\$\{[^}]+\}\s+of\s+\$\{[^}]+\}'),
      ),
      (label: '@router fallback', pattern: RegExp(r'@router\b')),
      (label: 'raw key hint', pattern: RegExp(r'可选\s*key\b')),
      (label: '(Fork) suffix', pattern: RegExp(r'\(Fork\)')),
      (label: 'legacy 总控 jargon', pattern: RegExp(r'总控')),
    ];

    String stripLineComments(String source) {
      return source
          .split('\n')
          .map((l) => l.trimLeft().startsWith('//') ? '' : l)
          .join('\n');
    }

    List<String> findViolations(String source, String rel) {
      final cleanedLines = stripLineComments(source).split('\n');
      final found = <String>[];
      for (var i = 0; i < cleanedLines.length; i++) {
        final line = cleanedLines[i];
        if (line.isEmpty) continue;
        for (final entry in forbiddenPatterns) {
          if (entry.pattern.hasMatch(line)) {
            found.add('$rel:${i + 1} (${entry.label})');
          }
        }
      }
      return found;
    }

    final violations = <String>[];
    for (final file in _dartFiles(_libDir)) {
      final rel = _relToLib(file.path);
      if (!scopeRe.hasMatch(rel)) continue;
      violations.addAll(findViolations(file.readAsStringSync(), rel));
    }

    expect(
      violations,
      isEmpty,
      reason: 'Use centralized Simplified Chinese labels from lib/core/ui_labels.dart instead of hardcoded English chrome or legacy internal jargon (see clients/gui/DESIGN.md).',
    );

    // Self-checks: verify forbidden literals are caught while comments and API identifiers pass.
    expect(
      findViolations(
        "const Text('Auto-verify');\nconst Text('Verified');\nconst Text('新建任务 (Fork)');\nconst Text('将由总控自动分派');",
        'features/example/ui/sample.dart',
      ),
      [
        'features/example/ui/sample.dart:1 (Auto-verify)',
        'features/example/ui/sample.dart:2 (Verified badge)',
        'features/example/ui/sample.dart:3 ((Fork) suffix)',
        'features/example/ui/sample.dart:4 (legacy 总控 jargon)',
      ],
    );
    expect(
      findViolations(
        "// Auto-verify Dev Servers Server Logs 总控\n/// Verified (Fork) @router\nfinal isVerified = method == 'squash';",
        'features/example/adapter/sample.dart',
      ),
      isEmpty,
    );
  });

  group('strict zero-exception design token compliance', () {
    bool isThemeTokenDefinition(String rel) => rel.startsWith('core/theme/');
    bool isFontDefinition(String rel) =>
        rel == 'core/platform/system_fonts.dart';

    int lineOfOffset(String s, int offset) =>
        '\n'.allMatches(s.substring(0, offset)).length + 1;

    List<String> scanPattern(String source, String rel, RegExp pattern) {
      final cleaned = stripDartComments(source);
      return [
        for (final m in pattern.allMatches(cleaned))
          '$rel:${lineOfOffset(cleaned, m.start)}',
      ];
    }

    test('raw numeric BorderRadius.circular, Radius.circular, and Radius.elliptical are forbidden outside lib/core/theme/', () {
      // Scans every `(Border)Radius.circular(...)` and `Radius.elliptical(...)`
      // call with balanced-parenthesis argument extraction and flags any raw
      // numeric literal (including nested ternaries and arithmetic such as
      // `radiusSm - 1`), while ignoring digits inside identifiers like
      // `AppVisualTokens.radius2xs` / `radius2xl`.
      final radiusCallRe = RegExp(
        r'\b(?:(?:Border)?Radius\.circular|Radius\.elliptical)\s*\(',
      );
      final rawNumberRe = RegExp(
        r'(?<![A-Za-z0-9_.])\d+(?:\.\d+)?(?![A-Za-z0-9_])',
      );

      List<String> scanRawRadius(String source, String rel) {
        final cleaned = stripDartComments(source);
        final hits = <String>[];
        for (final m in radiusCallRe.allMatches(cleaned)) {
          var i = m.end;
          var depth = 1;
          while (i < cleaned.length && depth > 0) {
            final ch = cleaned[i];
            if (ch == '(') {
              depth++;
            } else if (ch == ')') {
              depth--;
            }
            i++;
          }
          final argSlice = cleaned.substring(
            m.end,
            depth == 0 ? i - 1 : cleaned.length,
          );
          if (rawNumberRe.hasMatch(argSlice)) {
            hits.add('$rel:${lineOfOffset(cleaned, m.start)}');
          }
        }
        return hits;
      }

      final violations = <String>[];
      for (final file in _dartFiles(_libDir)) {
        final rel = _relToLib(file.path);
        if (isThemeTokenDefinition(rel)) continue;
        violations.addAll(scanRawRadius(file.readAsStringSync(), rel));
      }

      expect(
        violations,
        isEmpty,
        reason:
            'Use AppVisualTokens.radius* constants (or AppVisualTokens.innerRadius) '
            'instead of raw numeric BorderRadius.circular(...), Radius.circular(...), '
            'or Radius.elliptical(...) calls.',
      );

      expect(scanRawRadius('BorderRadius.circular(8)', 'a.dart'), ['a.dart:1']);
      expect(scanRawRadius('const Radius.circular(6)', 'b.dart'), ['b.dart:1']);
      expect(scanRawRadius('const Radius.elliptical(4, 6)', 'e.dart'), [
        'e.dart:1',
      ]);
      expect(
        scanRawRadius('BorderRadius.circular(a ? (b ? 6 : 8) : 10)', 'f.dart'),
        ['f.dart:1'],
      );
      expect(
        scanRawRadius(
          'BorderRadius.circular(AppVisualTokens.radiusSm - 1)',
          'g.dart',
        ),
        ['g.dart:1'],
      );
      expect(
        scanRawRadius(
          'BorderRadius.circular(AppVisualTokens.radius2xs) /* BorderRadius.circular(8) */',
          'c.dart',
        ),
        isEmpty,
      );
      expect(
        scanRawRadius(
          'BorderRadius.circular(AppVisualTokens.innerRadius(AppVisualTokens.radius2xl)) // Radius.circular(4)',
          'd.dart',
        ),
        isEmpty,
      );
    });

    test('inline .withValues(alpha:) and .withOpacity() overrides are forbidden outside lib/core/theme/', () {
      final inlineAlphaRe = RegExp(r'\.(?:withValues\s*\(|withOpacity\s*\()');
      final violations = <String>[];
      for (final file in _dartFiles(_libDir)) {
        final rel = _relToLib(file.path);
        if (isThemeTokenDefinition(rel)) continue;
        violations.addAll(
          scanPattern(file.readAsStringSync(), rel, inlineAlphaRe),
        );
      }

      expect(
        violations,
        isEmpty,
        reason:
            'DESIGN.md forbids inline .withValues(alpha: ...) / .withOpacity(...) '
            'color overrides outside lib/core/theme/. Use semantic AppVisualTokens '
            'surfaces, borders, scrims, or static accent helpers.',
      );

      expect(
        scanPattern(
          'tokens.hover.withValues(alpha: 0.5)',
          'a.dart',
          inlineAlphaRe,
        ),
        ['a.dart:1'],
      );
      expect(
        scanPattern('tokens.hover.withOpacity(0.5)', 'b.dart', inlineAlphaRe),
        ['b.dart:1'],
      );
      expect(
        scanPattern(
          'tokens.hoverSubtle // tokens.hover.withOpacity(0.5)',
          'c.dart',
          inlineAlphaRe,
        ),
        isEmpty,
      );
    });

    test(
      'raw BoxShadow( definitions are forbidden outside lib/core/theme/',
      () {
        final rawShadowRe = RegExp(r'\bBoxShadow\s*\(');
        final violations = <String>[];
        for (final file in _dartFiles(_libDir)) {
          final rel = _relToLib(file.path);
          if (isThemeTokenDefinition(rel)) continue;
          violations.addAll(
            scanPattern(file.readAsStringSync(), rel, rawShadowRe),
          );
        }

        expect(
          violations,
          isEmpty,
          reason:
              'Use AppVisualTokens elevation shadow tokens (floatingShadow, '
              'popoverShadow, cardShadow, segmentShadow) instead of raw BoxShadow(...).',
        );

        expect(scanPattern('BoxShadow(blurRadius: 8)', 'a.dart', rawShadowRe), [
          'a.dart:1',
        ]);
        expect(
          scanPattern('boxShadow: tokens.popoverShadow', 'b.dart', rawShadowRe),
          isEmpty,
        );
      },
    );

    test('raw non-transparent Colors.* references are forbidden outside lib/core/theme/', () {
      final rawColorRe = RegExp(r'\bColors\.(?!transparent\b)[a-zA-Z0-9_]+');
      final violations = <String>[];
      for (final file in _dartFiles(_libDir)) {
        final rel = _relToLib(file.path);
        if (isThemeTokenDefinition(rel)) continue;
        violations.addAll(
          scanPattern(file.readAsStringSync(), rel, rawColorRe),
        );
      }

      expect(
        violations,
        isEmpty,
        reason:
            'Use AppVisualTokens color tokens (or Colors.transparent) instead '
            'of raw Colors.* overrides.',
      );

      expect(scanPattern('color: Colors.black', 'a.dart', rawColorRe), [
        'a.dart:1',
      ]);
      expect(
        scanPattern('color: Colors.transparent', 'b.dart', rawColorRe),
        isEmpty,
      );
    });

    test("literal 'monospace' fontFamily overrides are forbidden outside lib/core/platform/system_fonts.dart", () {
      final literalMonoRe = RegExp(r'''['"]monospace['"]''');
      final violations = <String>[];
      for (final file in _dartFiles(_libDir)) {
        final rel = _relToLib(file.path);
        if (isFontDefinition(rel)) continue;
        violations.addAll(
          scanPattern(file.readAsStringSync(), rel, literalMonoRe),
        );
      }

      expect(
        violations,
        isEmpty,
        reason:
            "Use buildMonoTextStyle() instead of hardcoding fontFamily: 'monospace' "
            'so user monoFontFamily preferences and CJK fallbacks remain intact.',
      );

      expect(
        scanPattern(
          "TextStyle(fontFamily: 'monospace')",
          'a.dart',
          literalMonoRe,
        ),
        ['a.dart:1'],
      );
      expect(
        scanPattern(
          'buildMonoTextStyle(fontSize: 12)',
          'b.dart',
          literalMonoRe,
        ),
        isEmpty,
      );
    });
  });

  group('BLoC event reachability guard', () {
    int findMatchingBrace(String source, int openBraceIdx) {
      final n = source.length;
      var depth = 0;
      var i = openBraceIdx;
      while (i < n) {
        final c = source[i];
        final next = i + 1 < n ? source[i + 1] : '';
        if (c == 'r' && (next == "'" || next == '"')) {
          final quote = next;
          final isTriple =
              i + 3 < n && source[i + 2] == quote && source[i + 3] == quote;
          i += isTriple ? 4 : 2;
          while (i < n) {
            if (isTriple) {
              if (i + 2 < n &&
                  source[i] == quote &&
                  source[i + 1] == quote &&
                  source[i + 2] == quote) {
                i += 3;
                break;
              }
            } else if (source[i] == quote) {
              i++;
              break;
            }
            i++;
          }
          continue;
        }
        if (c == "'" || c == '"') {
          final quote = c;
          final isTriple =
              i + 2 < n && source[i + 1] == quote && source[i + 2] == quote;
          i += isTriple ? 3 : 1;
          while (i < n) {
            if (source[i] == r'\' && i + 1 < n) {
              i += 2;
              continue;
            }
            if (isTriple) {
              if (i + 2 < n &&
                  source[i] == quote &&
                  source[i + 1] == quote &&
                  source[i + 2] == quote) {
                i += 3;
                break;
              }
            } else if (source[i] == quote) {
              i++;
              break;
            }
            i++;
          }
          continue;
        }
        if (c == '{') {
          depth++;
        } else if (c == '}') {
          depth--;
          if (depth == 0) return i;
        }
        i++;
      }
      return n - 1;
    }

    List<String> findOrphanedBlocEvents(Map<String, String> libSources) {
      final strippedByRel = <String, String>{
        for (final entry in libSources.entries)
          entry.key: stripDartComments(entry.value),
      };
      final stateFileRe = RegExp(r'^features/[^/]+/state/.*\.dart$');
      final eventDeclRe = RegExp(
        r'\bfinal\s+class\s+([A-Za-z0-9_]+)\s+extends\s+[A-Za-z0-9_]+Event\b',
      );
      final violations = <String>[];

      for (final entry in strippedByRel.entries) {
        final declRel = entry.key;
        if (!stateFileRe.hasMatch(declRel)) continue;
        final declSource = entry.value;

        for (final m in eventDeclRe.allMatches(declSource)) {
          final eventName = m.group(1)!;
          final openBrace = declSource.indexOf('{', m.end);
          final closeBrace = openBrace >= 0
              ? findMatchingBrace(declSource, openBrace)
              : m.end;
          final declWithoutClass =
              declSource.substring(0, m.start) +
              declSource.substring(closeBrace + 1);
          final invRe = RegExp(
            '\\b${RegExp.escape(eventName)}(?:\\.[A-Za-z0-9_]+)?\\s*\\(',
          );

          var hasCaller = invRe.hasMatch(declWithoutClass);
          if (!hasCaller) {
            for (final other in strippedByRel.entries) {
              if (other.key == declRel) continue;
              if (invRe.hasMatch(other.value)) {
                hasCaller = true;
                break;
              }
            }
          }
          if (!hasCaller) {
            violations.add('$declRel: $eventName');
          }
        }
      }
      violations.sort();
      return violations;
    }

    test('every final BLoC Event subclass in lib/features/*/state/ has a production constructor call in lib/', () {
      final libSources = <String, String>{
        for (final file in _dartFiles(_libDir))
          _relToLib(file.path): file.readAsStringSync(),
      };
      final violations = findOrphanedBlocEvents(libSources);

      expect(
        violations,
        isEmpty,
        reason:
            'Every final class <Name> extends <Domain>Event in '
            'lib/features/*/state/ must have at least one constructor '
            'invocation in lib/ outside its class declaration and on<Event> '
            'registration. Remove dead events and their handlers.',
      );

      // Negative self-check: orphaned event (even when registered with
      // on<Event> or mentioned inside comments) must be flagged.
      expect(
        findOrphanedBlocEvents({
          'features/demo/state/demo_bloc.dart': '''
sealed class DemoEvent {}
final class DemoOrphanedEvent extends DemoEvent {
  const DemoOrphanedEvent();
}
class DemoBloc {
  DemoBloc() {
    on<DemoOrphanedEvent>(_onOrphaned);
    // DemoOrphanedEvent() in a comment does not count.
  }
}
''',
        }),
        ['features/demo/state/demo_bloc.dart: DemoOrphanedEvent'],
      );

      // Positive self-check: internal event instantiated inside its own
      // BLoC file (including across multiple lines) passes cleanly.
      expect(
        findOrphanedBlocEvents({
          'features/demo/state/demo_bloc.dart': '''
sealed class DemoEvent {}
final class _DemoInternalEvent extends DemoEvent {
  final String label;
  const _DemoInternalEvent({this.label = '{ok}'});
}
final class DemoExternalEvent extends DemoEvent {
  const DemoExternalEvent();
}
class DemoBloc {
  DemoBloc() {
    on<_DemoInternalEvent>(_onInternal);
    on<DemoExternalEvent>(_onExternal);
  }
  void trigger() {
    add(
      const _DemoInternalEvent(label: 'run'),
    );
  }
}
''',
          'features/demo/ui/demo_view.dart': '''
void onTap(dynamic bloc) {
  bloc.add(const DemoExternalEvent());
}
''',
        }),
        isEmpty,
      );
    });
  });

  group('Preview & split-pane accessibility guardrails', () {
    int lineOfOffset(String s, int offset) =>
        '\n'.allMatches(s.substring(0, offset)).length + 1;

    List<String> scanUnnamedIframes(String source, String rel) {
      final cleaned = stripDartComments(source);
      final iframeRe = RegExp(r'\bHTMLIFrameElement\s*\(\s*\)');
      final hasTitleRe = RegExp(
        r'''(?:\.{1,2}\s*title\s*=|setAttribute\s*\(\s*['"]title['"])''',
      );
      final hasAriaLabelRe = RegExp(
        r'''(?:setAttribute\s*\(\s*['"]aria-label['"]|\.{1,2}\s*ariaLabel\s*=)''',
      );
      final violations = <String>[];
      for (final m in iframeRe.allMatches(cleaned)) {
        final stmtEnd = cleaned.indexOf(';', m.end);
        final slice = cleaned.substring(
          m.start,
          stmtEnd >= 0 ? stmtEnd + 1 : cleaned.length,
        );
        if (!hasTitleRe.hasMatch(slice) || !hasAriaLabelRe.hasMatch(slice)) {
          violations.add('$rel:${lineOfOffset(cleaned, m.start)}');
        }
      }
      return violations;
    }

    test('HTMLIFrameElement() in lib/ must set both title and aria-label (WCAG 2.2 SC 2.4.1 & SC 4.1.2)', () {
      final violations = <String>[];
      for (final file in _dartFiles(_libDir)) {
        final rel = _relToLib(file.path);
        violations.addAll(scanUnnamedIframes(file.readAsStringSync(), rel));
      }

      expect(
        violations,
        isEmpty,
        reason:
            'Every HTMLIFrameElement() must set both title and aria-label so '
            'screen readers can identify and bypass embedded frames.',
      );

      // Negative self-checks.
      expect(
        scanUnnamedIframes(
          "final f = web.HTMLIFrameElement()..src = 'http://localhost:3000';",
          'a.dart',
        ),
        ['a.dart:1'],
      );
      expect(
        scanUnnamedIframes(
          "final f = web.HTMLIFrameElement()..src = url..title = 'Preview';",
          'b.dart',
        ),
        ['b.dart:1'],
      );
      expect(
        scanUnnamedIframes(
          "final f = web.HTMLIFrameElement()..src = url..setAttribute('aria-label', 'Preview');",
          'c.dart',
        ),
        ['c.dart:1'],
      );
      expect(
        scanUnnamedIframes(
          "final f = web.HTMLIFrameElement()..src = url; // ..title = 'x' ..setAttribute('aria-label', 'x')",
          'd.dart',
        ),
        ['d.dart:1'],
      );

      // Positive self-check.
      expect(
        scanUnnamedIframes(
          "final f = web.HTMLIFrameElement()..src = url..title = label..setAttribute('aria-label', label);",
          'e.dart',
        ),
        isEmpty,
      );
    });

    List<String> scanDragOnlyFocusableControls(String source, String rel) {
      final cleaned = stripDartComments(source);
      final callRe = RegExp(r'\bFocusableInteractiveControl\s*\(');
      final dragHandlerRe = RegExp(
        r'\b(?:onVerticalDragUpdate|onHorizontalDragUpdate|onPanUpdate)\s*:\s*(?!null\b)',
      );
      final nullOnTapRe = RegExp(r'\bonTap\s*:\s*null\b');
      final nonNullTapUpRe = RegExp(r'\bonTapUp\s*:\s*(?!null\b)');
      final violations = <String>[];
      for (final m in callRe.allMatches(cleaned)) {
        var i = m.end;
        var depth = 1;
        while (i < cleaned.length && depth > 0) {
          final ch = cleaned[i];
          if (ch == '(') {
            depth++;
          } else if (ch == ')') {
            depth--;
          }
          i++;
        }
        final argSlice = cleaned.substring(
          m.end,
          depth == 0 ? i - 1 : cleaned.length,
        );
        if (dragHandlerRe.hasMatch(argSlice) &&
            nullOnTapRe.hasMatch(argSlice) &&
            !nonNullTapUpRe.hasMatch(argSlice)) {
          violations.add('$rel:${lineOfOffset(cleaned, m.start)}');
        }
      }
      return violations;
    }

    test('FocusableInteractiveControl drag handlers in lib/ never set onTap: null (WCAG 2.2 SC 2.5.7)', () {
      final violations = <String>[];
      for (final file in _dartFiles(_libDir)) {
        final rel = _relToLib(file.path);
        violations.addAll(
          scanDragOnlyFocusableControls(file.readAsStringSync(), rel),
        );
      }

      expect(
        violations,
        isEmpty,
        reason:
            'Drag-resizable handles must provide a single-pointer alternative '
            '(such as AccessiblePaneResizeHandle or non-null onTapUp) instead of setting onTap: null.',
      );

      // Negative self-check.
      expect(
        scanDragOnlyFocusableControls('''
FocusableInteractiveControl(
  onTap: null,
  onVerticalDragUpdate: (d) => resize(d),
  child: const SizedBox(),
)
''', 'a.dart'),
        ['a.dart:1'],
      );

      // Positive self-checks: non-null onTap or onTapUp with drag, or onTap: null without drag.
      expect(
        scanDragOnlyFocusableControls('''
FocusableInteractiveControl(
  onTap: () => openMenu(),
  onVerticalDragUpdate: (d) => resize(d),
  child: const SizedBox(),
)
''', 'b.dart'),
        isEmpty,
      );
      expect(
        scanDragOnlyFocusableControls('''
FocusableInteractiveControl(
  onTap: null,
  onTapUp: (d) => jumpTo(d),
  onVerticalDragUpdate: (d) => scroll(d),
  child: const SizedBox(),
)
''', 'b2.dart'),
        isEmpty,
      );
      expect(
        scanDragOnlyFocusableControls('''
FocusableInteractiveControl(
  onTap: null,
  child: const SizedBox(),
)
''', 'c.dart'),
        isEmpty,
      );
    });
  });

  test('raw SaPopover/SaMenu/FPopover/FPopoverMenu calls are banned outside core/widgets/accessible_popover.dart', () {
    // Temporary allowlist: Preview tab accessibility work is tracked
    // separately (see non-goals).
    const allowedFiles = <String>{
      'core/widgets/accessible_popover.dart',
      'features/preview/ui/dev_servers_popover.dart',
    };
    final rawPopoverRe = RegExp(
      r'\b(?:SaPopover|SaMenu|FPopover|FPopoverMenu)\s*\(',
    );

    String stripLineComments(String source) {
      return source
          .split('\n')
          .map((l) => l.trimLeft().startsWith('//') ? '' : l)
          .join('\n');
    }

    List<String> findViolations(String source, String rel) {
      if (allowedFiles.contains(rel)) return const [];
      final cleanedLines = stripLineComments(source).split('\n');
      final found = <String>[];
      for (var i = 0; i < cleanedLines.length; i++) {
        final line = cleanedLines[i];
        if (line.isEmpty) continue;
        final match = rawPopoverRe.firstMatch(line);
        if (match != null) {
          final symbol = match.group(0)!.replaceAll(RegExp(r'\s*\($'), '');
          found.add('$rel:${i + 1} ($symbol)');
        }
      }
      return found;
    }

    final violations = <String>[];
    for (final file in _dartFiles(_libDir)) {
      final rel = _relToLib(file.path);
      violations.addAll(findViolations(file.readAsStringSync(), rel));
    }

    expect(
      violations,
      isEmpty,
      reason:
          'Use AccessiblePopover or AccessiblePopoverMenu from '
          'core/widgets/accessible_popover.dart instead of raw SaPopover, '
          'SaMenu, FPopover, or FPopoverMenu so every trigger exposes '
          'programmatic expanded semantics (WCAG 2.2 SC 4.1.2) and restores '
          'keyboard focus on Escape (WCAG 2.2 SC 2.4.3).',
    );

    // Self-checks: verify raw calls are caught, shared wrappers and
    // allowlisted files pass, and comments are ignored.
    expect(
      findViolations(
        'SaPopover(triggerBuilder: (_, _, _) => const SizedBox(), contentBuilder: (_, _) => const SizedBox())\n'
            'SaMenu(triggerBuilder: (_, _, _) => const SizedBox())\n'
            'FPopover(child: const SizedBox())\n'
            'FPopoverMenu(child: const SizedBox())',
        'features/example/ui/raw_popover.dart',
      ),
      [
        'features/example/ui/raw_popover.dart:1 (SaPopover)',
        'features/example/ui/raw_popover.dart:2 (SaMenu)',
        'features/example/ui/raw_popover.dart:3 (FPopover)',
        'features/example/ui/raw_popover.dart:4 (FPopoverMenu)',
      ],
    );
    expect(
      findViolations(
        '// SaPopover( and SaMenu( in comments do not count.\n'
            'AccessiblePopover(triggerBuilder: (_, _, _, _) => const SizedBox(), contentBuilder: (_, _) => const SizedBox())\n'
            'AccessiblePopoverMenu(triggerBuilder: (_, _, _, _) => const SizedBox())',
        'features/example/ui/accessible_popover_usage.dart',
      ),
      isEmpty,
    );
    expect(
      findViolations(
        'SaPopover(triggerBuilder: (_, _, _) => const SizedBox(), contentBuilder: (_, _) => const SizedBox())',
        'core/widgets/accessible_popover.dart',
      ),
      isEmpty,
    );
    expect(
      findViolations(
        'SaPopover(triggerBuilder: (_, _, _) => const SizedBox(), contentBuilder: (_, _) => const SizedBox())',
        'features/preview/ui/dev_servers_popover.dart',
      ),
      isEmpty,
    );
  });
}
