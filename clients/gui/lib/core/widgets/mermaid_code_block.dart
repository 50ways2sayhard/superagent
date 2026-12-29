import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:forui/forui.dart';
import 'package:mermaid_core/mermaid_core.dart' as mermaid_core;
import 'package:mermaid_flutter/mermaid_flutter.dart';

import '../platform/system_fonts.dart';
import '../theme/app_visual_tokens.dart';
import 'app_icon_button.dart';
import 'focusable_interactive_control.dart';
import 'layout_primitives.dart';

/// Result of parsing and laying out a Mermaid diagram into a [mermaid_core.RenderScene].
typedef MermaidRenderResult = ({
  mermaid_core.RenderScene? scene,
  Object? error,
});

const int _maxMermaidCacheEntries = 48;
const double _minInlineScale = 0.6;
const double _maxInlineHeight = 480.0;
const double _inlinePadding = 16.0;

final LinkedHashMap<(String, mermaid_core.MermaidTheme), MermaidRenderResult>
_mermaidSceneCache =
    LinkedHashMap<(String, mermaid_core.MermaidTheme), MermaidRenderResult>();

final RegExp _yamlFrontmatterLfRe = RegExp(
  r'^\s*---[ \t]*\n[\s\S]*?\n[ \t]*---[ \t]*\n',
);
final RegExp _yamlFrontmatterRe = RegExp(
  r'^\s*---[ \t]*\r?\n[\s\S]*?\r?\n[ \t]*---[ \t]*\r?\n',
);
final RegExp _mermaidDirectiveRe = RegExp(r'%%\{[\s\S]*?\}%%');
final RegExp _flowchartHeaderRe = RegExp(r'^(?:graph|flowchart(?:-elk)?)\b');
final RegExp _htmlEntityRe = RegExp(
  r'&(?:#([0-9]+)|#[xX]([0-9A-Fa-f]+)|([A-Za-z][A-Za-z0-9]*));',
);

const Map<int, String> _codePointToNamedEntity = {
  0x22: 'quot',
  0x26: 'amp',
  0x27: 'apos',
  0x3c: 'lt',
  0x3e: 'gt',
  0xa0: 'nbsp',
};

// Matches HTML 4 + `apos` entity names decoded by `mermaid_core`'s
// `lib/src/text/label_entities.dart`.
const Set<String> _mermaidNamedEntities = {
  'apos',
  'quot',
  'amp',
  'lt',
  'gt',
  'nbsp',
  'iexcl',
  'cent',
  'pound',
  'curren',
  'yen',
  'brvbar',
  'sect',
  'uml',
  'copy',
  'ordf',
  'laquo',
  'not',
  'shy',
  'reg',
  'macr',
  'deg',
  'plusmn',
  'sup2',
  'sup3',
  'acute',
  'micro',
  'para',
  'middot',
  'cedil',
  'sup1',
  'ordm',
  'raquo',
  'frac14',
  'frac12',
  'frac34',
  'iquest',
  'Agrave',
  'Aacute',
  'Acirc',
  'Atilde',
  'Auml',
  'Aring',
  'AElig',
  'Ccedil',
  'Egrave',
  'Eacute',
  'Ecirc',
  'Euml',
  'Igrave',
  'Iacute',
  'Icirc',
  'Iuml',
  'ETH',
  'Ntilde',
  'Ograve',
  'Oacute',
  'Ocirc',
  'Otilde',
  'Ouml',
  'times',
  'Oslash',
  'Ugrave',
  'Uacute',
  'Ucirc',
  'Uuml',
  'Yacute',
  'THORN',
  'szlig',
  'agrave',
  'aacute',
  'acirc',
  'atilde',
  'auml',
  'aring',
  'aelig',
  'ccedil',
  'egrave',
  'eacute',
  'ecirc',
  'euml',
  'igrave',
  'iacute',
  'icirc',
  'iuml',
  'eth',
  'ntilde',
  'ograve',
  'oacute',
  'ocirc',
  'otilde',
  'ouml',
  'divide',
  'oslash',
  'ugrave',
  'uacute',
  'ucirc',
  'uuml',
  'yacute',
  'thorn',
  'yuml',
  'OElig',
  'oelig',
  'Scaron',
  'scaron',
  'Yuml',
  'fnof',
  'circ',
  'tilde',
  'Alpha',
  'Beta',
  'Gamma',
  'Delta',
  'Epsilon',
  'Zeta',
  'Eta',
  'Theta',
  'Iota',
  'Kappa',
  'Lambda',
  'Mu',
  'Nu',
  'Xi',
  'Omicron',
  'Pi',
  'Rho',
  'Sigma',
  'Tau',
  'Upsilon',
  'Phi',
  'Chi',
  'Psi',
  'Omega',
  'alpha',
  'beta',
  'gamma',
  'delta',
  'epsilon',
  'zeta',
  'eta',
  'theta',
  'iota',
  'kappa',
  'lambda',
  'mu',
  'nu',
  'xi',
  'omicron',
  'pi',
  'rho',
  'sigmaf',
  'sigma',
  'tau',
  'upsilon',
  'phi',
  'chi',
  'psi',
  'omega',
  'thetasym',
  'upsih',
  'piv',
  'ensp',
  'emsp',
  'thinsp',
  'zwnj',
  'zwj',
  'lrm',
  'rlm',
  'ndash',
  'mdash',
  'lsquo',
  'rsquo',
  'sbquo',
  'ldquo',
  'rdquo',
  'bdquo',
  'dagger',
  'Dagger',
  'bull',
  'hellip',
  'permil',
  'prime',
  'Prime',
  'lsaquo',
  'rsaquo',
  'oline',
  'frasl',
  'euro',
  'image',
  'weierp',
  'real',
  'trade',
  'alefsym',
  'larr',
  'uarr',
  'rarr',
  'darr',
  'harr',
  'crarr',
  'lArr',
  'uArr',
  'rArr',
  'dArr',
  'hArr',
  'forall',
  'part',
  'exist',
  'empty',
  'nabla',
  'isin',
  'notin',
  'ni',
  'prod',
  'sum',
  'minus',
  'lowast',
  'radic',
  'prop',
  'infin',
  'ang',
  'and',
  'or',
  'cap',
  'cup',
  'int',
  'there4',
  'sim',
  'cong',
  'asymp',
  'ne',
  'equiv',
  'le',
  'ge',
  'sub',
  'sup',
  'nsub',
  'sube',
  'supe',
  'oplus',
  'otimes',
  'perp',
  'sdot',
  'lceil',
  'rceil',
  'lfloor',
  'rfloor',
  'lang',
  'rang',
  'loz',
  'spades',
  'clubs',
  'hearts',
  'diams',
};

bool _isFlowchartSource(String source) {
  final firstLine = _firstMermaidContentLine(source);
  return firstLine != null && _flowchartHeaderRe.hasMatch(firstLine);
}

String? _firstMermaidContentLine(String source) {
  var text = source.replaceAll('\r\n', '\n');
  final fm = _yamlFrontmatterLfRe.firstMatch(text);
  if (fm != null) text = text.substring(fm.end);
  if (text.contains('%%{')) text = text.replaceAll(_mermaidDirectiveRe, '');
  for (final line in text.split('\n')) {
    final trimmed = line.trimLeft();
    if (trimmed.isEmpty) continue;
    if (trimmed.startsWith('%%') && !trimmed.startsWith('%%{')) continue;
    return trimmed;
  }
  return null;
}

/// Detects a concise human-readable Mermaid diagram type label from [source]
/// for screen reader descriptions (WCAG 2.2 SC 1.1.1).
String detectMermaidDiagramType(String source) {
  final firstLine = _firstMermaidContentLine(source);
  if (firstLine == null) return '图表';
  final keyword = firstLine.split(RegExp(r'\s+')).first.toLowerCase();
  if (_flowchartHeaderRe.hasMatch(firstLine)) return '流程图';
  return switch (keyword) {
    'sequencediagram' => '时序图',
    'classdiagram' || 'classdiagram-v2' => '类图',
    'statediagram' || 'statediagram-v2' => '状态图',
    'erdiagram' => '实体关系图',
    'gantt' => '甘特图',
    'pie' => '饼图',
    'gitgraph' => 'Git 提交图',
    'mindmap' => '思维导图',
    'timeline' => '时间线图',
    'journey' => '用户旅程图',
    'quadrantchart' => '象限图',
    'xychart' || 'xychart-beta' => 'XY 图表',
    'sankey' || 'sankey-beta' => '桑基图',
    'block' || 'block-beta' => '块图',
    'architecture' || 'architecture-beta' => '架构图',
    'kanban' => '看板图',
    'packet' || 'packet-beta' => '数据包图',
    'c4context' ||
    'c4container' ||
    'c4component' ||
    'c4dynamic' ||
    'c4deployment' => 'C4 架构图',
    _ => '图表',
  };
}

/// Builds a concise accessible description for a rendered Mermaid canvas,
/// identifying the diagram type and pointing screen reader users to the
/// adjacent 「查看源码」 toggle for the full text alternative.
String mermaidDiagramSemanticsLabel(String source, {bool fullscreen = false}) {
  final diagramType = detectMermaidDiagramType(source);
  if (fullscreen) {
    return 'Mermaid $diagramType（全屏预览），可通过「查看源码」按钮阅读完整 Mermaid 源码';
  }
  return 'Mermaid $diagramType，点击可放大查看，可通过「查看源码」按钮阅读完整 Mermaid 源码';
}

bool _endsMermaidEntityCode(String text, int semiIndex) {
  var i = semiIndex - 1;
  while (i >= 0) {
    final c = text.codeUnitAt(i);
    final isWord =
        (c >= 0x30 && c <= 0x39) ||
        (c >= 0x41 && c <= 0x5a) ||
        (c >= 0x61 && c <= 0x7a);
    if (!isWord) break;
    i--;
  }
  if (i < 0 || i == semiIndex - 1 || text.codeUnitAt(i) != 0x23) return false;
  final name = text.substring(i + 1, semiIndex);
  final first = name.codeUnitAt(0);
  if (first >= 0x30 && first <= 0x39) {
    for (var j = 1; j < name.length; j++) {
      final d = name.codeUnitAt(j);
      if (d < 0x30 || d > 0x39) return false;
    }
    return !(i > 0 && text.codeUnitAt(i - 1) == 0x3a);
  }
  return _mermaidNamedEntities.contains(name);
}

String _rewriteHtmlEntityMatch(Match match, {required bool precededByColon}) {
  final decimal = match.group(1);
  final hex = match.group(2);
  final named = match.group(3);
  if (named != null) {
    return _mermaidNamedEntities.contains(named) ? '#$named;' : match.group(0)!;
  }
  final codePoint = decimal != null
      ? int.tryParse(decimal)
      : int.tryParse(hex!, radix: 16);
  if (codePoint == null || codePoint <= 0 || codePoint > 0x10ffff) {
    return match.group(0)!;
  }
  final namedEquivalent = _codePointToNamedEntity[codePoint];
  if (namedEquivalent != null) {
    return '#$namedEquivalent;';
  }
  if (!precededByColon) {
    return '#$codePoint;';
  }
  return match.group(0)!;
}

String _normalizeTopLevelEntities(String text) {
  if (!text.contains('&') || !text.contains(';')) return text;
  final out = StringBuffer();
  var inQuote = false;
  for (var i = 0; i < text.length; i++) {
    final c = text.codeUnitAt(i);
    if (c == 0x22) {
      inQuote = !inQuote;
      out.writeCharCode(c);
      continue;
    }
    if (!inQuote && c == 0x26) {
      final match = _htmlEntityRe.matchAsPrefix(text, i);
      if (match != null) {
        out.write(
          _rewriteHtmlEntityMatch(
            match,
            precededByColon: i > 0 && text.codeUnitAt(i - 1) == 0x3a,
          ),
        );
        i = match.end - 1;
        continue;
      }
    }
    out.writeCharCode(c);
  }
  return out.toString();
}

bool _hasBareSemicolonOutsideQuotes(String text) {
  var inQuote = false;
  for (var i = 0; i < text.length; i++) {
    final c = text.codeUnitAt(i);
    if (c == 0x22) {
      inQuote = !inQuote;
      continue;
    }
    if (!inQuote && c == 0x3b && !_endsMermaidEntityCode(text, i)) {
      return true;
    }
  }
  return false;
}

String _replaceBareSemicolonsOutsideQuotes(String text) {
  final out = StringBuffer();
  var inQuote = false;
  for (var i = 0; i < text.length; i++) {
    final c = text.codeUnitAt(i);
    if (c == 0x22) {
      inQuote = !inQuote;
      out.writeCharCode(c);
      continue;
    }
    if (!inQuote && c == 0x3b && !_endsMermaidEntityCode(text, i)) {
      out.write('#59;');
      continue;
    }
    out.writeCharCode(c);
  }
  return out.toString();
}

/// Works around `mermaid_core` 0.8.0's flowchart statement splitter, which
/// splits at top-level `;` without tracking `|...|` edge labels or HTML
/// character references (`&lt;`, `&gt;`, `&#60;`, `&#x3c;`, ...).
///
/// Only rewrites flowchart/graph sources and leaves non-flowchart diagrams
/// untouched so parsers like `sequenceDiagram` never see `#lt;`-style tokens.
String normalizeMermaidSourceForRender(String source) {
  if (!source.contains(';') || !_isFlowchartSource(source)) return source;

  final out = StringBuffer();
  final fm = _yamlFrontmatterRe.firstMatch(source);
  final body = fm == null ? source : source.substring(fm.end);
  if (fm != null) out.write(fm.group(0));

  var depth = 0;
  var inQuote = false;
  final len = body.length;

  for (var i = 0; i < len; i++) {
    final c = body.codeUnitAt(i);
    if (!inQuote &&
        c == 0x25 &&
        i + 1 < len &&
        body.codeUnitAt(i + 1) == 0x25) {
      if (i + 2 < len && body.codeUnitAt(i + 2) == 0x7b) {
        final end = body.indexOf('}%%', i + 3);
        if (end == -1) {
          out.write(body.substring(i));
          break;
        }
        out.write(body.substring(i, end + 3));
        i = end + 2;
      } else {
        final nl = body.indexOf('\n', i + 2);
        if (nl == -1) {
          out.write(body.substring(i));
          break;
        }
        out.write(body.substring(i, nl));
        i = nl - 1;
      }
      continue;
    }

    if (inQuote) {
      if (c == 0x22) inQuote = false;
      out.writeCharCode(c);
      continue;
    }

    switch (c) {
      case 0x22: // "
        inQuote = true;
        out.writeCharCode(c);
        continue;
      case 0x5b || 0x28 || 0x7b: // [ ( {
        depth++;
        out.writeCharCode(c);
        continue;
      case 0x5d || 0x29 || 0x7d: // ] ) }
        if (depth > 0) depth--;
        out.writeCharCode(c);
        continue;
    }

    if (depth > 0) {
      out.writeCharCode(c);
      continue;
    }

    if (c == 0x7c) {
      var closeIdx = -1;
      var scanInQuote = false;
      for (var j = i + 1; j < len; j++) {
        final ch = body.codeUnitAt(j);
        if (ch == 0x0a) break;
        if (scanInQuote) {
          if (ch == 0x22) scanInQuote = false;
          continue;
        }
        if (ch == 0x22) {
          scanInQuote = true;
          continue;
        }
        if (ch == 0x25 && j + 1 < len && body.codeUnitAt(j + 1) == 0x25) {
          break;
        }
        if (ch == 0x7c) {
          closeIdx = j;
          break;
        }
      }
      if (closeIdx != -1) {
        final rawLabel = body.substring(i + 1, closeIdx);
        final normalized = _normalizeTopLevelEntities(rawLabel);
        final trimmed = rawLabel.trim();
        out.write('|');
        if (_hasBareSemicolonOutsideQuotes(normalized)) {
          if (!rawLabel.contains('"') &&
              !(trimmed.startsWith('`') && trimmed.endsWith('`'))) {
            out
              ..write('"')
              ..write(rawLabel)
              ..write('"');
          } else {
            out.write(_replaceBareSemicolonsOutsideQuotes(normalized));
          }
        } else {
          out.write(normalized);
        }
        out.write('|');
        i = closeIdx;
        continue;
      }
    } else if (c == 0x26) {
      final match = _htmlEntityRe.matchAsPrefix(body, i);
      if (match != null) {
        out.write(
          _rewriteHtmlEntityMatch(
            match,
            precededByColon: i > 0 && body.codeUnitAt(i - 1) == 0x3a,
          ),
        );
        i = match.end - 1;
        continue;
      }
    }

    out.writeCharCode(c);
  }

  return out.toString();
}

/// Returns true when a Markdown code fence info string denotes Mermaid syntax.
bool isMermaidFenceLanguage(String rawLanguage) {
  final trimmed = rawLanguage.trim();
  if (trimmed.isEmpty) return false;
  final firstToken = trimmed.split(RegExp(r'\s+')).first;
  return firstToken.toLowerCase() == 'mermaid';
}

/// Builds a CSS font-family list aligned with SuperAgent's CJK font stack so
/// [FlutterTextMeasurer] and [ScenePainter] agree on mixed CJK/Latin metrics.
String buildMermaidFontFamily() {
  String quote(String family) => family.contains(' ') ? '"$family"' : family;
  final families = <String>[
    quote(systemCjkFontFamily),
    for (final fallback in systemCjkFontFamilyFallback) quote(fallback),
    'sans-serif',
  ];
  return families.join(', ');
}

/// Builds a [mermaid_core.MermaidTheme] aligned with SuperAgent's Forui light
/// and dark [AppVisualTokens].
///
/// `background` is always opaque because `mermaid_core` uses it to fill hollow
/// UML arrows, composite state backgrounds, sequence masks, and dark-mode
/// luminance checks.
mermaid_core.MermaidTheme buildMermaidTheme(
  FThemeData fTheme, {
  AppVisualTokens? tokens,
}) {
  final isDark = fTheme.colors.brightness == Brightness.dark;
  tokens ??= isDark ? AppVisualTokens.dark : AppVisualTokens.light;
  mermaid_core.Color c(Color color) => mermaid_core.Color(color.toARGB32());
  final fontFamily = buildMermaidFontFamily();

  if (!isDark) {
    return mermaid_core.MermaidTheme.reduxColorTheme.copyWith(
      background: c(tokens.codeBg),
      mainBkg: c(tokens.elevated),
      primaryColor: c(tokens.elevated),
      primaryTextColor: c(tokens.textPrimary),
      primaryBorderColor: const mermaid_core.Color(0xFF3F3F46),
      nodeBorder: const mermaid_core.Color(0xFF3F3F46),
      secondaryColor: c(tokens.softCard),
      clusterBkg: c(tokens.elevated),
      clusterBorder: c(tokens.borderSubtle),
      lineColor: c(tokens.textSecondary),
      arrowheadColor: c(tokens.textPrimary),
      textColor: c(tokens.textPrimary),
      titleColor: c(tokens.textPrimary),
      edgeLabelBackground: c(tokens.codeBg),
      fontFamily: fontFamily,
      fontSize: 13.5,
    );
  }

  return mermaid_core.MermaidTheme.darkTheme.copyWith(
    background: c(tokens.codeBg),
    mainBkg: c(tokens.card),
    primaryColor: c(tokens.card),
    primaryTextColor: c(tokens.textPrimary),
    primaryBorderColor: c(tokens.borderFocus),
    nodeBorder: c(tokens.borderFocus),
    secondaryColor: c(tokens.elevated),
    clusterBkg: c(tokens.panel),
    clusterBorder: c(tokens.borderSubtle),
    lineColor: c(tokens.textSecondary),
    arrowheadColor: c(tokens.textPrimary),
    textColor: c(tokens.textPrimary),
    titleColor: c(tokens.textPrimary),
    edgeLabelBackground: c(tokens.codeBg),
    fontFamily: fontFamily,
    fontSize: 13.5,
  );
}

/// Renders [source] with [theme] using a bounded LRU cache.
MermaidRenderResult renderMermaidScene(
  String source,
  mermaid_core.MermaidTheme theme,
) {
  final key = (source, theme);
  final cached = _mermaidSceneCache.remove(key);
  if (cached != null) {
    _mermaidSceneCache[key] = cached;
    return cached;
  }

  MermaidRenderResult result;
  try {
    final scene = mermaid_core.Mermaid(
      measurer: const FlutterTextMeasurer(),
      theme: theme,
    ).render(normalizeMermaidSourceForRender(source));
    final validSize =
        scene.size.width.isFinite &&
        scene.size.height.isFinite &&
        scene.size.width > 0 &&
        scene.size.height > 0;
    result = validSize
        ? (scene: scene, error: null)
        : (scene: null, error: StateError('Mermaid 图表尺寸无效'));
  } catch (error) {
    result = (scene: null, error: error);
  }

  _mermaidSceneCache[key] = result;
  while (_mermaidSceneCache.length > _maxMermaidCacheEntries) {
    _mermaidSceneCache.remove(_mermaidSceneCache.keys.first);
  }
  return result;
}

/// Clears cached Mermaid render scenes.
@visibleForTesting
void clearMermaidSceneCache() => _mermaidSceneCache.clear();

String _formatMermaidError(Object error) {
  var message = error.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  const prefixes = ['MermaidParseException: ', 'StateError: ', 'Exception: '];
  for (final prefix in prefixes) {
    if (message.startsWith(prefix)) {
      message = message.substring(prefix.length).trim();
    }
  }
  return message.isEmpty ? '无法解析图表内容' : message;
}

/// Renders a fenced Mermaid code block natively using `mermaid_flutter`.
///
/// While streaming ([closed] == false) or when parsing fails, falls back
/// cleanly to selectable monospace source code so the surrounding message stays
/// readable and copyable.
class MermaidCodeBlock extends StatefulWidget {
  const MermaidCodeBlock({super.key, required this.source, this.closed = true});

  final String source;
  final bool closed;

  @override
  State<MermaidCodeBlock> createState() => _MermaidCodeBlockState();
}

class _MermaidCodeBlockState extends State<MermaidCodeBlock> {
  bool _showSource = false;
  bool _copied = false;
  Timer? _copyRevertTimer;

  @override
  void dispose() {
    _copyRevertTimer?.cancel();
    super.dispose();
  }

  void _copySource() {
    unawaited(Clipboard.setData(ClipboardData(text: widget.source)));
    setState(() => _copied = true);
    _copyRevertTimer?.cancel();
    _copyRevertTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) {
        setState(() => _copied = false);
      }
    });
  }

  Future<void> _openFullscreen(
    BuildContext context,
    mermaid_core.RenderScene scene,
    Color diagramBg,
  ) {
    return showFDialog<void>(
      context: context,
      builder: (ctx, style, animation) {
        final media = MediaQuery.sizeOf(ctx);
        final dialogWidth = math.min(media.width * 0.9, 1200.0);
        final dialogHeight = math.min(media.height * 0.85, 860.0);
        return FDialog(
          style: style,
          animation: animation,
          clipBehavior: Clip.antiAlias,
          constraints: BoxConstraints(
            maxWidth: dialogWidth,
            maxHeight: dialogHeight,
          ),
          builder: (_, _) => SizedBox(
            width: dialogWidth,
            height: dialogHeight,
            child: _MermaidFullscreenDialog(
              source: widget.source,
              scene: scene,
              diagramBg: diagramBg,
            ),
          ),
        );
      },
    );
  }

  Widget _buildSourceBody(BuildContext context) {
    final fTheme = context.theme;
    final tokens = context.visualTokens;
    return ColoredBox(
      color: tokens.codeBg,
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
          child: Text.rich(
            key: const Key('markdown.mermaid.source'),
            TextSpan(
              text: widget.source,
              style: buildMonoTextStyle(
                fontSize: 13,
                height: 1.55,
                color: fTheme.colors.foreground,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildErrorStrip(BuildContext context, Object error) {
    final tokens = context.visualTokens;
    final fTheme = context.theme;
    return SelectionContainer.disabled(
      child: DecoratedBox(
        key: const Key('markdown.mermaid.error'),
        decoration: BoxDecoration(
          color: tokens.dangerSurface,
          border: Border.symmetric(
            horizontal: BorderSide(color: tokens.hairline),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1.5),
                child: Icon(
                  FLucideIcons.triangleAlert,
                  size: 13.5,
                  color: tokens.dangerText,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Mermaid 语法暂无法渲染：${_formatMermaidError(error)}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: fTheme.typography.body.xs.copyWith(
                    fontSize: 12,
                    height: 1.4,
                    color: tokens.dangerText,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDiagramBody(
    BuildContext context,
    mermaid_core.RenderScene scene,
    Color diagramBg,
  ) {
    return SelectionContainer.disabled(
      child: ColoredBox(
        color: diagramBg,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final maxWidth = constraints.maxWidth.isFinite
                ? constraints.maxWidth
                : 640.0;
            final availW = math.max(120.0, maxWidth - _inlinePadding * 2);
            final widthScale = scene.size.width > availW
                ? availW / scene.size.width
                : 1.0;
            final heightScale = scene.size.height > _maxInlineHeight
                ? _maxInlineHeight / scene.size.height
                : 1.0;
            final scale = math
                .min(widthScale, heightScale)
                .clamp(_minInlineScale, 1.0);
            final displayW = scene.size.width * scale;
            final displayH = scene.size.height * scale;

            final canvasWidget = FocusableInteractiveControl(
              mouseCursor: SystemMouseCursors.zoomIn,
              semanticHint: '放大查看 Mermaid 图表',
              excludeSemantics: false,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
              onTap: () =>
                  unawaited(_openFullscreen(context, scene, diagramBg)),
              child: SizedBox(
                width: displayW,
                height: displayH,
                child: FittedBox(
                  fit: BoxFit.contain,
                  child: RepaintBoundary(
                    child: Semantics(
                      image: true,
                      label: mermaidDiagramSemanticsLabel(widget.source),
                      child: CustomPaint(
                        key: const Key('markdown.mermaid.canvas'),
                        size: Size(scene.size.width, scene.size.height),
                        painter: ScenePainter(scene),
                      ),
                    ),
                  ),
                ),
              ),
            );

            if (displayW > availW) {
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(
                  _inlinePadding,
                  8,
                  _inlinePadding,
                  _inlinePadding,
                ),
                child: canvasWidget,
              );
            }
            return Padding(
              padding: const EdgeInsets.fromLTRB(
                _inlinePadding,
                8,
                _inlinePadding,
                _inlinePadding,
              ),
              child: Center(child: canvasWidget),
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final fTheme = context.theme;
    final tokens = context.visualTokens;
    final diagramBg = tokens.codeBg;

    final shouldRenderDiagram =
        widget.closed && widget.source.trim().isNotEmpty;
    final MermaidRenderResult? result = shouldRenderDiagram
        ? renderMermaidScene(
            widget.source,
            buildMermaidTheme(fTheme, tokens: tokens),
          )
        : null;
    final scene = result?.scene;
    final error = result?.error;
    final hasError = widget.closed && error != null;

    final radius = BorderRadius.circular(AppVisualTokens.radiusLg);
    return DecoratedBox(
      key: const Key('markdown.mermaid.card'),
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        borderRadius: radius,
        border: Border.all(color: tokens.hairline),
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: ColoredBox(
          color: tokens.codeBg,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              SelectionContainer.disabled(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 8, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              DecoratedBox(
                                decoration: BoxDecoration(
                                  color: fTheme.colors.secondary,
                                  borderRadius: BorderRadius.circular(7),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                    vertical: 5,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        FLucideIcons.gitFork,
                                        size: 13,
                                        color: tokens.textSecondary,
                                      ),
                                      const SizedBox(width: 5),
                                      Text(
                                        'mermaid',
                                        style: fTheme.typography.body.xs
                                            .copyWith(
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w500,
                                              color: tokens.textSecondary,
                                              letterSpacing: 0.2,
                                            ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              if (!widget.closed) ...[
                                const SizedBox(width: 8),
                                Flexible(
                                  child: Text(
                                    '· 接收中',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: fTheme.typography.body.xs.copyWith(
                                      fontSize: 11,
                                      color: tokens.textTertiary,
                                    ),
                                  ),
                                ),
                              ] else if (hasError) ...[
                                const SizedBox(width: 8),
                                Flexible(
                                  child: Text(
                                    '· 渲染失败',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: fTheme.typography.body.xs.copyWith(
                                      fontSize: 11,
                                      color: tokens.dangerText,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (widget.closed && scene != null) ...[
                            AppIconButton(
                              key: const Key('markdown.mermaid.toggleSource'),
                              semanticLabel: _showSource ? '查看图表' : '查看源码',
                              variant: FButtonVariant.ghost,
                              size: FButtonSizeVariant.xs,
                              onPress: () =>
                                  setState(() => _showSource = !_showSource),
                              child: Icon(
                                _showSource
                                    ? FLucideIcons.image
                                    : FLucideIcons.fileCode,
                                size: 13.5,
                                color: tokens.textSecondary,
                              ),
                            ),
                            if (!_showSource) ...[
                              const SizedBox(width: 2),
                              AppIconButton(
                                key: const Key('markdown.mermaid.expand'),
                                semanticLabel: '放大查看',
                                variant: FButtonVariant.ghost,
                                size: FButtonSizeVariant.xs,
                                onPress: () => unawaited(
                                  _openFullscreen(context, scene, diagramBg),
                                ),
                                child: Icon(
                                  FLucideIcons.maximize2,
                                  size: 13.5,
                                  color: tokens.textSecondary,
                                ),
                              ),
                            ],
                            const SizedBox(width: 2),
                          ],
                          AppIconButton(
                            key: const Key('markdown.mermaid.copy'),
                            semanticLabel: _copied ? '已复制' : '复制代码',
                            variant: FButtonVariant.ghost,
                            size: FButtonSizeVariant.xs,
                            onPress: _copySource,
                            child: Icon(
                              _copied ? FLucideIcons.check : FLucideIcons.copy,
                              size: 13.5,
                              color: _copied
                                  ? fTheme.colors.primary
                                  : tokens.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              if (!shouldRenderDiagram)
                _buildSourceBody(context)
              else if (scene != null && !_showSource)
                _buildDiagramBody(context, scene, diagramBg)
              else if (scene != null && _showSource)
                _buildSourceBody(context)
              else if (error != null) ...[
                _buildErrorStrip(context, error),
                _buildSourceBody(context),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _MermaidFullscreenDialog extends StatefulWidget {
  const _MermaidFullscreenDialog({
    required this.source,
    required this.scene,
    required this.diagramBg,
  });

  final String source;
  final mermaid_core.RenderScene scene;
  final Color diagramBg;

  @override
  State<_MermaidFullscreenDialog> createState() =>
      _MermaidFullscreenDialogState();
}

class _MermaidFullscreenDialogState extends State<_MermaidFullscreenDialog> {
  static const double _minZoom = 0.25;
  static const double _maxZoom = 4.0;
  static const double _zoomStep = 0.25;

  final TransformationController _txController = TransformationController();
  double _zoom = 1.0;
  Size? _viewportSize;
  bool _didAutoFit = false;
  bool _showSource = false;
  bool _copied = false;
  Timer? _copyRevertTimer;

  @override
  void initState() {
    super.initState();
    _txController.addListener(_handleTransformChanged);
  }

  @override
  void dispose() {
    _copyRevertTimer?.cancel();
    _txController.removeListener(_handleTransformChanged);
    _txController.dispose();
    super.dispose();
  }

  void _handleTransformChanged() {
    final m = _txController.value.storage;
    final nextZoom = math
        .sqrt(m[0] * m[0] + m[1] * m[1])
        .clamp(_minZoom, _maxZoom);
    if ((nextZoom - _zoom).abs() >= 0.005 && mounted) {
      setState(() => _zoom = nextZoom);
    }
  }

  void _setZoom(double targetZoom) {
    final clamped = targetZoom.clamp(_minZoom, _maxZoom);
    final viewport = _viewportSize;
    final current = _txController.value;
    final currentScale = math.sqrt(
      current.storage[0] * current.storage[0] +
          current.storage[1] * current.storage[1],
    );
    if (viewport != null && currentScale > 0) {
      final centerX = viewport.width / 2;
      final centerY = viewport.height / 2;
      final sceneX = (centerX - current.storage[12]) / currentScale;
      final sceneY = (centerY - current.storage[13]) / currentScale;
      final dx = centerX - sceneX * clamped;
      final dy = centerY - sceneY * clamped;
      _txController.value = Matrix4.diagonal3Values(clamped, clamped, 1.0)
        ..setTranslationRaw(dx, dy, 0.0);
      return;
    }
    _txController.value = Matrix4.diagonal3Values(clamped, clamped, 1.0)
      ..setTranslationRaw(current.storage[12], current.storage[13], 0.0);
  }

  void _centerAtScale(double scale) {
    final viewport = _viewportSize;
    final clamped = scale.clamp(_minZoom, _maxZoom);
    if (viewport == null || viewport.width <= 0 || viewport.height <= 0) {
      _txController.value = Matrix4.diagonal3Values(clamped, clamped, 1.0);
      return;
    }
    final dx = (viewport.width - widget.scene.size.width * clamped) / 2;
    final dy = (viewport.height - widget.scene.size.height * clamped) / 2;
    _txController.value = Matrix4.diagonal3Values(clamped, clamped, 1.0)
      ..setTranslationRaw(dx, dy, 0.0);
  }

  void _resetZoom() => _centerAtScale(1.0);

  void _fitToViewport() {
    final viewport = _viewportSize;
    if (viewport == null || viewport.width <= 32 || viewport.height <= 32) {
      _resetZoom();
      return;
    }
    final scaleX = (viewport.width - 48) / widget.scene.size.width;
    final scaleY = (viewport.height - 48) / widget.scene.size.height;
    final fitScale = math.min(scaleX, scaleY).clamp(_minZoom, 1.0);
    _centerAtScale(fitScale);
  }

  void _copySource() {
    unawaited(Clipboard.setData(ClipboardData(text: widget.source)));
    setState(() => _copied = true);
    _copyRevertTimer?.cancel();
    _copyRevertTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) {
        setState(() => _copied = false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final fTheme = context.theme;
    final tokens = context.visualTokens;
    return ColoredBox(
      color: tokens.canvas,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              color: tokens.card,
              border: Border(bottom: BorderSide(color: tokens.hairline)),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  Icon(
                    FLucideIcons.gitFork,
                    size: 14,
                    color: tokens.textSecondary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Mermaid 图表',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: fTheme.typography.body.sm.copyWith(
                        fontWeight: FontWeight.w600,
                        color: fTheme.colors.foreground,
                      ),
                    ),
                  ),
                  if (!_showSource) ...[
                    _MermaidZoomBar(
                      zoomPercent: (_zoom * 100).round(),
                      canZoomOut: _zoom > _minZoom + 0.01,
                      canZoomIn: _zoom < _maxZoom - 0.01,
                      onZoomOut: () => _setZoom(_zoom - _zoomStep),
                      onReset: _resetZoom,
                      onZoomIn: () => _setZoom(_zoom + _zoomStep),
                      onFit: _fitToViewport,
                    ),
                    const SizedBox(width: 10),
                  ],
                  AppIconButton(
                    key: const Key('markdown.mermaid.fullscreen.toggleSource'),
                    semanticLabel: _showSource ? '查看图表' : '查看源码',
                    variant: FButtonVariant.ghost,
                    size: FButtonSizeVariant.xs,
                    onPress: () => setState(() => _showSource = !_showSource),
                    child: Icon(
                      _showSource ? FLucideIcons.image : FLucideIcons.fileCode,
                      size: 14,
                      color: tokens.textSecondary,
                    ),
                  ),
                  const SizedBox(width: 2),
                  AppIconButton(
                    key: const Key('markdown.mermaid.fullscreen.copy'),
                    semanticLabel: _copied ? '已复制' : '复制代码',
                    variant: FButtonVariant.ghost,
                    size: FButtonSizeVariant.xs,
                    onPress: _copySource,
                    child: Icon(
                      _copied ? FLucideIcons.check : FLucideIcons.copy,
                      size: 14,
                      color: _copied
                          ? fTheme.colors.primary
                          : tokens.textSecondary,
                    ),
                  ),
                  const SizedBox(width: 2),
                  AppIconButton(
                    key: const Key('markdown.mermaid.fullscreen.close'),
                    semanticLabel: '关闭',
                    variant: FButtonVariant.ghost,
                    size: FButtonSizeVariant.xs,
                    onPress: () => Navigator.of(context).pop(),
                    child: Icon(
                      FLucideIcons.x,
                      size: 14,
                      color: tokens.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: _showSource
                ? ColoredBox(
                    color: tokens.codeBg,
                    child: SelectionArea(
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(16),
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Text.rich(
                              key: const Key(
                                'markdown.mermaid.fullscreen.source',
                              ),
                              TextSpan(
                                text: widget.source,
                                style: buildMonoTextStyle(
                                  fontSize: 13,
                                  height: 1.55,
                                  color: fTheme.colors.foreground,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  )
                : ColoredBox(
                    color: widget.diagramBg,
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final vw = constraints.maxWidth.isFinite
                            ? constraints.maxWidth
                            : widget.scene.size.width;
                        final vh = constraints.maxHeight.isFinite
                            ? constraints.maxHeight
                            : widget.scene.size.height;
                        _viewportSize = Size(vw, vh);
                        if (!_didAutoFit && vw > 0 && vh > 0) {
                          _didAutoFit = true;
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            if (mounted) {
                              _fitToViewport();
                            }
                          });
                        }
                        return ClipRect(
                          child: InteractiveViewer(
                            transformationController: _txController,
                            constrained: false,
                            minScale: _minZoom,
                            maxScale: _maxZoom,
                            boundaryMargin: const EdgeInsets.all(200),
                            child: RepaintBoundary(
                              child: Semantics(
                                image: true,
                                label: mermaidDiagramSemanticsLabel(
                                  widget.source,
                                  fullscreen: true,
                                ),
                                child: CustomPaint(
                                  key: const Key(
                                    'markdown.mermaid.fullscreen.canvas',
                                  ),
                                  size: Size(
                                    widget.scene.size.width,
                                    widget.scene.size.height,
                                  ),
                                  painter: ScenePainter(widget.scene),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

class _MermaidZoomBar extends StatelessWidget {
  const _MermaidZoomBar({
    required this.zoomPercent,
    required this.canZoomOut,
    required this.canZoomIn,
    required this.onZoomOut,
    required this.onReset,
    required this.onZoomIn,
    required this.onFit,
  });

  final int zoomPercent;
  final bool canZoomOut;
  final bool canZoomIn;
  final VoidCallback onZoomOut;
  final VoidCallback onReset;
  final VoidCallback onZoomIn;
  final VoidCallback onFit;

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          decoration: BoxDecoration(
            color: tokens.elevated,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
            border: Border.all(color: tokens.borderSubtle),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _MermaidZoomChipButton(
                key: const Key('markdown.mermaid.fullscreen.zoomOut'),
                semanticLabel: '缩小',
                enabled: canZoomOut,
                onTap: onZoomOut,
                child: Icon(
                  FLucideIcons.minus,
                  size: 11.5,
                  color: canZoomOut
                      ? tokens.textSecondary
                      : tokens.textTertiary,
                ),
              ),
              Container(width: 1, height: 14, color: tokens.hairline),
              _MermaidZoomChipButton(
                key: const Key('markdown.mermaid.fullscreen.zoomReset'),
                semanticLabel: '重置缩放 $zoomPercent%',
                enabled: true,
                horizontalPadding: 7,
                onTap: onReset,
                child: Text(
                  '$zoomPercent%',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: tokens.textSecondary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              Container(width: 1, height: 14, color: tokens.hairline),
              _MermaidZoomChipButton(
                key: const Key('markdown.mermaid.fullscreen.zoomIn'),
                semanticLabel: '放大',
                enabled: canZoomIn,
                onTap: onZoomIn,
                child: Icon(
                  FLucideIcons.plus,
                  size: 11.5,
                  color: canZoomIn ? tokens.textSecondary : tokens.textTertiary,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 6),
        Container(
          decoration: BoxDecoration(
            color: tokens.elevated,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
            border: Border.all(color: tokens.borderSubtle),
          ),
          child: _MermaidZoomChipButton(
            key: const Key('markdown.mermaid.fullscreen.zoomFit'),
            semanticLabel: '适应',
            enabled: true,
            horizontalPadding: 8,
            onTap: onFit,
            child: Text(
              '适应',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w500,
                color: tokens.textSecondary,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _MermaidZoomChipButton extends StatelessWidget {
  const _MermaidZoomChipButton({
    super.key,
    required this.semanticLabel,
    required this.enabled,
    this.horizontalPadding = 6,
    required this.onTap,
    required this.child,
  });

  final String semanticLabel;
  final bool enabled;
  final double horizontalPadding;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return CompactInteractiveChip(
      enabled: enabled,
      onTap: enabled ? onTap : null,
      semanticLabel: semanticLabel,
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
      builder: (context, hovered, focused) => Container(
        constraints: const BoxConstraints(
          minWidth: AppVisualTokens.minTargetSize,
          minHeight: AppVisualTokens.minTargetSize,
        ),
        padding: EdgeInsets.symmetric(
          horizontal: horizontalPadding,
          vertical: 4,
        ),
        color: enabled && hovered
            ? tokens.hover
            : tokens.hover.withValues(alpha: 0.0),
        alignment: Alignment.center,
        child: child,
      ),
    );
  }
}
