import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';

import '../../../core/platform/system_fonts.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/widgets/app_tooltip.dart';
import '../../../core/widgets/board_shortcut_isolation_scope.dart';
import '../../../core/widgets/dock_guardrails.dart';
import '../../../core/widgets/dock_toolbar.dart';
import '../../../core/widgets/live_status_region.dart';
import '../../../core/widgets/status_indicators.dart';
import '../adapter/terminal_adapter.dart';
import '../state/terminal_session_registry.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// M3 terminal tab: toolbar (status/cwd/clear/restart) above the ghostty
/// emulator view, wired through [TerminalTabSession].
class TerminalTab extends StatefulWidget {
  final String tabId;
  final String? cwd;
  final String? projectName;
  final String? pendingCommand;
  final int pendingCommandSeq;
  final String? monoFontFamily;
  final double monoFontSize;
  final ValueChanged<String>? onTitleChanged;
  final void Function(bool focused)? onFocusChanged;

  const TerminalTab({
    super.key,
    required this.tabId,
    this.cwd,
    this.projectName,
    this.pendingCommand,
    this.pendingCommandSeq = 0,
    this.monoFontFamily,
    required this.monoFontSize,
    this.onTitleChanged,
    this.onFocusChanged,
  });

  @override
  State<TerminalTab> createState() => _TerminalTabState();
}

class _TerminalTabState extends State<TerminalTab> {
  final FocusNode _focusNode = FocusNode(debugLabel: 'shell.terminal.input');
  final FocusNode _clearButtonFocusNode = FocusNode();
  TerminalTabSession? _session;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocus);
    HardwareKeyboard.instance.addHandler(_handleHardwareKey);
  }

  void _onFocus() {
    widget.onFocusChanged?.call(_focusNode.hasFocus);
  }

  bool _handleHardwareKey(KeyEvent event) {
    if (!mounted || !_focusNode.hasFocus) return false;
    if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.f6) {
      if (_clearButtonFocusNode.canRequestFocus) {
        _clearButtonFocusNode.requestFocus();
      } else {
        FocusScope.of(context).previousFocus();
      }
      return true;
    }
    return false;
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleHardwareKey);
    _session?.removeListener(_onSessionChanged);
    _focusNode.removeListener(_onFocus);
    final wasFocused = _focusNode.hasFocus;
    final onFocusChanged = widget.onFocusChanged;
    _focusNode.dispose();
    _clearButtonFocusNode.dispose();
    // Never call back synchronously during unmount: LobeShellView setState
    // while the widget tree is locked throws. Defer to after the frame.
    if (wasFocused && onFocusChanged != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        onFocusChanged(false);
      });
    }
    super.dispose();
  }

  void _applyStyle() {
    final session = _session;
    if (session == null || !kTerminalNativeSupported) return;
    session.adapter.applyStyle(
      theme: context.theme,
      monoFontFamily: widget.monoFontFamily,
      monoFontSize: widget.monoFontSize,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final registry = context.read<TerminalSessionRegistry?>();
    if (registry != null && _session == null) {
      _session = registry.sessionFor(
        tabId: widget.tabId,
        cwd: widget.cwd,
        projectName: widget.projectName,
        onTitleChanged: (title) => widget.onTitleChanged?.call(title),
      );
      _session!.addListener(_onSessionChanged);
      // Defer one frame so the terminal view has laid out and the adapter
      // already knows its real (cols, rows) before the hub session is created.
      final session = _session!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        session.ensureStarted();
        final cmd = widget.pendingCommand;
        if (cmd != null && cmd.isNotEmpty && widget.pendingCommandSeq > 0) {
          session.enqueueCommand(cmd, widget.pendingCommandSeq);
        }
      });
    }
    _applyStyle();
  }

  @override
  void didUpdateWidget(TerminalTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.monoFontFamily != widget.monoFontFamily ||
        oldWidget.monoFontSize != widget.monoFontSize) {
      _applyStyle();
    }
    if (widget.pendingCommand != null &&
        widget.pendingCommandSeq > 0 &&
        widget.pendingCommandSeq != oldWidget.pendingCommandSeq) {
      _session?.enqueueCommand(
        widget.pendingCommand!,
        widget.pendingCommandSeq,
      );
    }
  }

  void _onSessionChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final session = _session;
    if (session == null) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    final tokens = context.visualTokens;
    final isBusy =
        session.isRestarting ||
        session.status == TerminalSessionStatus.connecting;
    return BoardShortcutIsolationScope(
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DockToolbar(
              key: const Key('shell.terminal.toolbar'),
              minHeight: 32,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              leading: Row(
                children: [
                  _statusDot(tokens, session.status),
                  const SizedBox(width: 6),
                  LiveStatusRegion(
                    label: _liveStatusLabel(session),
                    kind: _statusKind(session.status),
                    child: Text(
                      _statusLabel(session),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.typography.body.xs.copyWith(
                        color: theme.colors.mutedForeground,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: AppTooltip(
                      message: session.cwd,
                      child: Text(
                        session.cwd,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.typography.body.xs.copyWith(
                          color: theme.colors.mutedForeground,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              trailingBuilder: (context, isCompact) {
                return Semantics(
                  container: true,
                  label: '按 F6 退出终端焦点',
                  excludeSemantics: true,
                  child: AppTooltip(
                    message: '按 F6 退出终端焦点',
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: isCompact ? 3 : 6,
                      ),
                      child: Text(
                        'F6 退出',
                        key: const Key('shell.terminal.focusExitHint'),
                        style: theme.typography.body.xs.copyWith(
                          color: theme.colors.mutedForeground,
                        ),
                      ),
                    ),
                  ),
                );
              },
              trailingActions: [
                DockToolbarAction(
                  key: const Key('shell.terminal.clearButton'),
                  focusNode: _clearButtonFocusNode,
                  icon: LucideIcons.eraser,
                  label: '清屏',
                  semanticLabel: '清屏',
                  onPress: kTerminalNativeSupported
                      ? () => session.adapter.clear()
                      : null,
                ),
                DockToolbarAction(
                  key: const Key('shell.terminal.restartButton'),
                  icon: LucideIcons.rotateCcw,
                  label: '重启终端',
                  semanticLabel: '重启终端',
                  onPress: isBusy
                      ? null
                      : () => unawaited(_handleRestartSession(session)),
                ),
              ],
            ),
            if (kTerminalNativeSupported &&
                session.status == TerminalSessionStatus.exited)
              DockStatusBanner.info(
                key: const Key('shell.terminal.exitedBanner'),
                icon: LucideIcons.terminal,
                message: '终端会话已退出 (代码 ${session.exitCode ?? 0})',
                actionLabel: '重启终端',
                actionKey: const Key('shell.terminal.exitedRestartButton'),
                actionBusy: isBusy,
                announce: false,
                margin: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                onAction: () => unawaited(session.restart()),
              ),
            Expanded(child: _buildBody(theme, session)),
          ],
        ),
      ),
    );
  }

  Future<void> _handleRestartSession(TerminalTabSession session) async {
    await DockActionConfirm.confirmAndRun(
      context,
      title: '重启运行中的终端？',
      description: '当前终端会话仍在运行，重启将终止现有进程并创建新的终端会话。',
      confirmLabel: '重启终端',
      destructive: true,
      busy:
          session.isRestarting ||
          session.status == TerminalSessionStatus.connecting,
      isBusy: () =>
          session.isRestarting ||
          session.status == TerminalSessionStatus.connecting,
      requireConfirm: session.status == TerminalSessionStatus.running,
      confirmButtonKey: const Key('shell.terminal.confirmRestartButton'),
      onConfirmed: () => session.restart(),
    );
  }

  Widget _buildBody(AppThemeData theme, TerminalTabSession session) {
    if (!kTerminalNativeSupported) {
      return session.adapter.buildView(
        key: const Key('shell.terminal.unsupported'),
        focusNode: _focusNode,
        context: context,
        textStyle: buildMonoTextStyle(
          fontFamilyOverride: widget.monoFontFamily,
          fontSize: widget.monoFontSize,
          height: 1.2,
          color: theme.colors.foreground,
        ),
      );
    }
    if (session.status == TerminalSessionStatus.error) {
      return Center(
        key: const Key('shell.terminal.errorPane'),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                LucideIcons.terminal,
                size: 28,
                color: theme.colors.mutedForeground,
              ),
              const SizedBox(height: 10),
              Text(
                session.errorMessage ?? '终端会话失败',
                textAlign: TextAlign.center,
                style: theme.typography.body.sm.copyWith(
                  color: theme.colors.destructive,
                ),
              ),
              const SizedBox(height: 10),
              SaButton.custom(
                key: const Key('shell.terminal.retryButton'),
                size: SaButtonSize.xs,
                variant: SaButtonVariant.outline,
                onPressed:
                    (session.isRestarting ||
                        session.status == TerminalSessionStatus.connecting)
                    ? null
                    : () => session.restart(),
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }
    return Container(
      color: theme.colors.background,
      child: session.adapter.buildView(
        key: Key('shell.terminal.view.${widget.tabId}'),
        focusNode: _focusNode,
        context: context,
        // Metrics must be re-read on every build: changing the configured
        // monospace family/size changes cell dimensions, which in turn changes
        // the cols/rows the ghostty layout computes.
        textStyle: buildMonoTextStyle(
          fontFamilyOverride: widget.monoFontFamily,
          fontSize: widget.monoFontSize,
          height: 1.2,
          color: theme.colors.foreground,
        ),
      ),
    );
  }

  Widget _statusDot(AppVisualTokens tokens, TerminalSessionStatus status) {
    final color = switch (status) {
      TerminalSessionStatus.running => statusToneColors(
        StatusTone.live,
        tokens,
      ).color,
      TerminalSessionStatus.connecting => tokens.statusInfo,
      TerminalSessionStatus.reconnecting => statusToneColors(
        StatusTone.warning,
        tokens,
      ).color,
      TerminalSessionStatus.exited => statusToneColors(
        StatusTone.muted,
        tokens,
      ).color,
      TerminalSessionStatus.error => statusToneColors(
        StatusTone.attention,
        tokens,
      ).color,
      TerminalSessionStatus.unsupported => statusToneColors(
        StatusTone.muted,
        tokens,
      ).color,
    };
    return Container(
      width: 7,
      height: 7,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }

  LiveStatusKind _statusKind(TerminalSessionStatus status) {
    return status == TerminalSessionStatus.error
        ? LiveStatusKind.alert
        : LiveStatusKind.status;
  }

  String _liveStatusLabel(TerminalTabSession session) {
    final status = _statusLabel(session);
    if (session.status == TerminalSessionStatus.error) {
      final detail = session.errorMessage?.trim();
      if (detail != null && detail.isNotEmpty) {
        return '终端状态：$status，$detail';
      }
    }
    return '终端状态：$status';
  }

  String _statusLabel(TerminalTabSession session) {
    return switch (session.status) {
      TerminalSessionStatus.running => '运行中',
      TerminalSessionStatus.connecting => '连接中…',
      TerminalSessionStatus.reconnecting => '重连中…',
      TerminalSessionStatus.exited => '已退出 (${session.exitCode ?? 0})',
      TerminalSessionStatus.error => '错误',
      TerminalSessionStatus.unsupported => '不支持',
    };
  }
}
