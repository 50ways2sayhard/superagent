import 'package:material_ui/material_ui.dart';

/// Lightweight regex-based syntax highlighting for read-only file previews.
///
/// Pure functions returning `TextSpan` lists per line — no parser dependency,
/// no state, and tolerant of partial/truncated input. Covers the common
/// languages in our projects (Dart/TS/JS/Python/YAML/JSON/Shell/Rust/Go/C).

/// Theme-aware palette roles for [highlightCodeLine].
class CodeHighlightPalette {
  final Color keyword;
  final Color string;
  final Color comment;
  final Color number;
  final Color builtin;

  const CodeHighlightPalette({
    required this.keyword,
    required this.string,
    required this.comment,
    required this.number,
    required this.builtin,
  });

  /// Reasonable defaults derived from a light or dark surface.
  factory CodeHighlightPalette.forBrightness(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    return CodeHighlightPalette(
      keyword: dark ? const Color(0xFFc792ea) : const Color(0xFF7c3aed),
      string: dark ? const Color(0xFFc3e88d) : const Color(0xFF166534),
      comment: dark ? const Color(0xFF828bb8) : const Color(0xFF57606a),
      number: dark ? const Color(0xFFf78c6c) : const Color(0xFFb45309),
      builtin: dark ? const Color(0xFF82aaff) : const Color(0xFF005cc5),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CodeHighlightPalette &&
          keyword == other.keyword &&
          string == other.string &&
          comment == other.comment &&
          number == other.number &&
          builtin == other.builtin;

  @override
  int get hashCode => Object.hash(keyword, string, comment, number, builtin);
}

/// Guesses the tokenizer language id from a file extension.
String detectCodeLanguage(String fileName) {
  final lower = fileName.toLowerCase();
  final dot = lower.lastIndexOf('.');
  if (dot < 0) return 'plain';
  switch (lower.substring(dot + 1)) {
    case 'dart':
      return 'dart';
    case 'ts':
    case 'tsx':
    case 'mts':
    case 'cts':
      return 'ts';
    case 'js':
    case 'jsx':
    case 'mjs':
    case 'cjs':
      return 'js';
    case 'py':
      return 'python';
    case 'yaml':
    case 'yml':
      return 'yaml';
    case 'json':
      return 'json';
    case 'sh':
    case 'bash':
    case 'zsh':
      return 'shell';
    case 'rs':
      return 'rust';
    case 'go':
      return 'go';
    case 'c':
    case 'h':
    case 'cpp':
    case 'cc':
    case 'cxx':
      return 'c';
    default:
      return 'plain';
  }
}

const _cLikeKeywords = {
  'abstract',
  'as',
  'assert',
  'async',
  'await',
  'base',
  'break',
  'case',
  'catch',
  'class',
  'const',
  'continue',
  'covariant',
  'default',
  'deferred',
  'do',
  'dynamic',
  'else',
  'enum',
  'export',
  'extends',
  'extension',
  'extern',
  'factory',
  'false',
  'final',
  'finally',
  'for',
  'from',
  'function',
  'get',
  'if',
  'implements',
  'import',
  'in',
  'interface',
  'is',
  'late',
  'let',
  'library',
  'mixin',
  'mut',
  'new',
  'null',
  'of',
  'on',
  'operator',
  'part',
  'pub',
  'required',
  'rethrow',
  'return',
  'sealed',
  'set',
  'show',
  'static',
  'struct',
  'super',
  'switch',
  'sync',
  'this',
  'throw',
  'trait',
  'true',
  'try',
  'type',
  'typedef',
  'typeof',
  'use',
  'var',
  'void',
  'while',
  'with',
  'yield',
  'impl',
  'fn',
  'match',
  'where',
  'loop',
  'move',
  'ref',
  'crate',
  'mod',
  'self',
  'Self',
  'package',
  'func',
  'go',
  'chan',
  'defer',
  'map',
  'range',
  'select',
  'fallthrough',
  'goto',
  'nil',
  'sizeof',
  'union',
  'unsigned',
  'signed',
  'register',
  'volatile',
  'inline',
  'include',
};

const _pythonKeywords = {
  'and',
  'as',
  'assert',
  'async',
  'await',
  'break',
  'class',
  'continue',
  'def',
  'del',
  'elif',
  'else',
  'except',
  'False',
  'finally',
  'for',
  'from',
  'global',
  'if',
  'import',
  'in',
  'is',
  'lambda',
  'None',
  'nonlocal',
  'not',
  'or',
  'pass',
  'raise',
  'return',
  'True',
  'try',
  'while',
  'with',
  'yield',
  'print',
  'self',
  'len',
  'str',
  'int',
  'list',
  'dict',
  'set',
  'tuple',
};

const _shellKeywords = {
  'if',
  'then',
  'else',
  'elif',
  'fi',
  'for',
  'while',
  'until',
  'do',
  'done',
  'case',
  'esac',
  'in',
  'function',
  'echo',
  'exit',
  'return',
  'local',
  'export',
  'cd',
  'source',
  'set',
  'unset',
  'shift',
  'readonly',
  'true',
  'false',
};

final _yamlKeys = RegExp(r'^\s*([A-Za-z0-9_.\-]+)\s*:');

final _word = RegExp(r'[A-Za-z_][A-Za-z0-9_]*');
final _numberPattern = RegExp(
  r'\b(0x[0-9a-fA-F]+|\d[\d_]*(\.\d+)?([eE][+-]?\d+)?)\b',
);

Set<String>? _keywordsFor(String language) {
  switch (language) {
    case 'python':
      return _pythonKeywords;
    case 'shell':
      return _shellKeywords;
    case 'yaml':
      return null; // yaml handled structurally
    case 'dart':
    case 'ts':
    case 'js':
    case 'rust':
    case 'go':
    case 'c':
    case 'json':
      return _cLikeKeywords;
    default:
      return _cLikeKeywords;
  }
}

String _commentPrefix(String language) {
  switch (language) {
    case 'python':
    case 'yaml':
    case 'shell':
      return '#';
    default:
      return '//';
  }
}

/// Highlights one line of [code] into styled spans.
///
/// The tokenizer is line-local (multi-line block comments/strings are not
/// tracked across lines — acceptable for a lightweight preview). [baseStyle]
/// supplies font family/size; colors come from [palette].
List<TextSpan> highlightCodeLine(
  String line, {
  required String language,
  required TextStyle baseStyle,
  required CodeHighlightPalette palette,
}) {
  if (line.isEmpty) return [TextSpan(text: '', style: baseStyle)];

  TextStyle colored(Color c) => baseStyle.copyWith(color: c);

  // YAML keys: `key:` at line start gets keyword color, value stays plain.
  if (language == 'yaml') {
    final m = _yamlKeys.firstMatch(line);
    final hashIdx = _unquotedHashIndex(line);
    if (m != null) {
      final keyEnd = m.end;
      final commentStart = hashIdx >= 0 && hashIdx >= keyEnd ? hashIdx : -1;
      final spans = <TextSpan>[
        TextSpan(
          text: line.substring(0, keyEnd - 1),
          style: colored(palette.keyword),
        ),
        TextSpan(text: ':', style: baseStyle),
      ];
      final rest = line.substring(keyEnd);
      if (commentStart >= 0) {
        final valuePart = line.substring(keyEnd, commentStart);
        final commentPart = line.substring(commentStart);
        spans.add(TextSpan(text: valuePart, style: baseStyle));
        spans.add(TextSpan(text: commentPart, style: colored(palette.comment)));
      } else {
        spans.add(TextSpan(text: rest, style: baseStyle));
      }
      return spans;
    }
    if (hashIdx == 0 ||
        (hashIdx > 0 && line.substring(0, hashIdx).trim().isEmpty)) {
      return [TextSpan(text: line, style: colored(palette.comment))];
    }
    return [TextSpan(text: line, style: baseStyle)];
  }

  final commentPrefix = _commentPrefix(language);
  final keywords = _keywordsFor(language) ?? const <String>{};

  final spans = <TextSpan>[];
  var i = 0;
  final n = line.length;

  void pushPlain(String text) {
    if (text.isNotEmpty) spans.add(TextSpan(text: text, style: baseStyle));
  }

  while (i < n) {
    final ch = line[i];

    // Comments.
    if (commentPrefix == '//' && ch == '/' && i + 1 < n && line[i + 1] == '/') {
      spans.add(
        TextSpan(text: line.substring(i), style: colored(palette.comment)),
      );
      break;
    }
    if (commentPrefix == '#' && ch == '#') {
      spans.add(
        TextSpan(text: line.substring(i), style: colored(palette.comment)),
      );
      break;
    }

    // Strings.
    if (ch == '"' ||
        ch == "'" ||
        (ch == '`' &&
            (language == 'ts' || language == 'js' || language == 'dart'))) {
      var j = i + 1;
      while (j < n) {
        if (line[j] == '\\') {
          j += 2;
          continue;
        }
        if (line[j] == ch) {
          j += 1;
          break;
        }
        j += 1;
      }
      spans.add(
        TextSpan(text: line.substring(i, j), style: colored(palette.string)),
      );
      i = j;
      continue;
    }

    // Words / keywords.
    final wordMatch = _word.matchAsPrefix(line, i);
    if (wordMatch != null) {
      final w = wordMatch.group(0)!;
      spans.add(
        TextSpan(
          text: w,
          style: keywords.contains(w) ? colored(palette.keyword) : baseStyle,
        ),
      );
      i = wordMatch.end;
      continue;
    }

    // Numbers.
    final numMatch = _numberPattern.matchAsPrefix(line, i);
    if (numMatch != null) {
      spans.add(
        TextSpan(text: numMatch.group(0)!, style: colored(palette.number)),
      );
      i = numMatch.end;
      continue;
    }

    pushPlain(ch);
    i += 1;
  }

  if (spans.isEmpty) return [TextSpan(text: line, style: baseStyle)];
  return spans;
}

int _unquotedHashIndex(String line) {
  var inSingle = false;
  var inDouble = false;
  for (var i = 0; i < line.length; i++) {
    final ch = line[i];
    if (ch == "'" && !inDouble) inSingle = !inSingle;
    if (ch == '"' && !inSingle) inDouble = !inDouble;
    if (ch == '#' && !inSingle && !inDouble) return i;
  }
  return -1;
}

/// Formats byte counts for file listings and preview headers.
String formatFileSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}
