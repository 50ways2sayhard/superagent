/// Strips `//` line comments and (possibly nested) `/* ... */` block comments
/// from Dart source while preserving string literals (including URLs containing
/// `://` and nested quotes inside `${...}` interpolations) and line numbers.
String stripDartComments(String source) {
  final out = StringBuffer();
  _scanDart(source, 0, out, stopAtBrace: false);
  return out.toString();
}

int _scanDart(
  String source,
  int i,
  StringBuffer out, {
  required bool stopAtBrace,
}) {
  final n = source.length;
  var braceDepth = 0;
  while (i < n) {
    final c = source[i];
    final next = i + 1 < n ? source[i + 1] : '';

    if (stopAtBrace) {
      if (c == '{') {
        braceDepth++;
        out.write(c);
        i++;
        continue;
      }
      if (c == '}') {
        out.write(c);
        i++;
        if (braceDepth == 0) {
          return i;
        }
        braceDepth--;
        continue;
      }
    }

    // Raw string literals: r'...', r"...", r'''...''', r"""...""".
    if (c == 'r' && (next == "'" || next == '"')) {
      final quote = next;
      final isTriple =
          i + 3 < n && source[i + 2] == quote && source[i + 3] == quote;
      final delimLen = isTriple ? 3 : 1;
      out.write(source.substring(i, i + 1 + delimLen));
      i += 1 + delimLen;
      while (i < n) {
        if (isTriple) {
          if (i + 2 < n &&
              source[i] == quote &&
              source[i + 1] == quote &&
              source[i + 2] == quote) {
            out.write(source.substring(i, i + 3));
            i += 3;
            break;
          }
        } else if (source[i] == quote) {
          out.write(quote);
          i++;
          break;
        }
        out.write(source[i]);
        i++;
      }
      continue;
    }

    // Standard string literals: '...', "...", '''...''', """...""".
    if (c == "'" || c == '"') {
      final quote = c;
      final isTriple =
          i + 2 < n && source[i + 1] == quote && source[i + 2] == quote;
      final delimLen = isTriple ? 3 : 1;
      out.write(source.substring(i, i + delimLen));
      i += delimLen;
      while (i < n) {
        if (source[i] == r'\' && i + 1 < n) {
          out.write(source[i]);
          out.write(source[i + 1]);
          i += 2;
          continue;
        }
        if (source[i] == r'$' && i + 1 < n && source[i + 1] == '{') {
          out.write(r'${');
          i = _scanDart(source, i + 2, out, stopAtBrace: true);
          continue;
        }
        if (isTriple) {
          if (i + 2 < n &&
              source[i] == quote &&
              source[i + 1] == quote &&
              source[i + 2] == quote) {
            out.write(source.substring(i, i + 3));
            i += 3;
            break;
          }
        } else if (source[i] == quote) {
          out.write(quote);
          i++;
          break;
        }
        out.write(source[i]);
        i++;
      }
      continue;
    }

    // Line comment: // ...
    if (c == '/' && next == '/') {
      while (i < n && source[i] != '\n') {
        out.write(' ');
        i++;
      }
      continue;
    }

    // Nested block comment: /* ... /* ... */ ... */
    if (c == '/' && next == '*') {
      out.write('  ');
      i += 2;
      var depth = 1;
      while (i < n && depth > 0) {
        if (source[i] == '/' && i + 1 < n && source[i + 1] == '*') {
          out.write('  ');
          i += 2;
          depth++;
          continue;
        }
        if (source[i] == '*' && i + 1 < n && source[i + 1] == '/') {
          out.write('  ');
          i += 2;
          depth--;
          continue;
        }
        out.write(source[i] == '\n' ? '\n' : ' ');
        i++;
      }
      continue;
    }

    out.write(c);
    i++;
  }
  return i;
}
