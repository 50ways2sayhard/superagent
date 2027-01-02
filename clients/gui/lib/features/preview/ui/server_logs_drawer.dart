import 'package:flutter/foundation.dart' show listEquals, visibleForTesting;
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/platform/system_fonts.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/ui_labels.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/copy_button.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/uniform_selection_area.dart';
import '../state/preview_cubit.dart';

/// Drag-resizable Server Logs split pane anchored to the bottom of the Preview
/// tab, with live stream status pill, server/stream filter chips, sticky
/// auto-scroll toggle, one-click copy, and selectable rich log lines.
class ServerLogsDrawer extends StatefulWidget {
  static const double minPaneHeight = 120;
  static const double defaultPaneHeight = 220;
  static const double maxViewportFraction = 0.55;

  final bool open;
  final List<PreviewLogEntryView> logs;
  final List<PreviewLogEntryView> filteredLogs;
  final List<String> serverNames;
  final String? serverFilter;
  final Set<String> streamFilters;
  final PreviewLogTransportMode transportMode;
  final int runningCount;
  final double maxViewportHeight;
  final String? monoFontFamily;
  final double monoFontSize;
  final VoidCallback onToggle;
  final VoidCallback onClear;
  final ValueChanged<String?> onServerFilterChanged;
  final ValueChanged<String> onToggleStreamFilter;
  @visibleForTesting
  final VoidCallback? debugOnBuild;

  const ServerLogsDrawer({
    super.key,
    required this.open,
    required this.logs,
    required this.filteredLogs,
    this.serverNames = const [],
    this.serverFilter,
    this.streamFilters = PreviewState.defaultStreamFilters,
    this.transportMode = PreviewLogTransportMode.idle,
    required this.runningCount,
    this.maxViewportHeight = 600,
    this.monoFontFamily,
    this.monoFontSize = 11.5,
    required this.onToggle,
    required this.onClear,
    required this.onServerFilterChanged,
    required this.onToggleStreamFilter,
    this.debugOnBuild,
  });

  @override
  State<ServerLogsDrawer> createState() => _ServerLogsDrawerState();
}

class _ServerLogsDrawerState extends State<ServerLogsDrawer> {
  final ScrollController _scrollController = ScrollController();
  final ValueNotifier<double> _paneHeight = ValueNotifier<double>(
    ServerLogsDrawer.defaultPaneHeight,
  );
  bool _autoScroll = true;
  bool _isProgrammaticScroll = false;
  int _autoScrollGeneration = 0;
  List<PreviewLogEntryView>? _cachedServerScanLogs;
  List<String>? _cachedServerScanInputNames;
  List<String> _cachedAvailableServers = const [];

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_handleScroll);
  }

  @override
  void didUpdateWidget(covariant ServerLogsDrawer oldWidget) {
    super.didUpdateWidget(oldWidget);
    final openedNow = widget.open && !oldWidget.open;
    final logsChanged =
        widget.filteredLogs.length != oldWidget.filteredLogs.length ||
        (widget.filteredLogs.isNotEmpty &&
            oldWidget.filteredLogs.isNotEmpty &&
            widget.filteredLogs.last.seq != oldWidget.filteredLogs.last.seq);
    if (widget.open && _autoScroll && (openedNow || logsChanged)) {
      _scrollToBottomDeferred();
    }
  }

  @override
  void dispose() {
    _scrollController.removeListener(_handleScroll);
    _scrollController.dispose();
    _paneHeight.dispose();
    super.dispose();
  }

  void _handleScroll() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (_isProgrammaticScroll &&
        pos.userScrollDirection == ScrollDirection.idle) {
      return;
    }
    final distanceFromBottom = pos.maxScrollExtent - pos.pixels;
    if (distanceFromBottom > 24 && _autoScroll) {
      setState(() => _autoScroll = false);
    } else if (distanceFromBottom <= 8 && !_autoScroll) {
      setState(() => _autoScroll = true);
    }
  }

  void _scrollToBottomDeferred({int remainingPasses = 2, int? generation}) {
    final activeGeneration = generation ?? ++_autoScrollGeneration;
    _isProgrammaticScroll = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || activeGeneration != _autoScrollGeneration) return;
      if (!_scrollController.hasClients || !_autoScroll) {
        _isProgrammaticScroll = false;
        return;
      }
      final pos = _scrollController.position;
      final target = pos.maxScrollExtent;
      if ((target - pos.pixels).abs() > 0.5) {
        _scrollController.jumpTo(target);
        if (remainingPasses > 1) {
          _scrollToBottomDeferred(
            remainingPasses: remainingPasses - 1,
            generation: activeGeneration,
          );
          return;
        }
      }
      _isProgrammaticScroll = false;
    });
  }

  void _toggleAutoScroll() {
    final next = !_autoScroll;
    if (!next) {
      _autoScrollGeneration += 1;
      _isProgrammaticScroll = false;
    }
    setState(() => _autoScroll = next);
    if (next) {
      _scrollToBottomDeferred();
    }
  }

  double _chromeHeight({required bool showStackedFilters}) {
    if (!widget.open) return 38;
    // Top border + resize handle + header bar + optional stacked filter bar + content top border.
    return AppVisualTokens.minTargetSize +
        36 +
        (showStackedFilters ? 44 : 0) +
        2;
  }

  ({double minHeight, double maxHeight}) _heightBounds({
    required bool showStackedFilters,
  }) {
    final availableForContent =
        (widget.maxViewportHeight -
                _chromeHeight(showStackedFilters: showStackedFilters))
            .clamp(0.0, double.infinity);
    final fractionMax =
        widget.maxViewportHeight * ServerLogsDrawer.maxViewportFraction;
    final maxAllowed = fractionMax < availableForContent
        ? fractionMax.clamp(0.0, availableForContent)
        : availableForContent;
    final minAllowed = ServerLogsDrawer.minPaneHeight < maxAllowed
        ? ServerLogsDrawer.minPaneHeight
        : maxAllowed;
    return (minHeight: minAllowed, maxHeight: maxAllowed);
  }

  double _clampedHeight(double rawHeight, {required bool showStackedFilters}) {
    final bounds = _heightBounds(showStackedFilters: showStackedFilters);
    return rawHeight.clamp(bounds.minHeight, bounds.maxHeight);
  }

  void _adjustPaneHeight(
    double deltaHeight, {
    required bool showStackedFilters,
  }) {
    final bounds = _heightBounds(showStackedFilters: showStackedFilters);
    _paneHeight.value = (_paneHeight.value + deltaHeight).clamp(
      bounds.minHeight,
      bounds.maxHeight,
    );
  }

  void _handleDragUpdate(
    DragUpdateDetails details, {
    required bool showStackedFilters,
  }) {
    _adjustPaneHeight(
      -details.delta.dy,
      showStackedFilters: showStackedFilters,
    );
  }

  List<String> _getAvailableServerNames() {
    if (identical(widget.logs, _cachedServerScanLogs) &&
        listEquals(widget.serverNames, _cachedServerScanInputNames)) {
      return _cachedAvailableServers;
    }
    final computed = _availableServerNames();
    _cachedServerScanLogs = widget.logs;
    _cachedServerScanInputNames = List<String>.of(widget.serverNames);
    _cachedAvailableServers = computed;
    return computed;
  }

  List<String> _availableServerNames() {
    final names = <String>{...widget.serverNames};
    for (final entry in widget.logs) {
      if (entry.server.isNotEmpty) {
        names.add(entry.server);
      }
    }
    return names.toList();
  }

  String _formatTimestamp(int epochMs) {
    if (epochMs <= 0) return '';
    final dt = DateTime.fromMillisecondsSinceEpoch(epochMs);
    String two(int n) => n.toString().padLeft(2, '0');
    String three(int n) => n.toString().padLeft(3, '0');
    return '${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}.${three(dt.millisecond)}';
  }

  String _formatCopyText(List<PreviewLogEntryView> entries) {
    final buf = StringBuffer();
    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      if (i > 0) buf.writeln();
      final ts = _formatTimestamp(entry.at);
      if (ts.isNotEmpty) {
        buf.write('$ts ');
      }
      buf.write('[${entry.server}] ${entry.line}');
    }
    return buf.toString();
  }

  Widget _buildLiveBadge(AppVisualTokens tokens, AppThemeData theme) {
    final isStreaming =
        widget.transportMode == PreviewLogTransportMode.streaming;
    final isPolling = widget.transportMode == PreviewLogTransportMode.polling;
    final label = isStreaming
        ? '实时流'
        : isPolling
        ? '轮询'
        : formatPreviewLogLineCount(widget.filteredLogs.length);
    final dotColor = isStreaming
        ? tokens.statusLive
        : isPolling
        ? tokens.statusWarning
        : (widget.runningCount > 0 ? tokens.statusLive : tokens.textTertiary);

    return Container(
      key: const Key('preview.logs.transportBadge'),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: tokens.canvas,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
        border: Border.all(color: tokens.hairline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
          ),
          const SizedBox(width: 4),
          Text(
            label,
            style: theme.typography.body.xs.copyWith(
              fontSize: 10,
              fontWeight: FontWeight.w500,
              color: tokens.textPrimary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterChips({
    required AppVisualTokens tokens,
    required AppThemeData theme,
    required List<String> servers,
  }) {
    final stdoutActive = widget.streamFilters.contains('stdout');
    final stderrActive = widget.streamFilters.contains('stderr');

    Widget chip({
      required Key key,
      required String label,
      required bool selected,
      required VoidCallback onTap,
      Color? activeTextColor,
      bool mono = false,
      bool outlined = false,
    }) {
      return FocusableInteractiveControl(
        key: key,
        button: true,
        selected: selected,
        semanticLabel: label,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            color: outlined
                ? (selected ? tokens.canvas : Colors.transparent)
                : (selected ? tokens.textPrimary : Colors.transparent),
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
            border: outlined
                ? Border.all(
                    color: selected ? tokens.borderSubtle : tokens.hairline,
                  )
                : null,
          ),
          child: Text(
            label,
            style:
                (mono
                        ? buildMonoTextStyle(
                            fontFamilyOverride: widget.monoFontFamily,
                            fontSize: 11,
                          )
                        : theme.typography.body.xs.copyWith(fontSize: 11))
                    .copyWith(
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                      color: outlined
                          ? (selected
                                ? (activeTextColor ?? tokens.textPrimary)
                                : tokens.textTertiary)
                          : (selected ? tokens.canvas : tokens.textSecondary),
                    ),
          ),
        ),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        chip(
          key: const Key('preview.logs.filter.server.all'),
          label: '全部',
          selected: widget.serverFilter == null,
          onTap: () => widget.onServerFilterChanged(null),
        ),
        for (final name in servers) ...[
          const SizedBox(width: 4),
          chip(
            key: Key('preview.logs.filter.server.$name'),
            label: name,
            selected: widget.serverFilter == name,
            onTap: () => widget.onServerFilterChanged(name),
          ),
        ],
        Container(
          width: 1,
          height: 14,
          margin: const EdgeInsets.symmetric(horizontal: 8),
          color: tokens.hairline,
        ),
        chip(
          key: const Key('preview.logs.filter.stream.stdout'),
          label: 'stdout',
          selected: stdoutActive,
          mono: true,
          outlined: true,
          onTap: () => widget.onToggleStreamFilter('stdout'),
        ),
        const SizedBox(width: 4),
        chip(
          key: const Key('preview.logs.filter.stream.stderr'),
          label: 'stderr',
          selected: stderrActive,
          mono: true,
          outlined: true,
          activeTextColor: tokens.dangerText,
          onTap: () => widget.onToggleStreamFilter('stderr'),
        ),
      ],
    );
  }

  TextSpan _buildLogLineSpan(
    PreviewLogEntryView entry,
    AppVisualTokens tokens,
    TextStyle baseStyle,
  ) {
    final isErr = entry.stream == 'stderr';
    final isSys = entry.stream == 'system' || entry.stream == 'verify';
    final ts = _formatTimestamp(entry.at);
    final lineColor = isErr
        ? tokens.dangerText
        : isSys
        ? tokens.statusInfo
        : tokens.textPrimary;
    final lineBg = isErr ? tokens.dangerSurface : null;

    return TextSpan(
      style: baseStyle,
      children: [
        if (ts.isNotEmpty)
          TextSpan(
            text: '$ts  ',
            style: TextStyle(
              color: isErr ? tokens.dangerText : tokens.textTertiary,
              backgroundColor: lineBg,
            ),
          ),
        TextSpan(
          text: '[${entry.server}]  ',
          style: TextStyle(
            color: isErr ? tokens.dangerText : tokens.textTertiary,
            fontWeight: FontWeight.w600,
            backgroundColor: lineBg,
          ),
        ),
        TextSpan(
          text: entry.line,
          style: TextStyle(
            color: lineColor,
            fontWeight: isErr ? FontWeight.w500 : FontWeight.w400,
            backgroundColor: lineBg,
          ),
        ),
      ],
    );
  }

  Widget _buildVirtualizedLogsList(
    AppVisualTokens tokens,
    List<PreviewLogEntryView> filtered,
  ) {
    final fontSize = widget.monoFontSize.clamp(10.0, 13.0);
    final baseStyle = buildMonoTextStyle(
      fontFamilyOverride: widget.monoFontFamily,
      fontSize: fontSize,
      height: 1.5,
      color: tokens.textPrimary,
    );

    // Every row re-injects the UniformSelectionArea's own registrar below the
    // ListView so each log entry stays an individual selectable leaf and
    // cross-line drag selections preserve newline separation.
    return UniformSelectionArea(
      key: const Key('preview.logs.selectableText'),
      child: Builder(
        builder: (context) {
          final registrar = SelectionContainer.maybeOf(context);
          return ListView.builder(
            controller: _scrollController,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            itemCount: filtered.length,
            itemBuilder: (context, index) {
              final entry = filtered[index];
              final row = Text.rich(
                _buildLogLineSpan(entry, tokens, baseStyle),
                key: ValueKey<String>('preview.logs.row.${entry.seq}.$index'),
              );
              return registrar == null
                  ? row
                  : SelectionRegistrarScope(registrar: registrar, child: row);
            },
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    widget.debugOnBuild?.call();
    final tokens = context.visualTokens;
    final theme = context.theme;
    final filtered = widget.filteredLogs;
    final servers = widget.open ? _getAvailableServerNames() : const <String>[];

    return Container(
      key: const Key('preview.logs.drawer'),
      decoration: BoxDecoration(
        color: tokens.codeHeader,
        border: Border(top: BorderSide(color: tokens.hairline)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final inlineFilters = widget.open && constraints.maxWidth >= 640;
          final showStackedFilters =
              widget.open && !inlineFilters && widget.maxViewportHeight >= 110;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.open)
                FocusableInteractiveControl(
                  key: const Key('preview.logs.resizeHandle'),
                  onTap: null,
                  button: false,
                  semanticLabel: '调整服务日志高度',
                  mouseCursor: SystemMouseCursors.resizeRow,
                  borderRadius: BorderRadius.zero,
                  onVerticalDragUpdate: (details) => _handleDragUpdate(
                    details,
                    showStackedFilters: showStackedFilters,
                  ),
                  shortcuts: const <ShortcutActivator, Intent>{
                    SingleActivator(LogicalKeyboardKey.arrowUp):
                        _ResizeLogsPaneIntent(24),
                    SingleActivator(LogicalKeyboardKey.arrowDown):
                        _ResizeLogsPaneIntent(-24),
                    SingleActivator(LogicalKeyboardKey.arrowUp, shift: true):
                        _ResizeLogsPaneIntent(48),
                    SingleActivator(LogicalKeyboardKey.arrowDown, shift: true):
                        _ResizeLogsPaneIntent(-48),
                  },
                  actions: <Type, Action<Intent>>{
                    _ResizeLogsPaneIntent:
                        CallbackAction<_ResizeLogsPaneIntent>(
                          onInvoke: (intent) {
                            _adjustPaneHeight(
                              intent.deltaHeight,
                              showStackedFilters: showStackedFilters,
                            );
                            return null;
                          },
                        ),
                  },
                  builder: (ctx, hovered, focused) => Container(
                    height: AppVisualTokens.minTargetSize,
                    decoration: BoxDecoration(
                      color: hovered || focused
                          ? tokens.hover
                          : tokens.softCard,
                      border: Border(
                        bottom: BorderSide(color: tokens.hairline),
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Container(
                      width: 32,
                      height: 3,
                      decoration: BoxDecoration(
                        color: hovered || focused
                            ? tokens.textSecondary
                            : tokens.borderSubtle,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusMicro,
                        ),
                      ),
                    ),
                  ),
                ),
              SizedBox(
                height: 36,
                child: Row(
                  children: [
                    FocusableInteractiveControl(
                      key: const Key('preview.logs.toggle'),
                      button: true,
                      semanticLabel: widget.open ? '收起服务日志' : '展开服务日志',
                      onTap: widget.onToggle,
                      builder: (ctx, hovered, _) => Container(
                        height: 36,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        color: hovered ? tokens.hover : Colors.transparent,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              LucideIcons.terminal,
                              size: 13,
                              color: tokens.textSecondary,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              previewServerLogsLabel,
                              style: theme.typography.body.xs.copyWith(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: tokens.textPrimary,
                              ),
                            ),
                            const SizedBox(width: 8),
                            _buildLiveBadge(tokens, theme),
                            if (widget.transportMode !=
                                PreviewLogTransportMode.idle) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: widget.runningCount > 0
                                      ? tokens.statusSuccessSurface
                                      : tokens.softCard,
                                  borderRadius: BorderRadius.circular(
                                    AppVisualTokens.radiusXs,
                                  ),
                                ),
                                child: Text(
                                  formatPreviewLogLineCount(filtered.length),
                                  style: theme.typography.body.xs.copyWith(
                                    fontSize: 10,
                                    color: widget.runningCount > 0
                                        ? tokens.statusSuccess
                                        : tokens.textTertiary,
                                  ),
                                ),
                              ),
                            ],
                            const SizedBox(width: 6),
                            Icon(
                              widget.open
                                  ? LucideIcons.chevronDown
                                  : LucideIcons.chevronUp,
                              size: 13,
                              color: tokens.textSecondary,
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (inlineFilters) ...[
                      Container(
                        width: 1,
                        height: 14,
                        margin: const EdgeInsets.only(right: 8),
                        color: tokens.hairline,
                      ),
                      Expanded(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: _buildFilterChips(
                            tokens: tokens,
                            theme: theme,
                            servers: servers,
                          ),
                        ),
                      ),
                    ] else
                      const Spacer(),
                    if (widget.open) ...[
                      FocusableInteractiveControl(
                        key: const Key('preview.logs.autoScroll'),
                        button: true,
                        selected: _autoScroll,
                        semanticLabel: _autoScroll ? '关闭自动滚动' : '开启自动滚动',
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusSm,
                        ),
                        onTap: _toggleAutoScroll,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: _autoScroll
                                ? tokens.canvas
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(
                              AppVisualTokens.radiusSm,
                            ),
                            border: Border.all(
                              color: _autoScroll
                                  ? tokens.borderSubtle
                                  : tokens.hairline,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                LucideIcons.pin,
                                size: 12,
                                color: _autoScroll
                                    ? tokens.textPrimary
                                    : tokens.textTertiary,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                '自动滚动',
                                style: theme.typography.body.xs.copyWith(
                                  fontSize: 11,
                                  color: _autoScroll
                                      ? tokens.textPrimary
                                      : tokens.textTertiary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      if (filtered.isNotEmpty)
                        CopyButton(
                          key: const Key('preview.logs.copy'),
                          textBuilder: () =>
                              _formatCopyText(widget.filteredLogs),
                        ),
                      if (filtered.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: AppIconButton.compact(
                            key: const Key('preview.logs.clear'),
                            semanticLabel: '清空日志',
                            tooltip: '清空日志',
                            onPress: widget.onClear,
                            child: Icon(
                              LucideIcons.trash2,
                              size: 12,
                              color: tokens.textSecondary,
                            ),
                          ),
                        )
                      else
                        const SizedBox(width: 8),
                    ],
                  ],
                ),
              ),
              if (showStackedFilters)
                Container(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
                  decoration: BoxDecoration(
                    border: Border(top: BorderSide(color: tokens.hairline)),
                  ),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: _buildFilterChips(
                      tokens: tokens,
                      theme: theme,
                      servers: servers,
                    ),
                  ),
                ),
              if (widget.open)
                ValueListenableBuilder<double>(
                  valueListenable: _paneHeight,
                  builder: (context, rawHeight, child) {
                    final contentHeight = _clampedHeight(
                      rawHeight,
                      showStackedFilters: showStackedFilters,
                    );
                    return Container(
                      key: const Key('preview.logs.content'),
                      height: contentHeight,
                      decoration: BoxDecoration(
                        color: tokens.codeBg,
                        border: Border(top: BorderSide(color: tokens.hairline)),
                      ),
                      child: child,
                    );
                  },
                  child: filtered.isEmpty
                      ? Center(
                          child: Text(
                            widget.logs.isEmpty ? '暂无服务日志输出' : '当前过滤条件下无匹配日志',
                            style: theme.typography.body.xs.copyWith(
                              color: tokens.textTertiary,
                            ),
                          ),
                        )
                      : _buildVirtualizedLogsList(tokens, filtered),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _ResizeLogsPaneIntent extends Intent {
  final double deltaHeight;

  const _ResizeLogsPaneIntent(this.deltaHeight);
}
