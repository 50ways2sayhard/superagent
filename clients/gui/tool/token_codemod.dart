// ignore_for_file: depend_on_referenced_packages, avoid_print

// Dart AST codemod for migrating raw corner radii (`BorderRadius.circular`,
// `Radius.circular`) to `AppVisualTokens.radius*` constants and literal
// `fontFamily: 'monospace'` text styles to `buildMonoTextStyle()`.
//
// Usage (from `clients/gui/`):
//   dart run tool/token_codemod.dart [--dry-run]
import 'dart:io';

import 'package:analyzer/dart/analysis/features.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

class _TextEdit {
  final int offset;
  final int end;
  final String replacement;

  const _TextEdit(this.offset, this.end, this.replacement);
}

String? _mapRadiusToken(num value) {
  if (value <= 2.0) return 'AppVisualTokens.radiusMicro';
  if (value <= 5.0) return 'AppVisualTokens.radius2xs';
  if (value <= 6.0) return 'AppVisualTokens.radiusXs';
  if (value <= 8.0) return 'AppVisualTokens.radiusSm';
  if (value <= 11.0) return 'AppVisualTokens.radiusMd';
  if (value <= 14.0) return 'AppVisualTokens.radiusLg';
  if (value <= 20.0) return 'AppVisualTokens.radiusXl';
  if (value <= 24.0) return 'AppVisualTokens.radius2xl';
  if (value >= 100.0) return 'AppVisualTokens.radiusFull';
  return null;
}

num? _numericValue(Expression expr) {
  if (expr is IntegerLiteral) return expr.value;
  if (expr is DoubleLiteral) return expr.value;
  return null;
}

bool _isMonospaceLiteral(Expression expr) {
  return expr is SimpleStringLiteral && expr.value == 'monospace';
}

String _relativeImport(String fileRelToLib, String targetRelToLib) {
  final fromParts = fileRelToLib.split('/')..removeLast();
  final toParts = targetRelToLib.split('/');
  var common = 0;
  while (common < fromParts.length &&
      common < toParts.length - 1 &&
      fromParts[common] == toParts[common]) {
    common++;
  }
  final ups = List.filled(fromParts.length - common, '..');
  final rest = toParts.sublist(common);
  return [...ups, ...rest].join('/');
}

class _CodemodVisitor extends RecursiveAstVisitor<void> {
  final String source;
  final List<_TextEdit> edits = [];
  bool needsVisualTokensImport = false;
  bool needsSystemFontsImport = false;

  _CodemodVisitor(this.source);

  void _rewriteRadiusArg(Expression arg) {
    final directNum = _numericValue(arg);
    if (directNum != null) {
      final token = _mapRadiusToken(directNum);
      if (token != null) {
        edits.add(_TextEdit(arg.offset, arg.end, token));
        needsVisualTokensImport = true;
      }
      return;
    }
    if (arg is ConditionalExpression) {
      final thenNum = _numericValue(arg.thenExpression);
      final elseNum = _numericValue(arg.elseExpression);
      if (thenNum != null && elseNum != null) {
        final thenToken = _mapRadiusToken(thenNum);
        final elseToken = _mapRadiusToken(elseNum);
        if (thenToken != null && elseToken != null) {
          edits.add(
            _TextEdit(
              arg.thenExpression.offset,
              arg.thenExpression.end,
              thenToken,
            ),
          );
          edits.add(
            _TextEdit(
              arg.elseExpression.offset,
              arg.elseExpression.end,
              elseToken,
            ),
          );
          needsVisualTokensImport = true;
        }
      }
    }
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final typeName = node.constructorName.type.name.lexeme;
    final ctorName = node.constructorName.name?.name;

    if ((typeName == 'BorderRadius' || typeName == 'Radius') &&
        ctorName == 'circular' &&
        node.argumentList.arguments.length == 1) {
      _rewriteRadiusArg(node.argumentList.arguments.first.argumentExpression);
      super.visitInstanceCreationExpression(node);
      return;
    }

    if (typeName == 'TextStyle' && ctorName == null) {
      final args = node.argumentList.arguments;
      NamedArgument? monoArg;
      for (final arg in args) {
        if (arg is NamedArgument &&
            arg.name.lexeme == 'fontFamily' &&
            _isMonospaceLiteral(arg.argumentExpression)) {
          monoArg = arg;
          break;
        }
      }
      if (monoArg != null) {
        final otherArgs = <String>[];
        for (final arg in args) {
          if (identical(arg, monoArg)) continue;
          otherArgs.add(source.substring(arg.offset, arg.end));
        }
        final replacement = 'buildMonoTextStyle(${otherArgs.join(', ')})';
        edits.add(_TextEdit(node.offset, node.end, replacement));
        needsSystemFontsImport = true;
        // Do not recurse into rewritten node.
        return;
      }
    }

    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final methodName = node.methodName.name;
    final target = node.target;

    // Handle BorderRadius.circular(...) / Radius.circular(...) parsed as MethodInvocation.
    if (methodName == 'circular' &&
        target is SimpleIdentifier &&
        (target.name == 'BorderRadius' || target.name == 'Radius') &&
        node.argumentList.arguments.length == 1) {
      _rewriteRadiusArg(node.argumentList.arguments.first.argumentExpression);
      super.visitMethodInvocation(node);
      return;
    }

    // Handle TextStyle(...) parsed as MethodInvocation (without explicit `new`/`const`).
    if (methodName == 'TextStyle' && target == null) {
      final args = node.argumentList.arguments;
      NamedArgument? monoArg;
      for (final arg in args) {
        if (arg is NamedArgument &&
            arg.name.lexeme == 'fontFamily' &&
            _isMonospaceLiteral(arg.argumentExpression)) {
          monoArg = arg;
          break;
        }
      }
      if (monoArg != null) {
        final otherArgs = <String>[];
        for (final arg in args) {
          if (identical(arg, monoArg)) continue;
          otherArgs.add(source.substring(arg.offset, arg.end));
        }
        final replacement = 'buildMonoTextStyle(${otherArgs.join(', ')})';
        edits.add(_TextEdit(node.offset, node.end, replacement));
        needsSystemFontsImport = true;
        return;
      }
    }

    // Handle `<style>.copyWith(fontFamily: 'monospace', ...)`.
    if (methodName == 'copyWith' && target != null) {
      final args = node.argumentList.arguments;
      NamedArgument? monoArg;
      for (final arg in args) {
        if (arg is NamedArgument &&
            arg.name.lexeme == 'fontFamily' &&
            _isMonospaceLiteral(arg.argumentExpression)) {
          monoArg = arg;
          break;
        }
      }
      if (monoArg != null) {
        final targetSrc = source.substring(target.offset, target.end);
        final otherArgs = <String>['base: $targetSrc'];
        for (final arg in args) {
          if (identical(arg, monoArg)) continue;
          otherArgs.add(source.substring(arg.offset, arg.end));
        }
        final replacement = 'buildMonoTextStyle(${otherArgs.join(', ')})';
        edits.add(_TextEdit(node.offset, node.end, replacement));
        needsSystemFontsImport = true;
        return;
      }
    }

    super.visitMethodInvocation(node);
  }
}

void main(List<String> args) {
  final dryRun = args.contains('--dry-run');
  final libDir = Directory('lib');
  if (!libDir.existsSync()) {
    stderr.writeln('Error: run this script from clients/gui/');
    exitCode = 1;
    return;
  }

  var filesChanged = 0;
  var totalEdits = 0;

  final dartFiles =
      libDir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));

  for (final file in dartFiles) {
    final rel = file.path.replaceAll('\\', '/').substring('lib/'.length);
    if (rel.startsWith('core/theme/') ||
        rel == 'core/platform/system_fonts.dart') {
      continue;
    }

    final content = file.readAsStringSync();
    final parsed = parseString(
      content: content,
      featureSet: FeatureSet.latestLanguageVersion(),
      throwIfDiagnostics: false,
    );
    final unit = parsed.unit;
    final visitor = _CodemodVisitor(content);
    unit.visitChildren(visitor);

    if (visitor.edits.isEmpty) continue;

    final edits = List<_TextEdit>.from(visitor.edits);

    // Check existing imports.
    final imports = unit.directives.whereType<ImportDirective>().toList();
    final hasVisualTokens = imports.any(
      (d) => (d.uri.stringValue ?? '').endsWith('app_visual_tokens.dart'),
    );
    final hasSystemFonts = imports.any(
      (d) => (d.uri.stringValue ?? '').endsWith('system_fonts.dart'),
    );

    final importsToAdd = <String>[];
    if (visitor.needsVisualTokensImport && !hasVisualTokens) {
      final path = _relativeImport(rel, 'core/theme/app_visual_tokens.dart');
      importsToAdd.add("import '$path';");
    }
    if (visitor.needsSystemFontsImport && !hasSystemFonts) {
      final path = _relativeImport(rel, 'core/platform/system_fonts.dart');
      importsToAdd.add("import '$path';");
    }

    if (importsToAdd.isNotEmpty) {
      final insertOffset = imports.isNotEmpty ? imports.last.end : 0;
      final prefix = imports.isNotEmpty ? '\n' : '';
      final suffix = imports.isNotEmpty ? '' : '\n';
      edits.add(
        _TextEdit(
          insertOffset,
          insertOffset,
          '$prefix${importsToAdd.join('\n')}$suffix',
        ),
      );
    }

    // Apply edits from end to start.
    edits.sort((a, b) => b.offset.compareTo(a.offset));
    var updated = content;
    for (final edit in edits) {
      updated = updated.replaceRange(edit.offset, edit.end, edit.replacement);
    }

    filesChanged++;
    totalEdits += visitor.edits.length;
    if (dryRun) {
      print('[dry-run] $rel: ${visitor.edits.length} edits');
    } else {
      file.writeAsStringSync(updated);
      print('Updated $rel: ${visitor.edits.length} edits');
    }
  }

  print(
    '${dryRun ? '[dry-run] ' : ''}Completed: $totalEdits edits across $filesChanged files.',
  );
}
