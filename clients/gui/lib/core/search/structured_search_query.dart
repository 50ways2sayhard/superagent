class StructuredQualifierSpec {
  final String key;
  final List<String> aliases;
  final String label;
  final String description;
  final bool showInTopLevel;
  final bool hideWhenEmptyFacets;
  final String Function(String rawValue)? displayValueFormatter;

  const StructuredQualifierSpec({
    required this.key,
    this.aliases = const [],
    required this.label,
    required this.description,
    this.showInTopLevel = true,
    this.hideWhenEmptyFacets = false,
    this.displayValueFormatter,
  });
}

class StructuredQuickFilterSpec {
  final String id;
  final String qualifierKey;
  final String value;
  final String label;
  final bool negated;

  const StructuredQuickFilterSpec({
    required this.id,
    required this.qualifierKey,
    required this.value,
    required this.label,
    this.negated = false,
  });

  String get insertText =>
      '${negated ? "-" : ""}$qualifierKey:${formatStructuredQualifierValue(value)}';
}

class StructuredFacetValue {
  final String value;
  final String label;
  final String? subtitle;
  final int count;

  const StructuredFacetValue({
    required this.value,
    required this.label,
    this.subtitle,
    required this.count,
  });
}

class StructuredSearchSchema {
  final List<StructuredQualifierSpec> qualifiers;
  final List<StructuredQuickFilterSpec> quickFilters;
  final String Function(String canonicalKey, String rawValue)? normalizeValue;

  final Map<String, StructuredQualifierSpec> _byKey;
  final Map<String, StructuredQualifierSpec> _byAlias;

  StructuredSearchSchema({
    required this.qualifiers,
    this.quickFilters = const [],
    this.normalizeValue,
  }) : _byKey = {for (final q in qualifiers) q.key.toLowerCase(): q},
       _byAlias = {
         for (final q in qualifiers) ...{
           q.key.toLowerCase(): q,
           for (final alias in q.aliases) alias.toLowerCase(): q,
         },
       };

  StructuredQualifierSpec? specForKey(String canonicalKey) =>
      _byKey[canonicalKey.toLowerCase()];

  StructuredQualifierSpec? specForAlias(String rawKey) =>
      _byAlias[rawKey.toLowerCase()];

  String normalize(String canonicalKey, String rawValue) {
    final fn = normalizeValue;
    if (fn != null) return fn(canonicalKey, rawValue);
    return rawValue.trim().toLowerCase();
  }
}

enum StructuredTokenKind { qualifier, text }

class StructuredQueryToken {
  final int start;
  final int end;
  final String rawText;
  final StructuredTokenKind kind;
  final bool negated;
  final bool isQuoted;
  final String? qualifierKey;
  final String? rawKey;
  final int? colonIndex;
  final int? valueStart;
  final String value;
  final List<String> values;
  final String term;

  const StructuredQueryToken({
    required this.start,
    required this.end,
    required this.rawText,
    required this.kind,
    required this.negated,
    required this.isQuoted,
    this.qualifierKey,
    this.rawKey,
    this.colonIndex,
    this.valueStart,
    this.value = '',
    this.values = const [],
    this.term = '',
  });

  bool get hasValue => kind == StructuredTokenKind.qualifier
      ? values.isNotEmpty
      : term.isNotEmpty;

  String get canonicalKeyName => qualifierKey ?? (rawKey ?? '');
}

bool _isWhitespaceCodeUnit(int codeUnit) =>
    codeUnit == 0x20 ||
    codeUnit == 0x09 ||
    codeUnit == 0x0A ||
    codeUnit == 0x0D ||
    codeUnit == 0x3000;

bool _isQuoteChar(String ch) => ch == '"' || ch == "'";

String _stripOuterQuotes(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';
  final first = trimmed[0];
  if (!_isQuoteChar(first)) return trimmed;
  if (trimmed.length >= 2 && trimmed[trimmed.length - 1] == first) {
    return trimmed.substring(1, trimmed.length - 1);
  }
  return trimmed.substring(1);
}

List<String> _splitQualifierValues(String rawValue) {
  if (rawValue.isEmpty) return const [];
  final out = <String>[];
  final buf = StringBuffer();
  String? quote;
  for (var i = 0; i < rawValue.length; i++) {
    final ch = rawValue[i];
    if (quote != null) {
      if (ch == quote) {
        quote = null;
      } else {
        buf.write(ch);
      }
      continue;
    }
    if (_isQuoteChar(ch) && buf.isEmpty) {
      quote = ch;
      continue;
    }
    if (ch == ',') {
      final piece = buf.toString().trim();
      if (piece.isNotEmpty) out.add(piece);
      buf.clear();
      continue;
    }
    buf.write(ch);
  }
  final tail = buf.toString().trim();
  if (tail.isNotEmpty) out.add(tail);
  return out;
}

class StructuredSearchQuery {
  final String raw;
  final List<StructuredQueryToken> tokens;
  final StructuredSearchSchema schema;

  const StructuredSearchQuery({
    required this.raw,
    required this.tokens,
    required this.schema,
  });

  factory StructuredSearchQuery.parse(
    String input,
    StructuredSearchSchema schema,
  ) {
    final tokens = <StructuredQueryToken>[];
    var i = 0;
    final len = input.length;
    while (i < len) {
      while (i < len && _isWhitespaceCodeUnit(input.codeUnitAt(i))) {
        i++;
      }
      if (i >= len) break;

      final start = i;
      String? quote;
      var seenColon = false;
      var tokenHasQuote = false;
      var prevWasDelimiter = true;

      while (i < len) {
        final ch = input[i];
        if (quote != null) {
          if (ch == quote) {
            quote = null;
            prevWasDelimiter = false;
          }
          i++;
          continue;
        }
        if (_isWhitespaceCodeUnit(input.codeUnitAt(i))) {
          break;
        }
        if (prevWasDelimiter && _isQuoteChar(ch)) {
          quote = ch;
          tokenHasQuote = true;
          prevWasDelimiter = false;
          i++;
          continue;
        }
        if (!seenColon && ch == ':') {
          seenColon = true;
          prevWasDelimiter = true;
          i++;
          continue;
        }
        if (seenColon && ch == ',') {
          prevWasDelimiter = true;
          i++;
          continue;
        }
        if (i == start && ch == '-') {
          prevWasDelimiter = true;
          i++;
          continue;
        }
        prevWasDelimiter = false;
        i++;
      }

      final end = i;
      final rawToken = input.substring(start, end);
      if (rawToken == '-') {
        tokens.add(
          StructuredQueryToken(
            start: start,
            end: end,
            rawText: rawToken,
            kind: StructuredTokenKind.text,
            negated: false,
            isQuoted: false,
            term: '',
          ),
        );
        continue;
      }

      final negated = rawToken.length > 1 && rawToken[0] == '-';
      final bodyOffset = negated ? start + 1 : start;
      final body = negated ? rawToken.substring(1) : rawToken;

      var colonPos = -1;
      for (var k = 0; k < body.length; k++) {
        final ch = body[k];
        if (_isQuoteChar(ch)) break;
        if (ch == ':') {
          colonPos = k;
          break;
        }
      }

      if (colonPos > 0) {
        final rawKey = body.substring(0, colonPos);
        final spec = schema.specForAlias(rawKey);
        if (spec != null) {
          final absColon = bodyOffset + colonPos;
          final absValueStart = absColon + 1;
          final rawVal = body.substring(colonPos + 1);
          final parsedValues = _splitQualifierValues(rawVal);
          tokens.add(
            StructuredQueryToken(
              start: start,
              end: end,
              rawText: rawToken,
              kind: StructuredTokenKind.qualifier,
              negated: negated,
              isQuoted: tokenHasQuote,
              qualifierKey: spec.key,
              rawKey: rawKey,
              colonIndex: absColon,
              valueStart: absValueStart,
              value: rawVal,
              values: parsedValues,
            ),
          );
          continue;
        }
      }

      final term = _stripOuterQuotes(body);
      tokens.add(
        StructuredQueryToken(
          start: start,
          end: end,
          rawText: rawToken,
          kind: StructuredTokenKind.text,
          negated: negated,
          isQuoted: tokenHasQuote,
          term: term,
        ),
      );
    }

    return StructuredSearchQuery(raw: input, tokens: tokens, schema: schema);
  }

  List<StructuredQueryToken> get activeQualifiers => [
    for (final t in tokens)
      if (t.kind == StructuredTokenKind.qualifier && t.hasValue) t,
  ];

  List<StructuredQueryToken> get textTokens => [
    for (final t in tokens)
      if (t.kind == StructuredTokenKind.text) t,
  ];

  bool get hasRawInput => raw.trim().isNotEmpty;

  bool get hasActiveFilters =>
      activeQualifiers.isNotEmpty ||
      tokens.any(
        (t) => t.kind == StructuredTokenKind.text && t.term.isNotEmpty,
      );

  bool get isEmpty => !hasActiveFilters;

  bool hasQualifier(String canonicalKey, {String? value, bool? negated}) {
    final targetKey = canonicalKey.toLowerCase();
    final normTargetValue = value != null
        ? schema.normalize(targetKey, value)
        : null;
    for (final t in activeQualifiers) {
      if (t.qualifierKey != targetKey) continue;
      if (negated != null && t.negated != negated) continue;
      if (normTargetValue == null) return true;
      for (final v in t.values) {
        if (schema.normalize(targetKey, v) == normTargetValue) return true;
      }
    }
    return false;
  }

  List<String> positiveValuesFor(String canonicalKey) {
    final targetKey = canonicalKey.toLowerCase();
    final out = <String>[];
    for (final t in activeQualifiers) {
      if (t.qualifierKey == targetKey && !t.negated) {
        out.addAll(t.values);
      }
    }
    return out;
  }

  bool matches({
    required bool Function(String canonicalKey, String value) matchQualifier,
    required String Function() buildHaystack,
    bool matchPositiveTextTerms = true,
  }) {
    final positiveByKey = <String, List<String>>{};
    final negatedQuals = <(String, List<String>)>[];
    final positiveTerms = <String>[];
    final negatedTerms = <String>[];

    for (final t in tokens) {
      if (!t.hasValue) continue;
      if (t.kind == StructuredTokenKind.qualifier) {
        final key = t.qualifierKey!;
        if (t.negated) {
          negatedQuals.add((key, t.values));
        } else {
          positiveByKey.putIfAbsent(key, () => <String>[]).addAll(t.values);
        }
      } else {
        final lower = t.term.toLowerCase();
        if (lower.isEmpty) continue;
        if (t.negated) {
          negatedTerms.add(lower);
        } else if (matchPositiveTextTerms) {
          positiveTerms.add(lower);
        }
      }
    }

    for (final entry in positiveByKey.entries) {
      var anyMatched = false;
      for (final val in entry.value) {
        if (matchQualifier(entry.key, val)) {
          anyMatched = true;
          break;
        }
      }
      if (!anyMatched) return false;
    }

    for (final (key, values) in negatedQuals) {
      for (final val in values) {
        if (matchQualifier(key, val)) {
          return false;
        }
      }
    }

    if (positiveTerms.isNotEmpty || negatedTerms.isNotEmpty) {
      final haystack = buildHaystack().toLowerCase();
      for (final term in positiveTerms) {
        if (!haystack.contains(term)) return false;
      }
      for (final term in negatedTerms) {
        if (haystack.contains(term)) return false;
      }
    }

    return true;
  }
}

class StructuredSearchFacets {
  final Map<String, List<StructuredFacetValue>> byKey;

  const StructuredSearchFacets({this.byKey = const {}});

  static const StructuredSearchFacets empty = StructuredSearchFacets();

  List<StructuredFacetValue> valuesFor(String canonicalKey) =>
      byKey[canonicalKey.toLowerCase()] ?? const [];

  int countFor(String canonicalKey, String value) {
    final target = value.trim().toLowerCase();
    for (final f in valuesFor(canonicalKey)) {
      if (f.value.trim().toLowerCase() == target) return f.count;
    }
    return 0;
  }

  static int compareFacets(StructuredFacetValue a, StructuredFacetValue b) {
    final byCount = b.count.compareTo(a.count);
    if (byCount != 0) return byCount;
    return a.value.toLowerCase().compareTo(b.value.toLowerCase());
  }

  static List<StructuredFacetValue> sortFacets(
    Iterable<StructuredFacetValue> items,
  ) => items.toList()..sort(compareFacets);
}

enum StructuredSuggestionMode { none, qualifiers, qualifierValues }

enum StructuredSuggestionKind { qualifier, value, quickFilter }

class StructuredSuggestion {
  final String id;
  final StructuredSuggestionKind kind;
  final String qualifierKey;
  final bool negated;
  final String insertText;
  final String title;
  final String? subtitle;
  final String? syntaxBadge;
  final int? count;
  final bool selected;
  final bool closeAfterApply;

  const StructuredSuggestion({
    required this.id,
    required this.kind,
    required this.qualifierKey,
    required this.negated,
    required this.insertText,
    required this.title,
    this.subtitle,
    this.syntaxBadge,
    this.count,
    this.selected = false,
    required this.closeAfterApply,
  });
}

class StructuredSuggestionState {
  final StructuredSuggestionMode mode;
  final String? activeQualifierKey;
  final bool negated;
  final int replaceStart;
  final int replaceEnd;
  final List<StructuredSuggestion> items;

  const StructuredSuggestionState({
    required this.mode,
    this.activeQualifierKey,
    this.negated = false,
    this.replaceStart = 0,
    this.replaceEnd = 0,
    this.items = const [],
  });

  static const StructuredSuggestionState empty = StructuredSuggestionState(
    mode: StructuredSuggestionMode.none,
  );

  bool get isEmpty => items.isEmpty;
  bool get isNotEmpty => items.isNotEmpty;
}

bool _isValueActiveInQuery(
  StructuredSearchQuery query, {
  required String qualifierKey,
  required String value,
  required bool negated,
}) => query.hasQualifier(qualifierKey, value: value, negated: negated);

List<StructuredSuggestion> _buildQualifierSuggestions(
  StructuredSearchQuery query,
  StructuredSearchSchema schema,
  StructuredSearchFacets facets, {
  required bool negated,
  String wordFilter = '',
  bool includeQuickFilters = false,
}) {
  final out = <StructuredSuggestion>[];
  final lowerWord = wordFilter.toLowerCase();
  final prefix = negated ? '-' : '';

  for (final spec in schema.qualifiers) {
    if (!spec.showInTopLevel) continue;
    if (lowerWord.isEmpty) {
      if (spec.hideWhenEmptyFacets && facets.valuesFor(spec.key).isEmpty) {
        continue;
      }
    } else {
      final matchesKey = spec.key.toLowerCase().startsWith(lowerWord);
      final matchesLabel = spec.label.contains(lowerWord);
      if (!matchesKey && !matchesLabel) continue;
    }

    out.add(
      StructuredSuggestion(
        id: 'qual.$prefix${spec.key}',
        kind: StructuredSuggestionKind.qualifier,
        qualifierKey: spec.key,
        negated: negated,
        insertText: '${spec.key}:',
        title: spec.label,
        subtitle: spec.description,
        syntaxBadge: '$prefix${spec.key}:',
        closeAfterApply: false,
      ),
    );
  }

  if (includeQuickFilters && !negated && lowerWord.isEmpty) {
    for (final qf in schema.quickFilters) {
      final count = facets.countFor(qf.qualifierKey, qf.value);
      if (count <= 0) continue;
      final active = _isValueActiveInQuery(
        query,
        qualifierKey: qf.qualifierKey,
        value: qf.value,
        negated: qf.negated,
      );
      out.add(
        StructuredSuggestion(
          id: 'quick.${qf.id}',
          kind: StructuredSuggestionKind.quickFilter,
          qualifierKey: qf.qualifierKey,
          negated: qf.negated,
          insertText: qf.insertText,
          title: qf.label,
          syntaxBadge: qf.insertText,
          count: count,
          selected: active,
          closeAfterApply: true,
        ),
      );
    }
  }

  return out;
}

StructuredSuggestionState computeStructuredSuggestions(
  String text,
  int cursorOffset,
  StructuredSearchSchema schema,
  StructuredSearchFacets facets,
) {
  final caret = cursorOffset.clamp(0, text.length);
  final query = StructuredSearchQuery.parse(text, schema);

  StructuredQueryToken? covering;
  for (final t in query.tokens) {
    if (t.start <= caret && caret <= t.end) {
      covering = t;
      break;
    }
  }

  if (covering != null &&
      covering.kind == StructuredTokenKind.qualifier &&
      covering.colonIndex != null &&
      caret > covering.colonIndex!) {
    final qualKey = covering.qualifierKey!;
    final valueStart = covering.valueStart!;

    var segStart = valueStart;
    String? quote;
    for (var i = valueStart; i < caret; i++) {
      final ch = text[i];
      if (quote != null) {
        if (ch == quote) quote = null;
        continue;
      }
      if (_isQuoteChar(ch) && i == segStart) {
        quote = ch;
        continue;
      }
      if (ch == ',') {
        segStart = i + 1;
      }
    }

    var segEnd = covering.end;
    quote = null;
    for (var i = segStart; i < covering.end; i++) {
      final ch = text[i];
      if (quote != null) {
        if (ch == quote) quote = null;
        continue;
      }
      if (_isQuoteChar(ch) && i == segStart) {
        quote = ch;
        continue;
      }
      if (ch == ',') {
        segEnd = i;
        break;
      }
    }

    final rawPrefix = _stripOuterQuotes(text.substring(segStart, caret))
        .toLowerCase();
    final rawCandidates = facets.valuesFor(qualKey);
    final prefixMatches = <StructuredFacetValue>[];
    final containsMatches = <StructuredFacetValue>[];
    for (final f in rawCandidates) {
      if (rawPrefix.isEmpty) {
        prefixMatches.add(f);
        continue;
      }
      final valLower = f.value.toLowerCase();
      final labelLower = f.label.toLowerCase();
      final subLower = f.subtitle?.toLowerCase() ?? '';
      if (valLower.startsWith(rawPrefix) || labelLower.startsWith(rawPrefix)) {
        prefixMatches.add(f);
      } else if (valLower.contains(rawPrefix) ||
          labelLower.contains(rawPrefix) ||
          subLower.contains(rawPrefix)) {
        containsMatches.add(f);
      }
    }

    final ordered = [...prefixMatches, ...containsMatches];
    final negPrefix = covering.negated ? '-' : '';
    final items = [
      for (final f in ordered)
        StructuredSuggestion(
          id: 'val.$negPrefix$qualKey.${f.value}',
          kind: StructuredSuggestionKind.value,
          qualifierKey: qualKey,
          negated: covering.negated,
          insertText: f.value,
          title: f.label,
          subtitle: f.subtitle,
          syntaxBadge: f.label != f.value ? f.value : null,
          count: f.count,
          selected: _isValueActiveInQuery(
            query,
            qualifierKey: qualKey,
            value: f.value,
            negated: covering.negated,
          ),
          closeAfterApply: true,
        ),
    ];

    if (items.isEmpty) return StructuredSuggestionState.empty;
    return StructuredSuggestionState(
      mode: StructuredSuggestionMode.qualifierValues,
      activeQualifierKey: qualKey,
      negated: covering.negated,
      replaceStart: segStart,
      replaceEnd: segEnd,
      items: items,
    );
  }

  if (covering == null) {
    final items = _buildQualifierSuggestions(
      query,
      schema,
      facets,
      negated: false,
      includeQuickFilters: true,
    );
    if (items.isEmpty) return StructuredSuggestionState.empty;
    return StructuredSuggestionState(
      mode: StructuredSuggestionMode.qualifiers,
      replaceStart: caret,
      replaceEnd: caret,
      items: items,
    );
  }

  final rawPrefix = text.substring(covering.start, caret);
  final negated = rawPrefix.startsWith('-');
  final word = negated ? rawPrefix.substring(1) : rawPrefix;
  final items = _buildQualifierSuggestions(
    query,
    schema,
    facets,
    negated: negated,
    wordFilter: word,
  );
  if (items.isEmpty) return StructuredSuggestionState.empty;
  return StructuredSuggestionState(
    mode: StructuredSuggestionMode.qualifiers,
    negated: negated,
    replaceStart: covering.start,
    replaceEnd: covering.end,
    items: items,
  );
}

String formatStructuredQualifierValue(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';
  for (var i = 0; i < trimmed.length; i++) {
    if (_isWhitespaceCodeUnit(trimmed.codeUnitAt(i))) {
      return '"$trimmed"';
    }
  }
  return trimmed;
}

String removeStructuredToken(String text, StructuredQueryToken token) {
  final start = token.start.clamp(0, text.length);
  final end = token.end.clamp(start, text.length);
  final before = text.substring(0, start).trimRight();
  final after = text.substring(end).trimLeft();
  if (before.isEmpty) return after;
  if (after.isEmpty) return before;
  return '$before $after';
}

({String text, int cursorOffset}) applyStructuredSuggestion(
  String text,
  StructuredSuggestionState state,
  StructuredSuggestion item,
  StructuredSearchSchema schema,
) {
  if (item.kind == StructuredSuggestionKind.quickFilter && item.selected) {
    final parsed = StructuredSearchQuery.parse(text, schema);
    final colonIdx = item.insertText.indexOf(':');
    final rawVal = colonIdx >= 0
        ? item.insertText.substring(colonIdx + 1)
        : item.insertText;
    final normTarget = schema.normalize(
      item.qualifierKey,
      _stripOuterQuotes(rawVal),
    );
    for (final t in parsed.activeQualifiers) {
      if (t.qualifierKey != item.qualifierKey || t.negated != item.negated) {
        continue;
      }
      final matchesVal = t.values.any(
        (v) => schema.normalize(item.qualifierKey, v) == normTarget,
      );
      if (!matchesVal) continue;
      if (t.values.length == 1) {
        final next = removeStructuredToken(text, t);
        return (text: next, cursorOffset: next.length);
      }
      final kept = t.values
          .where((v) => schema.normalize(item.qualifierKey, v) != normTarget)
          .map(formatStructuredQualifierValue)
          .join(',');
      final prefix = t.negated ? '-' : '';
      final keyText = t.rawKey ?? item.qualifierKey;
      final replacement = '$prefix$keyText:$kept';
      final next =
          '${text.substring(0, t.start)}$replacement${text.substring(t.end)}';
      return (text: next, cursorOffset: t.start + replacement.length);
    }
  }

  final replaceStart = state.replaceStart.clamp(0, text.length);
  final replaceEnd = state.replaceEnd.clamp(replaceStart, text.length);
  final before = text.substring(0, replaceStart);
  final after = text.substring(replaceEnd);

  if (item.kind == StructuredSuggestionKind.qualifier) {
    final prefix = item.negated ? '-' : '';
    final inserted = '$prefix${item.insertText}';
    final next = '$before$inserted$after';
    return (text: next, cursorOffset: before.length + inserted.length);
  }

  final formatted = item.kind == StructuredSuggestionKind.value
      ? formatStructuredQualifierValue(item.insertText)
      : item.insertText;
  final hasTrailingSpace =
      after.isNotEmpty && _isWhitespaceCodeUnit(after.codeUnitAt(0));
  final hasFollowingComma = after.startsWith(',');
  final trailing = (!hasTrailingSpace && !hasFollowingComma) ? ' ' : '';
  final next = '$before$formatted$trailing$after';
  final nextCursor =
      before.length +
      formatted.length +
      (hasTrailingSpace ? 1 : trailing.length);
  return (text: next, cursorOffset: nextCursor.clamp(0, next.length));
}
