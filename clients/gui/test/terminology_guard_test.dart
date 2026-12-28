// Static terminology guard:
// - Scans rendered string literals under `lib/features/*/ui/`,
//   `lib/features/*/state/*_search_query.dart`, and `lib/core/widgets/` and
//   fails on raw backend jargon (`Router`, `Worker`, `Solo`, `Effect`, `Outbox`,
//   `scopeId`, `supersede`, `PlanSession`, `Journal`, `Hooks`, `Hook ID`)
//   or untranslated English queue states (`pending`, `retrying`, `dead`).
// - Excludes comments, `import`/`export`/`part` directives, `Key(...)`
//   selectors, `debugPrint`/`print`/`log`/`assert` calls, internal keys
//   (e.g. `shell.scroll.router`, `router:${...}`), and bare lowercase protocol
//   tokens outside text/tooltip widgets.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

final Directory _libDir = Directory('lib');

final RegExp _bannedTermsRe = RegExp(
  r'\b(?:Router|Worker|Solo|Effect|Outbox|scopeId|supersede|PlanSession|Journal|Hook\s+ID)\b',
  caseSensitive: false,
);

final RegExp _bannedCaseSensitiveTermsRe = RegExp(r'\bHooks\b');

final RegExp _bareLowercaseBannedTokenRe = RegExp(
  r'^(?:router|worker|solo|effect|outbox)$',
);

final RegExp _internalKeyRe = RegExp(
  r'^(?:[a-z][a-z0-9_]*(?:\.[a-z0-9_]+)+|[a-z][a-z0-9_]*:)$',
);

final RegExp _queueStateRe = RegExp(
  r'\b(?:pending|retrying|dead)\b',
  caseSensitive: false,
);

final RegExp _bareQueueTokenRe = RegExp(
  r'^(?:pending|retrying|dead)$',
  caseSensitive: false,
);

final RegExp _directiveLineRe = RegExp(r'^\s*(?:import|export|part)\s+');

const Set<String> _keyCtorNames = {
  'Key',
  'ValueKey',
  'ObjectKey',
  'GlobalObjectKey',
};

const Set<String> _logCallNames = {'debugPrint', 'print', 'log', 'assert'};

const Set<String> _textWidgetNames = {
  'Text',
  'SelectableText',
  'Tooltip',
  'AppTooltip',
};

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

String? _featureLayer(String rel) {
  final parts = rel.split('/');
  if (parts.length < 4 || parts[0] != 'features') return null;
  return parts[2];
}

class _CallFrame {
  final String? name;
  final bool isMethodCall;

  const _CallFrame({required this.name, required this.isMethodCall});
}

class _StringLiteral {
  final int line;
  final int startOffset;
  final int endOffset;
  final String staticText;
  final List<_CallFrame> callStack;

  const _StringLiteral({
    required this.line,
    required this.startOffset,
    required this.endOffset,
    required this.staticText,
    required this.callStack,
  });
}

bool _isIdentChar(String ch) {
  final code = ch.codeUnitAt(0);
  return (code >= 48 && code <= 57) || // 0-9
      (code >= 65 && code <= 90) || // A-Z
      (code >= 97 && code <= 122) || // a-z
      code == 95 || // _
      code == 36; // $
}

bool _isWhitespace(String ch) =>
    ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r';

_CallFrame _callFrameBeforeParen(String source, int parenOffset) {
  var j = parenOffset - 1;
  while (j >= 0 && _isWhitespace(source[j])) {
    j--;
  }
  // Skip generic type argument list like ValueKey<String>(...)
  if (j >= 0 && source[j] == '>') {
    var angleDepth = 1;
    j--;
    while (j >= 0 && angleDepth > 0) {
      if (source[j] == '>') {
        angleDepth++;
      } else if (source[j] == '<') {
        angleDepth--;
      }
      j--;
    }
    while (j >= 0 && _isWhitespace(source[j])) {
      j--;
    }
  }
  final identEnd = j + 1;
  while (j >= 0 && _isIdentChar(source[j])) {
    j--;
  }
  final identStart = j + 1;
  if (identStart >= identEnd) {
    return const _CallFrame(name: null, isMethodCall: false);
  }
  final name = source.substring(identStart, identEnd);
  final isMethodCall = identStart > 0 && source[identStart - 1] == '.';
  return _CallFrame(name: name, isMethodCall: isMethodCall);
}

bool _isComparisonOperand(String source, int startOffset, int endOffset) {
  var prev = startOffset - 1;
  while (prev >= 0 && _isWhitespace(source[prev])) {
    prev--;
  }
  if (prev >= 1) {
    final op = source.substring(prev - 1, prev + 1);
    if (op == '==' || op == '!=') return true;
  }

  var next = endOffset;
  while (next < source.length && _isWhitespace(source[next])) {
    next++;
  }
  if (next + 1 < source.length) {
    final op = source.substring(next, next + 2);
    if (op == '==' || op == '!=' || op == '=>') return true;
  }
  return false;
}

/// Extracts string literals from Dart [source], skipping line/block comments
/// and recursively scanning `${...}` interpolation expressions so nested
/// string literals are also inspected while tracking quotes and brace depth.
List<_StringLiteral> _extractStringLiterals(String source) {
  final out = <_StringLiteral>[];
  final callStack = <_CallFrame>[];
  final len = source.length;
  var i = 0;
  var line = 1;

  void scan({required bool stopAtCloseBrace}) {
    var braceDepth = 0;
    while (i < len) {
      final ch = source[i];
      if (stopAtCloseBrace) {
        if (ch == '{') {
          braceDepth++;
          i++;
          continue;
        }
        if (ch == '}') {
          if (braceDepth == 0) {
            i++;
            return;
          }
          braceDepth--;
          i++;
          continue;
        }
      }

      if (ch == '\n') {
        line++;
        i++;
        continue;
      }

      // Line comment
      if (ch == '/' && i + 1 < len && source[i + 1] == '/') {
        i += 2;
        while (i < len && source[i] != '\n') {
          i++;
        }
        continue;
      }

      // Block comment (supports nesting per Dart grammar)
      if (ch == '/' && i + 1 < len && source[i + 1] == '*') {
        i += 2;
        var depth = 1;
        while (i < len && depth > 0) {
          if (source[i] == '\n') {
            line++;
            i++;
          } else if (source[i] == '/' && i + 1 < len && source[i + 1] == '*') {
            depth++;
            i += 2;
          } else if (source[i] == '*' && i + 1 < len && source[i + 1] == '/') {
            depth--;
            i += 2;
          } else {
            i++;
          }
        }
        continue;
      }

      if (ch == '(') {
        callStack.add(_callFrameBeforeParen(source, i));
        i++;
        continue;
      }

      if (ch == ')') {
        if (callStack.isNotEmpty) {
          callStack.removeLast();
        }
        i++;
        continue;
      }

      // Raw string prefix: r'...' / r"..." / r'''...''' / r"""..."""
      var isRaw = false;
      var quoteStart = i;
      if (ch == 'r' &&
          i + 1 < len &&
          (source[i + 1] == "'" || source[i + 1] == '"') &&
          (i == 0 || !_isIdentChar(source[i - 1]))) {
        isRaw = true;
        quoteStart = i + 1;
      }

      if (source[quoteStart] == "'" || source[quoteStart] == '"') {
        final quote = source[quoteStart];
        final isTriple =
            quoteStart + 2 < len &&
            source[quoteStart + 1] == quote &&
            source[quoteStart + 2] == quote;
        final startOffset = i;
        final startLine = line;
        final stackSnapshot = List<_CallFrame>.of(callStack);
        i = quoteStart + (isTriple ? 3 : 1);

        final buf = StringBuffer();
        while (i < len) {
          final c = source[i];
          if (c == '\n') {
            line++;
            if (!isTriple) {
              i++;
              break;
            }
            buf.write(c);
            i++;
            continue;
          }

          if (isTriple) {
            if (c == quote &&
                i + 2 < len &&
                source[i + 1] == quote &&
                source[i + 2] == quote) {
              i += 3;
              break;
            }
          } else if (c == quote) {
            i++;
            break;
          }

          if (!isRaw && c == '\\' && i + 1 < len) {
            if (source[i + 1] == '\n') line++;
            buf.write(source[i + 1]);
            i += 2;
            continue;
          }

          // Recursively scan interpolation expressions in non-raw strings.
          if (!isRaw && c == r'$' && i + 1 < len) {
            final next = source[i + 1];
            if (next == '{') {
              i += 2;
              scan(stopAtCloseBrace: true);
              buf.write(' ');
              continue;
            } else if (RegExp(r'[A-Za-z_]').hasMatch(next)) {
              i += 2;
              while (i < len && RegExp(r'[A-Za-z0-9_]').hasMatch(source[i])) {
                i++;
              }
              buf.write(' ');
              continue;
            }
          }

          buf.write(c);
          i++;
        }

        out.add(
          _StringLiteral(
            line: startLine,
            startOffset: startOffset,
            endOffset: i,
            staticText: buf.toString(),
            callStack: stackSnapshot,
          ),
        );
        continue;
      }

      i++;
    }
  }

  scan(stopAtCloseBrace: false);
  return out;
}

bool _isInsideExcludedCall(List<_CallFrame> callStack) {
  for (final frame in callStack) {
    final name = frame.name;
    if (name == null) continue;
    if (_keyCtorNames.contains(name)) return true;
    if (!frame.isMethodCall && _logCallNames.contains(name)) return true;
  }
  return false;
}

bool _isInsideTextWidgetCall(List<_CallFrame> callStack) {
  for (var idx = callStack.length - 1; idx >= 0; idx--) {
    final name = callStack[idx].name;
    if (name == null) continue;
    return _textWidgetNames.contains(name);
  }
  return false;
}

/// Scans a single Dart UI file [source] and returns human-readable violation
/// messages for any rendered string literal containing banned backend terms.
List<String> scanUiTerminologyViolations(
  String source, {
  required String filePath,
}) {
  final violations = <String>[];
  for (final lit in _extractStringLiterals(source)) {
    final text = lit.staticText;
    final trimmed = text.trim();
    if (trimmed.isEmpty) continue;

    final lineStart = source.lastIndexOf(
      '\n',
      lit.startOffset > 0 ? lit.startOffset - 1 : 0,
    );
    final linePrefix = source.substring(lineStart + 1, lit.startOffset);
    if (_directiveLineRe.hasMatch(linePrefix)) continue;

    if (_isInsideExcludedCall(lit.callStack)) continue;

    final inTextWidget = _isInsideTextWidgetCall(lit.callStack);
    final isComparison = _isComparisonOperand(
      source,
      lit.startOffset,
      lit.endOffset,
    );

    final bannedMatch =
        _bannedTermsRe.firstMatch(text) ??
        _bannedCaseSensitiveTermsRe.firstMatch(text);
    if (bannedMatch != null) {
      final isBareLowercase = _bareLowercaseBannedTokenRe.hasMatch(trimmed);
      final isInternalKey = _internalKeyRe.hasMatch(trimmed);
      if ((!isBareLowercase && !isInternalKey) ||
          (inTextWidget && !isComparison)) {
        violations.add(
          '$filePath:${lit.line} banned term "${bannedMatch.group(0)}" in "$text"',
        );
      }
      continue;
    }

    final queueMatch = _queueStateRe.firstMatch(text);
    if (queueMatch != null) {
      final isBareToken = _bareQueueTokenRe.hasMatch(trimmed);
      final isInternalKey = _internalKeyRe.hasMatch(trimmed);
      if ((!isBareToken && !isInternalKey) || (inTextWidget && !isComparison)) {
        violations.add(
          '$filePath:${lit.line} untranslated queue state "${queueMatch.group(0)}" in "$text"',
        );
      }
    }
  }
  return violations;
}

void main() {
  test('features/*/ui/, features/*/state/*_search_query.dart, and core/widgets/ string literals never expose raw backend jargon or English queue states', () {
    final violations = <String>[];
    for (final file in _dartFiles(Directory('${_libDir.path}/features'))) {
      final rel = _relToLib(file.path);
      final layer = _featureLayer(rel);
      final isUi = layer == 'ui';
      final isSearchQuery =
          layer == 'state' && rel.endsWith('_search_query.dart');
      if (!isUi && !isSearchQuery) continue;
      violations.addAll(
        scanUiTerminologyViolations(file.readAsStringSync(), filePath: rel),
      );
    }
    for (final file in _dartFiles(Directory('${_libDir.path}/core/widgets'))) {
      final rel = _relToLib(file.path);
      violations.addAll(
        scanUiTerminologyViolations(file.readAsStringSync(), filePath: rel),
      );
    }
    expect(
      violations,
      isEmpty,
      reason: 'Use centralized Chinese labels from lib/core/ui_labels.dart instead of raw backend terms.',
    );
  });

  group('scanUiTerminologyViolations self-tests', () {
    test('rejects injected literals containing banned backend jargon, untranslated hook/journal labels, or English queue states', () {
      const samples = <String, String>{
        'Router': "Widget build() => const Text('Router 已答复');",
        'Worker': "Widget build() => const Text('Worker 实时动态');",
        'Worker in search schema':
            "const desc = '全局 / 项目 / 角色 / 计划 / Worker / 历史定论';",
        'Solo': "Widget build() => const Text('角色直接执行（Solo）');",
        'Effect': "Widget build() => const Text('Effect 队列监控');",
        'Outbox': "Widget build() => const Text('Outbox 队列监控');",
        'scopeId': "Widget build() => const Text('目标 scopeId');",
        'supersede': "const msg = '将覆盖（supersede）同作用域的现有记忆';",
        'PlanSession': "Widget build() => const Text('可由 PlanSession 自动登记');",
        'Journal': "Widget build() => const Text('全局事件流 (Journal)');",
        'Hooks': "const nav = (label: 'Hooks');",
        'Hook ID': "Widget build() => const Text('Hook ID');",
        'lowercase worker tooltip': r"Widget build(String what, String label) => AppTooltip(message: '$what worker：$label', child: const SizedBox());",
        'bare lowercase worker in Text':
            "Widget build() => const Text('worker');",
        'nested string inside interpolation':
            r"Widget build(bool ok) => Text('状态：${ok ? 'Worker' : '执行器'}');",
        'nested string with braces and escaped quotes inside interpolation': r"""Widget build(bool ok) => Text('x ${ok ? 'it\'s } Worker' : r"}"}');""",
        'nested raw string with brace before banned literal in interpolation': r"""Widget build(bool ok) => Text('x ${ok ? r'}' : "outbox 监控"}');""",
        'queue states':
            "Widget build() => Text('pending \$a · retrying \$b · dead \$c');",
        'bare Text queue state': "Widget build() => const Text('retrying');",
        'conditional Text queue states':
            "Widget build(bool d) => Text(d ? 'dead' : 'pending');",
        'conditional SelectableText queue states': "Widget build(bool r) => SelectableText(r ? 'retrying' : 'pending');",
      };

      for (final entry in samples.entries) {
        final violations = scanUiTerminologyViolations(
          entry.value,
          filePath: 'synthetic_${entry.key}.dart',
        );
        expect(
          violations,
          isNotEmpty,
          reason: 'Expected guard to reject ${entry.key}',
        );
      }
    });

    test('ignores Key selectors, comments, directives, log calls, internal keys, and bare protocol comparisons', () {
      const safeSource = r'''
import 'package:superagent_gui/features/tickets/ui/detail/worker_stream_tab.dart';
// Router Worker Solo Effect Outbox pending retrying dead
/* Multi-line Router / Worker / Solo / Effect / Outbox comment */
const _slotId = 'shell.scroll.router';
const _quickFilterId = 'is.pending';
const _collabLabels = {'solo': '独立完成', 'worker': '执行器'};
Widget build(String status, String author, String workerId, String requestId) {
  assert(
    workerId.isNotEmpty,
    'The tile meta row overflowed: narrower '
    'than its avatar, worker chip, and plan icon.',
  );
  debugPrint('Worker $workerId Effect Outbox Router Solo');
  final isPending = status == 'pending' || status == 'retrying' || status == 'dead';
  final isRouter = author == 'router' && status != 'solo';
  final scopeKey = 'router:$requestId';
  final label = switch (status) {
    'pending' => '待处理',
    'retrying' => '重试中',
    'dead' => '已失败',
    'worker' => '执行器',
    'superseded' => '已覆盖',
    _ => '其他',
  };
  const configFileHint = '配置保存在 hooks.yaml，上下文见 SA_HOOK_CONTEXT_FILE。';
  return Column(
    key: Key('shell.inspector.runEffects.$workerId'),
    children: [
      Text(status == 'pending' ? '待处理' : '主会话 · 执行器：$workerId ($label, $isPending, $isRouter, $_slotId, $_quickFilterId, $scopeKey, $_collabLabels, $configFileHint)'),
    ],
  );
}
''';

      final violations = scanUiTerminologyViolations(
        safeSource,
        filePath: 'synthetic_safe.dart',
      );
      expect(violations, isEmpty);
    });
  });
}
