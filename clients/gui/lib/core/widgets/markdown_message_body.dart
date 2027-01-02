import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/theme/app_theme.dart';

import 'package:gpt_markdown/custom_widgets/code_field.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../theme/app_material_theme.dart';
import '../theme/app_visual_tokens.dart';
import '../utils/external_url.dart';
import 'action_feedback.dart';
import 'mermaid_code_block.dart';
import 'semantic_heading.dart';
import 'uniform_selection_area.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Builds a [GptMarkdownThemeData] aligned with SuperAgent's Forui [theme]
/// tokens for compact, readable chat-bubble Markdown in light and dark modes.
GptMarkdownThemeData buildMarkdownThemeData(
  AppThemeData theme, {
  AppVisualTokens? tokens,
}) {
  final colors = theme.colors;
  final isDark = colors.brightness == Brightness.dark;
  tokens ??= isDark ? AppVisualTokens.dark : AppVisualTokens.light;
  final bodyType = theme.typography.body;
  final fontFamily = bodyType.fontFamily;
  final fontFamilyFallback = bodyType.fontFamilyFallback;

  TextStyle headingStyle({
    required double fontSize,
    required FontWeight fontWeight,
    required double height,
    double? letterSpacing,
    Color? color,
  }) => TextStyle(
    fontFamily: fontFamily,
    fontFamilyFallback: fontFamilyFallback,
    fontSize: fontSize,
    fontWeight: fontWeight,
    height: height,
    letterSpacing: letterSpacing,
    color: color ?? colors.foreground,
  );

  final linkColor = tokens.link;
  final linkHoverColor = tokens.linkHover;

  final inlineCodeStyle = InlineCodeStyle(
    fontSizeFactor: 0.88,
    color: colors.foreground,
    backgroundColor: tokens.userBubble,
    borderColor: tokens.userBubble,
    borderWidth: 0,
    borderRadius: const Radius.circular(AppVisualTokens.radiusXs),
    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
  );

  return GptMarkdownThemeData(
    brightness: colors.brightness,
    h1: headingStyle(
      fontSize: 19,
      fontWeight: FontWeight.w700,
      height: 1.35,
      letterSpacing: -0.38,
    ),
    h2: headingStyle(
      fontSize: 16.5,
      fontWeight: FontWeight.w600,
      height: 1.38,
      letterSpacing: -0.17,
    ),
    h3: headingStyle(fontSize: 15, fontWeight: FontWeight.w600, height: 1.4),
    h4: headingStyle(fontSize: 14, fontWeight: FontWeight.w600, height: 1.45),
    h5: headingStyle(fontSize: 13, fontWeight: FontWeight.w600, height: 1.45),
    h6: headingStyle(
      fontSize: 12.5,
      fontWeight: FontWeight.w600,
      height: 1.45,
      color: colors.mutedForeground,
    ),
    autoAddDividerLineAfterH1: false,
    hrLineThickness: 1,
    hrLineColor: colors.border,
    hrLinePadding: const EdgeInsets.symmetric(vertical: 8),
    linkColor: linkColor,
    linkHoverColor: linkHoverColor,
    inlineCode: inlineCodeStyle,
    styleSheet: GptMarkdownStyleSheet(
      blockSpacing: 10,
      heading: const HeadingStyle(padding: EdgeInsets.only(top: 8, bottom: 7)),
      inlineCode: inlineCodeStyle,
      codeBlock: CodeBlockStyle(
        backgroundColor: tokens.codeBg,
        borderColor: tokens.hairline,
        borderWidth: 1,
        borderRadius: const Radius.circular(AppVisualTokens.radiusLg),
        headerPadding: const EdgeInsets.fromLTRB(12, 8, 8, 2),
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
        fontSize: 13,
        textColor: colors.foreground,
        languageStyle: bodyType.xs.copyWith(
          fontSize: 11.5,
          fontWeight: FontWeight.w500,
          color: tokens.textSecondary,
          letterSpacing: 0.2,
        ),
        copyLabel: '复制代码',
        copiedLabel: '已复制',
      ),
      link: LinkStyle(
        color: linkColor,
        hoverColor: linkHoverColor,
        decoration: TextDecoration.underline,
        decorationThickness: 1.0,
        fontWeight: FontWeight.w500,
      ),
      table: TableStyle(
        borderColor: tokens.hairline,
        borderWidth: 1,
        cellPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        headerBackground: tokens.card,
        headerTextStyle: TextStyle(
          fontWeight: FontWeight.w600,
          color: colors.foreground,
        ),
        rowStripeColor: tokens.softCard,
      ),
      blockQuote: BlockQuoteStyle(
        barWidth: 3,
        barColor: tokens.borderFocus,
        barRadius: const Radius.circular(AppVisualTokens.radiusXs),
        backgroundColor: tokens.card,
        padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 12, 8),
        margin: const EdgeInsets.symmetric(vertical: 4),
        textStyle: TextStyle(color: colors.mutedForeground),
      ),
      alert: const AlertStyle(
        barWidth: 3,
        borderRadius: Radius.circular(AppVisualTokens.radiusSm),
        padding: EdgeInsetsDirectional.fromSTEB(12, 8, 12, 8),
        margin: EdgeInsets.symmetric(vertical: 4),
      ),
      list: ListStyle(
        bulletSize: 4.5,
        bulletColor: tokens.textTertiary,
        indent: 6,
        gapAfterMarker: 8,
        markerTextStyle: TextStyle(
          fontWeight: FontWeight.w500,
          color: colors.mutedForeground,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
      hr: HrStyle(
        thickness: 1,
        color: tokens.hairline,
        padding: const EdgeInsets.symmetric(vertical: 8),
      ),
      // Styles the `(x)` radio options only; task-list checkboxes are drawn by
      // Forui's FCheckbox in [_buildCheckbox].
      checkbox: CheckboxStyle(
        size: 16,
        checkedColor: colors.primary,
        checkColor: colors.primaryForeground,
        uncheckedColor: colors.mutedForeground,
        borderRadius: const Radius.circular(AppVisualTokens.radius2xs),
        gapAfterBox: 6,
      ),
      highlight: HighlightStyle(
        backgroundColor: tokens.statusWarningSurface,
        color: colors.foreground,
      ),
      sourceTag: SourceTagStyle(
        size: 18,
        backgroundColor: tokens.actionDisabledBg,
        textStyle: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w600,
          color: colors.mutedForeground,
        ),
      ),
    ),
  );
}

/// Renders selectable Markdown with autolinked URLs launched externally and
/// styling aligned with Forui's light/dark theme tokens.
class MarkdownMessageBody extends StatelessWidget {
  final String data;
  final TextStyle? style;

  const MarkdownMessageBody({super.key, required this.data, this.style});

  static final RegExp _blockPrefix = RegExp(r'^\s*(?:>\s*)*');
  static final RegExp _fenceMatch = RegExp(r'^(`{3,}|~{3,})');
  static final RegExp _tableSeparator = RegExp(r'^[\s:|-]*$');

  static bool _isTableSeparator(String line) {
    final prefix = _blockPrefix.firstMatch(line)!.group(0)!;
    final content = line.substring(prefix.length).trim();
    return content.contains('-') &&
        content.contains('|') &&
        _tableSeparator.hasMatch(content);
  }

  /// GptMarkdown only recognizes a pipe table at the start of a block: a
  /// table written directly under a paragraph line is swallowed by that
  /// paragraph. Insert a blank line before such a table, outside fenced code
  /// and keeping any blockquote prefix.
  static String _separateTableBlocks(String data) {
    if (!data.contains('|')) return data;
    final lines = data.split('\n');
    final out = <String>[];
    String? fenceChar;
    var fenceLength = 0;
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final prefix = _blockPrefix.firstMatch(line)!.group(0)!;
      final content = line.substring(prefix.length).trimRight();
      final fence = _fenceMatch.firstMatch(content);
      if (fenceChar != null) {
        if (fence != null &&
            fence.group(1)![0] == fenceChar &&
            fence.group(1)!.length >= fenceLength) {
          fenceChar = null;
        }
        out.add(line);
        continue;
      }
      if (fence != null) {
        fenceChar = fence.group(1)![0];
        fenceLength = fence.group(1)!.length;
        out.add(line);
        continue;
      }
      final indented = line.length - line.trimLeft().length >= 4;
      if (!indented &&
          i + 1 < lines.length &&
          content.contains('|') &&
          !_tableSeparator.hasMatch(content) &&
          _isTableSeparator(lines[i + 1]) &&
          out.isNotEmpty &&
          out.last.trim().isNotEmpty) {
        out.add(prefix.trimRight());
      }
      out.add(line);
    }
    return out.join('\n');
  }

  static Future<void> _launchExternalUrl(
    BuildContext context,
    String url,
  ) async {
    final uri = parseAllowedExternalUri(url);
    bool launched = false;
    if (uri != null) {
      try {
        launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
      } catch (_) {
        launched = false;
      }
    }
    if (!launched && context.mounted) {
      ActionToastScope.maybeOf(context)?.showError('无法打开链接：$url');
    }
  }

  static Widget _buildHeading(
    BuildContext context,
    int level,
    Widget child,
    HeadingStyle style,
  ) {
    final padding = switch (level) {
      1 => const EdgeInsets.only(top: 2, bottom: 8),
      2 => const EdgeInsets.only(top: 8, bottom: 7),
      _ => const EdgeInsets.only(top: 6, bottom: 6),
    };
    return SemanticHeading(
      level: level,
      child: Padding(padding: padding, child: child),
    );
  }

  /// Draws a task-list checkbox with Forui's [FCheckbox] instead of
  /// gpt_markdown's Material one, keeping the read-only baseline-aligned row
  /// the package's own marker uses.
  static Widget _buildCheckbox(
    BuildContext context,
    bool checked,
    Widget child,
    CheckboxStyle style,
  ) {
    final gap = style.gapAfterBox ?? 5;
    return MergeSemantics(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        textBaseline: TextBaseline.alphabetic,
        crossAxisAlignment: CrossAxisAlignment.baseline,
        children: [
          // FCheckbox's FTappable would otherwise swallow taps, block selection
          // and show a click cursor over content that cannot change.
          Text.rich(
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Padding(
                padding: EdgeInsetsDirectional.only(start: gap, end: gap),
                child: Semantics(
                  label: checked ? '已完成任务' : '未完成任务',
                  excludeSemantics: true,
                  child: IgnorePointer(
                    child: SaCheckbox(
                      value: checked,
                      semanticLabel: checked ? '已完成任务' : '未完成任务',
                      padding: EdgeInsets.zero,
                      onChanged: null,
                    ),
                  ),
                ),
              ),
            ),
          ),
          Flexible(child: child),
        ],
      ),
    );
  }

  static Widget _buildCodeBlock(
    BuildContext context,
    String name,
    String code,
    bool closed,
  ) {
    if (isMermaidFenceLanguage(name)) {
      return MermaidCodeBlock(source: code, closed: closed);
    }
    final style =
        (GptMarkdownTheme.of(context).styleSheet.codeBlock ??
                const CodeBlockStyle())
            .resolve(Theme.of(context).colorScheme);
    return CodeField(
      scalesItsOwnText: true,
      name: name,
      codes: code,
      highlightCode: closed || (style.highlightWhileStreaming ?? true),
      style: style,
    );
  }

  static Widget _buildBlockQuote(
    BuildContext context,
    Widget child,
    BlockQuoteStyle style,
  ) {
    final barColor =
        style.barColor ?? Theme.of(context).colorScheme.onSurfaceVariant;
    final radius = BorderRadius.all(
      style.barRadius ?? const Radius.circular(AppVisualTokens.radiusXs),
    );
    return Padding(
      padding: style.margin ?? const EdgeInsets.symmetric(vertical: 4),
      child: ClipRRect(
        borderRadius: radius,
        child: DecoratedBox(
          decoration: BoxDecoration(color: style.backgroundColor),
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: BorderDirectional(
                start: BorderSide(color: barColor, width: style.barWidth ?? 3),
              ),
            ),
            child: Padding(
              padding:
                  style.padding ??
                  const EdgeInsetsDirectional.fromSTEB(12, 8, 12, 8),
              child: child,
            ),
          ),
        ),
      ),
    );
  }

  static InlineSpan _buildInlineCode(
    BuildContext context,
    String code,
    TextStyle style,
    InlineCodeStyle codeStyle,
  ) {
    final leftSpacer = (codeStyle.padding?.left ?? 0) + 3.0;
    final rightSpacer = (codeStyle.padding?.right ?? 0) + 3.0;
    return TextSpan(
      children: [
        if (leftSpacer > 0)
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: SizedBox(width: leftSpacer),
          ),
        CodeTextSpan(text: code, codeStyle: codeStyle, style: style),
        if (rightSpacer > 0)
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: SizedBox(width: rightSpacer),
          ),
      ],
    );
  }

  static Uint8List? _decodeDataImage(String dataUrl) {
    final comma = dataUrl.indexOf(',');
    if (comma <= 0) return null;
    final header = dataUrl.substring(0, comma).toLowerCase();
    if (!header.contains(';base64')) return null;
    try {
      final bytes = base64Decode(dataUrl.substring(comma + 1).trim());
      return bytes.isEmpty ? null : bytes;
    } catch (_) {
      return null;
    }
  }

  static String _markdownImageLabel(String imageUrl) {
    final trimmed = imageUrl.trim();
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('data:image/')) {
      final comma = trimmed.indexOf(',');
      final header = comma > 0 ? trimmed.substring(11, comma) : '';
      final subtype = header.split(';').first.trim().toUpperCase();
      return subtype.isNotEmpty ? '内嵌图片 ($subtype)' : '内嵌图片';
    }
    final uri = Uri.tryParse(trimmed);
    if (uri != null) {
      for (final segment in uri.pathSegments.reversed) {
        final clean = segment.trim();
        if (clean.isEmpty) continue;
        try {
          final decoded = Uri.decodeComponent(clean).trim();
          if (decoded.isNotEmpty) return '图片：$decoded';
        } catch (_) {
          return '图片：$clean';
        }
      }
      if (uri.host.isNotEmpty) {
        return '网络图片 (${uri.host})';
      }
    }
    return '网络图片';
  }

  static Widget _buildImage(
    BuildContext context,
    String imageUrl,
    double? width,
    double? height,
  ) {
    final trimmed = imageUrl.trim();
    final lower = trimmed.toLowerCase();
    final tokens = context.visualTokens;
    final label = _markdownImageLabel(trimmed);
    final fallback = _BrokenImageChip(label: '图片暂不可用', tokens: tokens);

    if (lower.startsWith('data:image/')) {
      final bytes = _decodeDataImage(trimmed);
      if (bytes == null) return fallback;
      return ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420, maxHeight: 360),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
          child: Image.memory(
            bytes,
            width: width,
            height: height,
            fit: BoxFit.contain,
            semanticLabel: label,
            errorBuilder: (_, _, _) => fallback,
          ),
        ),
      );
    }

    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      return ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420, maxHeight: 360),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
          child: Image.network(
            trimmed,
            width: width,
            height: height,
            fit: BoxFit.contain,
            semanticLabel: label,
            errorBuilder: (_, _, _) => fallback,
          ),
        ),
      );
    }

    return fallback;
  }

  @override
  Widget build(BuildContext context) {
    final fTheme = context.theme;
    final colors = fTheme.colors;
    final baseStyle = style ?? fTheme.typography.body.sm;
    final effectiveStyle = baseStyle.copyWith(
      color: baseStyle.color ?? colors.foreground,
      height: (baseStyle.height == null || baseStyle.height! < 1.45)
          ? 1.55
          : baseStyle.height,
    );
    final existingTheme = Theme.of(context);
    final hasRootTheme =
        existingTheme.extension<AppVisualTokens>() != null &&
        existingTheme.brightness == colors.brightness;
    final markdownTheme = buildMarkdownThemeData(fTheme);

    Widget content = Material(
      type: MaterialType.transparency,
      child: GptMarkdownTheme(
        gptThemeData: markdownTheme,
        child: GptMarkdown(
          _separateTableBlocks(data),
          style: effectiveStyle,
          useDollarSignsForLatex: false,
          autolink: true,
          animation: GptMarkdownAnimation.none,
          onLinkTap: (url, _) => unawaited(_launchExternalUrl(context, url)),
          headingBuilder: _buildHeading,
          codeBuilder: _buildCodeBlock,
          blockQuoteBuilder: _buildBlockQuote,
          inlineCodeBuilder: _buildInlineCode,
          checkboxBuilder: _buildCheckbox,
          imageBuilder: _buildImage,
          // Passing blockQuoteBuilder disables alerts unless alertBuilder is
          // also provided.
          alertBuilder: (_, details) => details.defaultAlert(),
        ),
      ),
    );
    if (!hasRootTheme) {
      content = Theme(data: buildAppMaterialTheme(fTheme), child: content);
    }

    return UniformSelectionArea(child: content);
  }
}

class _BrokenImageChip extends StatelessWidget {
  final String label;
  final AppVisualTokens tokens;

  const _BrokenImageChip({required this.label, required this.tokens});

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: tokens.softCard,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(LucideIcons.imageOff, size: 14, color: tokens.textTertiary),
          const SizedBox(width: 6),
          Text(
            label,
            style: theme.typography.body.xs.copyWith(
              color: tokens.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}
