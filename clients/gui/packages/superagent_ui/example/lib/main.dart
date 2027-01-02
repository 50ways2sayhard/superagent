import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:superagent_ui/superagent_ui.dart';

void main() {
  runApp(const SuperAgentUiGalleryApp());
}

enum _GallerySection {
  tokens,
  base,
  atoms,
  composites,
  overlays,
  utility,
  markdown,
}

/// Pure `widgets.dart` preview & acceptance app for `package:superagent_ui`.
class SuperAgentUiGalleryApp extends StatefulWidget {
  const SuperAgentUiGalleryApp({super.key});

  @override
  State<SuperAgentUiGalleryApp> createState() => _SuperAgentUiGalleryAppState();
}

class _SuperAgentUiGalleryAppState extends State<SuperAgentUiGalleryApp> {
  final SaToastController _toastController = SaToastController();
  bool _dark = true;
  bool _reducedMotion = false;
  bool _sidebarCollapsed = false;
  _GallerySection _section = _GallerySection.utility;

  void _showToast(
    String msg, {
    SaToastVariant variant = SaToastVariant.info,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    _toastController.show(
      message: msg,
      variant: variant,
      actionLabel: actionLabel,
      onAction: onAction,
    );
  }

  @override
  void dispose() {
    _toastController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final brightness = _dark ? Brightness.dark : Brightness.light;
    final tokens = _dark ? SaTokens.dark : SaTokens.light;
    return WidgetsApp(
      title: 'SuperAgent UI Gallery',
      color: tokens.primary,
      debugShowCheckedModeBanner: false,
      pageRouteBuilder: <T>(RouteSettings settings, WidgetBuilder builder) =>
          PageRouteBuilder<T>(
            settings: settings,
            pageBuilder: (context, _, _) => builder(context),
          ),
      builder: (context, child) => SaTheme.fromBrightness(
        brightness: brightness,
        child: ColoredBox(
          color: tokens.background,
          child: child ?? const SizedBox.shrink(),
        ),
      ),
      home: _GalleryShell(
        dark: _dark,
        reducedMotion: _reducedMotion,
        sidebarCollapsed: _sidebarCollapsed,
        section: _section,
        toastController: _toastController,
        onToast: _showToast,
        onToggleTheme: () => setState(() => _dark = !_dark),
        onToggleMotion: () => setState(() => _reducedMotion = !_reducedMotion),
        onToggleSidebar: () =>
            setState(() => _sidebarCollapsed = !_sidebarCollapsed),
        onSelectSection: (s) => setState(() => _section = s),
      ),
    );
  }
}

class _GalleryShell extends StatelessWidget {
  const _GalleryShell({
    required this.dark,
    required this.reducedMotion,
    required this.sidebarCollapsed,
    required this.section,
    required this.toastController,
    required this.onToast,
    required this.onToggleTheme,
    required this.onToggleMotion,
    required this.onToggleSidebar,
    required this.onSelectSection,
  });

  final bool dark;
  final bool reducedMotion;
  final bool sidebarCollapsed;
  final _GallerySection section;
  final SaToastController toastController;
  final void Function(
    String message, {
    SaToastVariant variant,
    String? actionLabel,
    VoidCallback? onAction,
  })
  onToast;
  final VoidCallback onToggleTheme;
  final VoidCallback onToggleMotion;
  final VoidCallback onToggleSidebar;
  final ValueChanged<_GallerySection> onSelectSection;

  static const _items = <(_GallerySection, String, SaIconKind)>[
    (_GallerySection.tokens, '设计令牌与动效', SaIconKind.palette),
    (_GallerySection.base, '基础底座控件', SaIconKind.layers),
    (_GallerySection.atoms, '业务原子控件', SaIconKind.grain),
    (_GallerySection.composites, '核心业务控件', SaIconKind.widgets),
    (_GallerySection.overlays, '表单与浮层反馈', SaIconKind.tune),
    (_GallerySection.utility, '通用工具原子', SaIconKind.inventory),
    (_GallerySection.markdown, 'Markdown 排版', SaIconKind.fileText),
  ];

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final compact =
        MediaQuery.sizeOf(context).width < SaTokens.compactBreakpoint;

    return ColoredBox(
      color: t.background,
      child: Stack(
        children: <Widget>[
          Row(
            children: <Widget>[
              if (!compact)
                SaSidebarShell(
                  collapsed: sidebarCollapsed,
                  reducedMotionOverride: reducedMotion,
                  expandedChild: _buildExpandedSidebar(context),
                  railChild: _buildRailSidebar(context),
                ),
              Expanded(
                child: Column(
                  children: <Widget>[
                    _buildTopbar(context, compact),
                    if (compact) _buildCompactTabs(context),
                    Expanded(
                      child: SingleChildScrollView(
                        padding: EdgeInsets.symmetric(
                          horizontal: compact ? 16 : 28,
                          vertical: 24,
                        ),
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 920),
                            child: switch (section) {
                              _GallerySection.tokens => _TokensView(
                                reducedMotion: reducedMotion,
                              ),
                              _GallerySection.base => _BaseControlsView(
                                reducedMotion: reducedMotion,
                                onToast: (m) => onToast(m),
                              ),
                              _GallerySection.atoms => _AtomsView(
                                reducedMotion: reducedMotion,
                              ),
                              _GallerySection.composites => _CompositesView(
                                reducedMotion: reducedMotion,
                                onToast: (m) => onToast(m),
                              ),
                              _GallerySection.overlays => _OverlaysAndFormsView(
                                reducedMotion: reducedMotion,
                                onToast: onToast,
                              ),
                              _GallerySection.utility => _UtilityAtomsView(
                                reducedMotion: reducedMotion,
                                onToast: onToast,
                              ),
                              _GallerySection.markdown => _MarkdownSpecimenView(
                                reducedMotion: reducedMotion,
                                onToast: (m) => onToast(m),
                              ),
                            },
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          SaToastHost(controller: toastController),
        ],
      ),
    );
  }

  Widget _buildExpandedSidebar(BuildContext context) {
    final t = context.saTokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Container(
          height: 52,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: t.outlineVariant)),
          ),
          child: Row(
            children: <Widget>[
              Container(
                width: 24,
                height: 24,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: t.primary,
                  borderRadius: BorderRadius.circular(SaTokens.radiusSm),
                ),
                child: Text(
                  'SA',
                  style: SaTypography.monoSm.copyWith(
                    color: t.onPrimary,
                    fontWeight: FontWeight.w500,
                    fontSize: 11,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'SuperAgent UI',
                  style: SaTypography.titleMd.copyWith(color: t.onSurface),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              SaIconButton(
                icon: const SaIcon(SaIconKind.chevronsLeft, size: 16),
                semanticLabel: '折叠侧栏 (580ms)',
                size: 28,
                iconSize: 16,
                onPressed: onToggleSidebar,
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(8),
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
                child: Text(
                  'COMPONENT LIBRARY',
                  style: SaTypography.labelSm.copyWith(
                    color: t.onSurfaceVariant,
                    fontSize: 11,
                  ),
                ),
              ),
              for (final (sec, label, iconKind) in _items)
                _SidebarNavRow(
                  iconKind: iconKind,
                  label: label,
                  selected: sec == section,
                  onTap: () => onSelectSection(sec),
                ),
            ],
          ),
        ),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: t.outlineVariant)),
          ),
          child: Row(
            children: <Widget>[
              SaStatusDot(
                kind: SaStatusKind.running,
                reducedMotionOverride: reducedMotion,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'pure widgets.dart',
                  style: SaTypography.monoSm.copyWith(
                    color: t.onSurfaceVariant,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildRailSidebar(BuildContext context) {
    final t = context.saTokens;
    return Column(
      children: <Widget>[
        const SizedBox(height: 12),
        GestureDetector(
          onTap: onToggleSidebar,
          child: Container(
            width: 30,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: t.primary,
              borderRadius: BorderRadius.circular(SaTokens.radiusSm),
            ),
            child: Text(
              'SA',
              style: SaTypography.monoSm.copyWith(
                color: t.onPrimary,
                fontWeight: FontWeight.w500,
                fontSize: 11,
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Container(
          height: 1,
          margin: const EdgeInsets.symmetric(horizontal: 12),
          color: t.outlineVariant,
        ),
        const SizedBox(height: 8),
        for (final (sec, label, iconKind) in _items) ...<Widget>[
          SaIconButton(
            icon: SaIcon(iconKind, size: 17),
            semanticLabel: label,
            active: sec == section,
            size: 36,
            onPressed: () => onSelectSection(sec),
          ),
          const SizedBox(height: 4),
        ],
      ],
    );
  }

  Widget _buildTopbar(BuildContext context, bool compact) {
    final t = context.saTokens;
    final activeTitle = _items.firstWhere((e) => e.$1 == section).$2;
    return Container(
      height: 52,
      padding: EdgeInsets.symmetric(horizontal: compact ? 12 : 20),
      decoration: BoxDecoration(
        color: t.surface,
        border: Border(bottom: BorderSide(color: t.outlineVariant)),
      ),
      child: Row(
        children: <Widget>[
          if (!compact && sidebarCollapsed) ...<Widget>[
            SaIconButton(
              icon: const SaIcon(SaIconKind.chevronsRight, size: 16),
              semanticLabel: '展开侧栏',
              size: 30,
              iconSize: 16,
              onPressed: onToggleSidebar,
            ),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Row(
              children: <Widget>[
                Flexible(
                  child: Text(
                    activeTitle,
                    overflow: TextOverflow.ellipsis,
                    style: SaTypography.titleMd.copyWith(color: t.onSurface),
                  ),
                ),
                if (!compact) ...<Widget>[
                  const SizedBox(width: 8),
                  Text(
                    '/  pure widgets.dart',
                    style: SaTypography.monoSm.copyWith(
                      color: t.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
          SaButton(
            label: reducedMotion ? 'Motion: Reduced' : 'Motion: Full',
            variant: SaButtonVariant.ghost,
            size: SaButtonSize.sm,
            onPressed: onToggleMotion,
          ),
          const SizedBox(width: 8),
          SaButton(
            label: dark ? '浅色模式' : '深色模式',
            variant: SaButtonVariant.secondary,
            size: SaButtonSize.sm,
            leading: SaIcon(
              dark ? SaIconKind.sun : SaIconKind.moon,
              size: 14,
              color: t.onSurface,
            ),
            onPressed: onToggleTheme,
          ),
        ],
      ),
    );
  }

  Widget _buildCompactTabs(BuildContext context) {
    final t = context.saTokens;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: t.surface,
        border: Border(bottom: BorderSide(color: t.outlineVariant)),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: SaSegmentedTabs(
          items: <SaTabItem>[
            for (final (_, label, iconKind) in _items)
              SaTabItem(label: label, icon: SaIcon(iconKind, size: 14)),
          ],
          selectedIndex: _items.indexWhere((e) => e.$1 == section),
          onChanged: (idx) => onSelectSection(_items[idx].$1),
        ),
      ),
    );
  }
}

class _SidebarNavRow extends StatefulWidget {
  const _SidebarNavRow({
    required this.iconKind,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final SaIconKind iconKind;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_SidebarNavRow> createState() => _SidebarNavRowState();
}

class _SidebarNavRowState extends State<_SidebarNavRow> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final bg = (widget.selected || _pressed)
        ? t.surfaceContainerHigh
        : (_hovered
              ? t.surfaceContainer
              : t.surfaceContainer.withValues(alpha: 0));
    final fg = (widget.selected || _hovered || _pressed)
        ? t.onSurface
        : t.onSurfaceVariant;

    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() {
          _hovered = false;
          _pressed = false;
        }),
        child: GestureDetector(
          onTapDown: (_) => setState(() => _pressed = true),
          onTapUp: (_) => setState(() => _pressed = false),
          onTapCancel: () => setState(() => _pressed = false),
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: _pressed ? SaMotion.resizeHandle : SaMotion.navRow,
            curve: SaMotion.linear,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(SaTokens.radiusSm),
            ),
            child: Row(
              children: <Widget>[
                SaIcon(widget.iconKind, size: 16, color: fg),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.label,
                    overflow: TextOverflow.ellipsis,
                    style: SaTypography.labelLg.copyWith(color: fg),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.title, this.meta);

  final String title;
  final String meta;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: <Widget>[
        Flexible(
          child: Text(
            title,
            style: SaTypography.labelMd.copyWith(color: t.onSurface),
          ),
        ),
        const SizedBox(width: 12),
        Text(
          meta,
          style: SaTypography.monoSm.copyWith(color: t.onSurfaceVariant),
        ),
      ],
    );
  }
}

// =============================================================================
// Section 1: Tokens & Motion Lab
// =============================================================================
class _TokensView extends StatefulWidget {
  const _TokensView({required this.reducedMotion});

  final bool reducedMotion;

  @override
  State<_TokensView> createState() => _TokensViewState();
}

class _TokensViewState extends State<_TokensView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _lab = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 620),
  );

  @override
  void dispose() {
    _lab.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final swatches = <(String, Color, String)>[
      ('primary', t.primary, 'CTA / 主墨色'),
      ('secondary', t.secondary, '已验证 / 运行中'),
      ('tertiary', t.tertiary, '待决策 / 门禁'),
      ('error', t.error, '阻塞 / 冲突'),
      ('infoAccent', t.infoAccent, 'Light蓝 / Dark白'),
      ('surface', t.surface, '主表面'),
      ('container', t.surfaceContainer, '斑马纹 / 次容器'),
      ('outlineVariant', t.outlineVariant, '1px 发丝线'),
      ('calloutTertiary', t.calloutTertiaryWash, 'Light 40% / Dark 30%'),
      ('calloutError', t.calloutErrorWash, 'Light 45% / Dark 30%'),
      ('badgeWarningBg', t.badgeWarningBg, 'Dark 50% 容器'),
      ('badgeErrorBg', t.badgeErrorBg, 'Dark 50% 容器'),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const _SectionHeader('T1 · 色彩与半透明令牌', 'SaTokens.light / SaTokens.dark'),
        const SizedBox(height: 12),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: <Widget>[
            for (final (name, color, note) in swatches)
              Container(
                width: 218,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: t.surface,
                  borderRadius: BorderRadius.circular(SaTokens.radiusSm),
                  border: Border.all(color: t.outlineVariant),
                ),
                child: Row(
                  children: <Widget>[
                    Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: color,
                        borderRadius: BorderRadius.circular(SaTokens.radiusXs),
                        border: Border.all(color: t.outlineVariant),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            name,
                            style: SaTypography.monoSm.copyWith(
                              color: t.onSurface,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            note,
                            style: SaTypography.bodySm.copyWith(
                              color: t.onSurfaceVariant,
                              fontSize: 11,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
        const SizedBox(height: 28),
        const _SectionHeader('T2 · 动效节奏对照', 'SaMotion'),
        const SizedBox(height: 12),
        SaCard(
          low: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: <Widget>[
                  Text(
                    '重放对比 580ms / 420ms / 240ms / 140ms 曲线',
                    style: SaTypography.bodySm.copyWith(
                      color: t.onSurfaceVariant,
                    ),
                  ),
                  SaButton(
                    label: '重放动效',
                    variant: SaButtonVariant.secondary,
                    size: SaButtonSize.sm,
                    onPressed: () {
                      if (widget.reducedMotion) {
                        _lab.value = 1;
                      } else {
                        _lab.forward(from: 0);
                      }
                    },
                  ),
                ],
              ),
              const SizedBox(height: 16),
              _MotionTrack(
                animation: _lab,
                label: 'sidebar-shell · 580ms',
                durationMs: 580,
                curve: SaMotion.easePanel,
              ),
              const SizedBox(height: 10),
              _MotionTrack(
                animation: _lab,
                label: 'workspace-panel · 420ms',
                durationMs: 420,
                curve: SaMotion.easePanel,
              ),
              const SizedBox(height: 10),
              _MotionTrack(
                animation: _lab,
                label: 'disclosure · 240ms',
                durationMs: 240,
                curve: SaMotion.easePanel,
              ),
              const SizedBox(height: 10),
              _MotionTrack(
                animation: _lab,
                label: 'nav-row · 140ms',
                durationMs: 140,
                curve: SaMotion.linear,
              ),
            ],
          ),
        ),
        const SizedBox(height: 28),
        const _SectionHeader(
          'T3 · 字重与排版阶梯',
          'SaTypography · PingFang SC / JetBrains Mono',
        ),
        const SizedBox(height: 12),
        SaCard(
          low: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const _FontWeightRow(
                token: 'weightRegular (w400)',
                usage: '正文、表格单元格与长段说明',
                weight: SaTypography.weightRegular,
              ),
              Container(
                height: 1,
                margin: const EdgeInsets.symmetric(vertical: 12),
                color: t.outlineVariant,
              ),
              const _FontWeightRow(
                token: 'weightMedium (w500)',
                usage: '按钮、标签、徽章与侧栏导航',
                weight: SaTypography.weightMedium,
              ),
              Container(
                height: 1,
                margin: const EdgeInsets.symmetric(vertical: 12),
                color: t.outlineVariant,
              ),
              const _FontWeightRow(
                token: 'weightSemibold (w600)',
                usage: '页面标题、区块标题与关键结论',
                weight: SaTypography.weightSemibold,
              ),
              Container(
                height: 1,
                margin: const EdgeInsets.symmetric(vertical: 14),
                color: t.outlineVariant,
              ),
              _TypeScaleRow(
                token: 'displayLg · 36/44 · w600',
                sample: 'SuperAgent 工作台 01',
                style: SaTypography.displayLg.copyWith(color: t.onSurface),
              ),
              const SizedBox(height: 10),
              _TypeScaleRow(
                token: 'headlineMd · 20/26 · w600',
                sample: '计划修订四 · 审批门禁与派发链路',
                style: SaTypography.headlineMd.copyWith(color: t.onSurface),
              ),
              const SizedBox(height: 10),
              _TypeScaleRow(
                token: 'titleMd · 14/20 · w600',
                sample: '交叉审查中 · 双模式对比度已验证',
                style: SaTypography.titleMd.copyWith(color: t.onSurface),
              ),
              const SizedBox(height: 10),
              _TypeScaleRow(
                token: 'bodyMd · 13/20 · w400',
                sample: '正文中英混排 SuperAgent v0.6 单节点控制面，确保字重与基线稳定对齐。',
                style: SaTypography.bodyMd.copyWith(color: t.onSurface),
              ),
              const SizedBox(height: 10),
              _TypeScaleRow(
                token: 'monoSm · 11.5/16 · tabular',
                sample: 'T-8789d8ab · +142 -38 · 240ms · 98.6%',
                style: SaTypography.monoSm.copyWith(color: t.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _FontWeightRow extends StatelessWidget {
  const _FontWeightRow({
    required this.token,
    required this.usage,
    required this.weight,
  });

  final String token;
  final String usage;
  final FontWeight weight;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 16,
      runSpacing: 6,
      children: <Widget>[
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              token,
              style: SaTypography.monoSm.copyWith(color: t.onSurface),
            ),
            const SizedBox(height: 2),
            Text(
              usage,
              style: SaTypography.bodySm.copyWith(color: t.onSurfaceVariant),
            ),
          ],
        ),
        Text(
          '敏捷工作台 SuperAgent 0123456789',
          style: SaTypography.titleLg.copyWith(
            fontWeight: weight,
            color: t.onSurface,
          ),
        ),
      ],
    );
  }
}

class _TypeScaleRow extends StatelessWidget {
  const _TypeScaleRow({
    required this.token,
    required this.sample,
    required this.style,
  });

  final String token;
  final String sample;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          token,
          style: SaTypography.monoSm.copyWith(
            color: t.onSurfaceVariant,
            fontSize: 11,
          ),
        ),
        const SizedBox(height: 2),
        Text(sample, style: style),
      ],
    );
  }
}

class _MotionTrack extends StatelessWidget {
  const _MotionTrack({
    required this.animation,
    required this.label,
    required this.durationMs,
    required this.curve,
  });

  final Animation<double> animation;
  final String label;
  final int durationMs;
  final Curve curve;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    return Row(
      children: <Widget>[
        SizedBox(
          width: 174,
          child: Text(
            label,
            style: SaTypography.monoSm.copyWith(color: t.onSurface),
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              const puckW = 54.0;
              final travel = (constraints.maxWidth - puckW).clamp(0.0, 2000.0);
              return Container(
                height: 8,
                decoration: BoxDecoration(
                  color: t.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(SaTokens.radiusFull),
                ),
                child: AnimatedBuilder(
                  animation: animation,
                  builder: (context, _) {
                    final raw = (animation.value * 620 / durationMs).clamp(
                      0.0,
                      1.0,
                    );
                    final eased = curve.transform(raw);
                    return Align(
                      alignment: Alignment.centerLeft,
                      child: Transform.translate(
                        offset: Offset(travel * eased, 0),
                        child: Container(
                          width: puckW,
                          height: 8,
                          decoration: BoxDecoration(
                            color: t.primary,
                            borderRadius: BorderRadius.circular(
                              SaTokens.radiusFull,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

// =============================================================================
// Section 2: Base Controls (superagent_2)
// =============================================================================
class _BaseControlsView extends StatefulWidget {
  const _BaseControlsView({required this.reducedMotion, required this.onToast});

  final bool reducedMotion;
  final ValueChanged<String> onToast;

  @override
  State<_BaseControlsView> createState() => _BaseControlsViewState();
}

class _BaseControlsViewState extends State<_BaseControlsView> {
  final TextEditingController _portCtrl = TextEditingController(text: '70000');
  bool _portValid = false;

  @override
  void dispose() {
    _portCtrl.dispose();
    super.dispose();
  }

  void _validatePort(String v) {
    final n = int.tryParse(v.trim());
    setState(() => _portValid = n != null && n >= 1 && n <= 65535);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const _SectionHeader('01 · 按钮（SaButton / SaIconButton）', '5 variants'),
        const SizedBox(height: 12),
        SaCard(
          low: true,
          child: Wrap(
            spacing: 12,
            runSpacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              SaButton(
                label: '确认并执行',
                onPressed: () => widget.onToast('Primary clicked'),
              ),
              SaButton(
                label: '取消',
                variant: SaButtonVariant.secondary,
                onPressed: () => widget.onToast('Secondary clicked'),
              ),
              SaButton(
                label: '跳过此步',
                variant: SaButtonVariant.ghost,
                onPressed: () => widget.onToast('Ghost clicked'),
              ),
              SaButton(
                label: '删除钩子',
                variant: SaButtonVariant.destructive,
                onPressed: () => widget.onToast('Destructive clicked'),
              ),
              const SaButton(label: '合并 PR', onPressed: null),
              SaButton(
                label: '新建会话',
                leading: const SaIcon(SaIconKind.plus, size: 16),
                onPressed: () => widget.onToast('New session'),
              ),
              SaIconButton(
                icon: const SaIcon(SaIconKind.tune, size: 17),
                semanticLabel: '调整参数',
                bordered: true,
                onPressed: () => widget.onToast('Tune'),
              ),
              SaIconButton(
                icon: const SaIcon(SaIconKind.close, size: 17),
                semanticLabel: '关闭',
                onPressed: () => widget.onToast('Close'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        const _SectionHeader('02 · 状态徽章（SaBadge）', 'Numeric · Semantic'),
        const SizedBox(height: 12),
        const SaCard(
          low: true,
          child: Wrap(
            spacing: 10,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              SaBadge.numeric(3),
              SaBadge(label: '已验证', variant: SaBadgeVariant.success),
              SaBadge(label: '待确认 · 需人工拍板', variant: SaBadgeVariant.warning),
              SaBadge(label: '端口冲突', variant: SaBadgeVariant.error),
            ],
          ),
        ),
        const SizedBox(height: 24),
        const _SectionHeader('03 · 输入框与搜索栏（SaTextField）', 'EditableText'),
        const SizedBox(height: 12),
        SaCard(
          low: true,
          child: Column(
            children: <Widget>[
              const SaTextField(
                label: '工作目录',
                hint: 'project/superagent',
                helperText: '相对于当前工作区根目录。',
              ),
              const SizedBox(height: 14),
              SaTextField(
                label: '守护进程端口（实时校验 1–65535）',
                controller: _portCtrl,
                mono: true,
                keyboardType: TextInputType.number,
                onChanged: _validatePort,
                errorText: _portValid ? null : '请输入 1 至 65535 之间的有效端口。',
                successText: _portValid ? '端口格式有效，可用于本地守护进程。' : null,
              ),
              const SizedBox(height: 14),
              const SaTextField(
                label: '搜索产物',
                hint: 'SQLite lock timeout',
                leading: SaIcon(SaIconKind.search, size: 16),
                helperText: '支持按文件名或任务编号过滤。',
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        const _SectionHeader('04 · 排版层级与卡片（SaCard）', 'Inter + JetBrains Mono'),
        const SizedBox(height: 12),
        SaCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  Text(
                    'SuperAgent 主会话中枢',
                    style: SaTypography.headlineLg.copyWith(color: t.onSurface),
                  ),
                  const SaInlineCode('src/routes/error-map.ts (+14 -4)'),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                '正文使用 Inter 保持高密度信息下的清晰可读性；默认只读，敏感密钥导入后自动脱敏。',
                style: SaTypography.bodyMd.copyWith(color: t.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// =============================================================================
// Section 3: Atoms (superagent_3)
// =============================================================================
class _AtomsView extends StatefulWidget {
  const _AtomsView({required this.reducedMotion});

  final bool reducedMotion;

  @override
  State<_AtomsView> createState() => _AtomsViewState();
}

class _AtomsViewState extends State<_AtomsView> {
  SaDecisionGateState _gate = SaDecisionGateState.pending;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final dots = <(SaStatusKind, String, String)>[
      (SaStatusKind.running, '运行中', '脉冲扩散态'),
      (SaStatusKind.verified, '已验证', '结果可查收'),
      (SaStatusKind.pending, '待你决定', '人工门禁'),
      (SaStatusKind.blocked, '异常阻塞', '校验失败'),
      (SaStatusKind.idle, '静默待命', '等待前置'),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const _SectionHeader('05 · 状态指示点（SaStatusDot）', '1600ms easeOutCubic'),
        const SizedBox(height: 12),
        SaCard(
          low: true,
          child: Wrap(
            spacing: 10,
            runSpacing: 10,
            children: <Widget>[
              for (final (kind, label, sub) in dots)
                Container(
                  width: 156,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: t.surface,
                    borderRadius: BorderRadius.circular(SaTokens.radiusSm),
                    border: Border.all(color: t.outlineVariant),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          SaStatusDot(
                            kind: kind,
                            reducedMotionOverride: widget.reducedMotion,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            label,
                            style: SaTypography.labelMd.copyWith(
                              color: t.onSurface,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        sub,
                        style: SaTypography.monoSm.copyWith(
                          color: t.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        const _SectionHeader(
          '06 · 轻量类型标签（SaQuietTag）',
          'Zero-color de-noising',
        ),
        const SizedBox(height: 12),
        const SaCard(
          low: true,
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              SaQuietTag(label: '方案'),
              SaQuietTag(label: '变更'),
              SaQuietTag(label: '验证'),
              SaQuietTag(label: '规范'),
              SaQuietTag(label: '只读', variant: SaQuietTagVariant.muted),
              SaQuietTag(label: '已归档', variant: SaQuietTagVariant.muted),
              SaQuietTag(
                label: 'PLAN-040',
                variant: SaQuietTagVariant.muted,
                mono: true,
              ),
              SaBadge(label: '待确认', variant: SaBadgeVariant.warning),
            ],
          ),
        ),
        const SizedBox(height: 24),
        const _SectionHeader(
          '07 · 半透明语义提示条（SaCallout）',
          'Dark 30% · Light 40% wash',
        ),
        const SizedBox(height: 12),
        SaDecisionGate(
          state: _gate,
          title: switch (_gate) {
            SaDecisionGateState.pending => '审批门禁 · pending_review → executing',
            SaDecisionGateState.approved => '已批准执行 · executing',
            SaDecisionGateState.rejected => '已退回修订 · draft',
          },
          description: switch (_gate) {
            SaDecisionGateState.pending => '计划修订四已通过边界检查，批准后将派发 2 个只读验证子工单。',
            SaDecisionGateState.approved => '已派发 2 个只读验证子工单，预计 15s 内返回结果。',
            SaDecisionGateState.rejected => '已要求规划代理补充回滚方案后再提交审批。',
          },
          reducedMotionOverride: widget.reducedMotion,
          onApprove: () => setState(() => _gate = SaDecisionGateState.approved),
          onReject: () => setState(() => _gate = SaDecisionGateState.rejected),
        ),
        const SizedBox(height: 12),
        SaCallout(
          tone: SaCalloutTone.error,
          title: '门禁拦截 · 2 项类型校验未通过',
          body: const Text('检测到 error-map.ts 缺少超时分支映射，已暂停自动合并并等待修复。'),
          reducedMotionOverride: widget.reducedMotion,
          trailing: SaButton(
            label: '重置门禁',
            variant: SaButtonVariant.secondary,
            size: SaButtonSize.sm,
            onPressed: () =>
                setState(() => _gate = SaDecisionGateState.pending),
          ),
        ),
        const SizedBox(height: 12),
        SaCallout(
          tone: SaCalloutTone.secondary,
          title: '交叉审查已通过',
          body: const Text('3 个并行子任务已完成差异比对与单元测试，结果已汇总至主会话。'),
          reducedMotionOverride: widget.reducedMotion,
        ),
        const SizedBox(height: 12),
        SaCallout(
          tone: SaCalloutTone.info,
          title: '只读沙箱已启用（Dark 标题 #FFFFFF）',
          body: const Text('当前诊断工单仅允许读取工作区文件，任何写入操作都会触发人工审批门禁。'),
          reducedMotionOverride: widget.reducedMotion,
        ),
      ],
    );
  }
}

// =============================================================================
// Section 4: Core Composites (superagent_1)
// =============================================================================
class _CompositesView extends StatefulWidget {
  const _CompositesView({required this.reducedMotion, required this.onToast});

  final bool reducedMotion;
  final ValueChanged<String> onToast;

  @override
  State<_CompositesView> createState() => _CompositesViewState();
}

class _CompositesViewState extends State<_CompositesView> {
  int _modeTab = 0;
  int _dockTab = 0;
  SaDecisionGateState _gate = SaDecisionGateState.pending;

  @override
  Widget build(BuildContext context) {
    final artifacts = <SaArtifactItem>[
      SaArtifactItem(
        title: '测试直连 PlanSession 起草与门禁验证矩阵',
        meta: 'Coder · 修订四 · 12-10 01:15',
        tag: '蓝图 ›',
        pinned: true,
        onTap: () => setState(() => _modeTab = 1),
      ),
      const SaArtifactItem(
        title: 'dispatch_task.patch',
        meta: 'Coder · +69 -8 · 12-10 01:12',
        tag: 'Diff',
        icon: SaIcon(SaIconKind.commit, size: 15),
      ),
      const SaArtifactItem(
        title: 'verification-matrix-rev4.md',
        meta: 'Reviewer · 8/9 passed · 12-10 01:14',
        tag: '报告',
        icon: SaIcon(SaIconKind.factCheck, size: 15),
      ),
      const SaArtifactItem(
        title: 'pending_review 状态机边界检查',
        meta: 'Reviewer · 1 条待确认 · 12-10 01:11',
        tag: '待确认',
        highlight: true,
        icon: SaIcon(SaIconKind.chat, size: 15),
      ),
      const SaArtifactItem(
        title: 'gate-response-08.log',
        meta: 'Runner · exit 1 (expected) · 12-10 01:09',
        tag: '日志',
        icon: SaIcon(SaIconKind.terminal, size: 15),
      ),
      const SaArtifactItem(
        title: 'plan-session-schema.json',
        meta: 'Coder · 14.2 KB · 12-10 00:58',
        tag: 'Schema',
        icon: SaIcon(SaIconKind.code, size: 15),
      ),
      const SaArtifactItem(
        title: 'PlanSession 直连路由调研笔记',
        meta: 'Researcher · 3 min read · 12-10 00:46',
        tag: '调研',
        icon: SaIcon(SaIconKind.search, size: 15),
      ),
      const SaArtifactItem(
        title: 'rollback-plan-session.md',
        meta: 'Coder · 2 steps · 12-10 00:42',
        tag: '预案',
        icon: SaIcon(SaIconKind.history, size: 15),
      ),
      const SaArtifactItem(
        title: 'debug-bundle-T-8789d8ab.json',
        meta: 'sa_debug · readonly · 12-10 00:39',
        tag: 'Bundle',
        icon: SaIcon(SaIconKind.inventory, size: 15),
      ),
      const SaArtifactItem(
        title: 'reconnect-jitter-benchmark.csv',
        meta: 'Researcher · p99 142ms · 12-10 00:31',
        tag: '数据',
        icon: SaIcon(SaIconKind.chart, size: 15),
      ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const _SectionHeader(
          '08 · 并行任务分发条 & 人工决策门禁卡',
          'Main Session · Signal-first',
        ),
        const SizedBox(height: 12),
        SaDispatchStrip(
          title: '主会话并行派发',
          summary: '1 已验证 · 1 运行中 · 1 待你决定',
          reducedMotionOverride: widget.reducedMotion,
          items: <SaDispatchItem>[
            SaDispatchItem(
              id: '#142',
              title: 'SSE reconnect backoff & jitter',
              status: SaStatusKind.verified,
              badgeLabel: '已验证',
              badgeVariant: SaBadgeVariant.success,
              metaText: '+14 -4',
              highlightMeta: true,
              onTap: () => widget.onToast('打开任务 #142'),
            ),
            SaDispatchItem(
              id: '#138',
              title: 'Dark-mode GFM table zebra parity',
              status: SaStatusKind.running,
              metaText: '交叉审查 · PLAN-040',
              onTap: () => widget.onToast('打开任务 #138'),
            ),
            SaDispatchItem(
              id: '#141',
              title: 'Approve github:post_review scope',
              status: SaStatusKind.pending,
              badgeLabel: '待你决定',
              badgeVariant: SaBadgeVariant.warning,
              metaText: 'PLAN-041',
              onTap: () => widget.onToast('打开任务 #141'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        SaDecisionGate(
          state: _gate,
          title: _gate == SaDecisionGateState.approved
              ? '已批准 · executing'
              : '审批门禁 · pending_review → executing',
          description: _gate == SaDecisionGateState.approved
              ? '已通过人工审批门禁，正在派发 2 个只读验证子工单。'
              : '计划修订四已通过边界检查，批准后将派发 2 个只读验证子工单。',
          reducedMotionOverride: widget.reducedMotion,
          onApprove: () => setState(() => _gate = SaDecisionGateState.approved),
          onReject: () => setState(() => _gate = SaDecisionGateState.rejected),
        ),
        const SizedBox(height: 24),
        const _SectionHeader('09 · 折叠式工具调用披露条', '240ms ease-panel'),
        const SizedBox(height: 12),
        SaToolDisclosure(
          title: '调用了 4 个工具',
          summary: '3 ok · 1 gate',
          initiallyExpanded: true,
          reducedMotionOverride: widget.reducedMotion,
          logs: const <String>[
            'plan_read · plansession-draft.md (ok · 12ms)',
            'dispatch_task · dry_run=false (blocked · gate)',
            'plan_update · rev=4, table(9) (ok · 28ms)',
            'sa_debug_state · T-8789d8ab (readonly · 9ms)',
          ],
        ),
        const SizedBox(height: 24),
        const _SectionHeader('10 · 分段切换 & 右栏收敛 Tab', '140ms linear'),
        const SizedBox(height: 12),
        SaCard(
          low: true,
          child: Wrap(
            spacing: 16,
            runSpacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: <Widget>[
              Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  SaSegmentedTabs(
                    items: const <SaTabItem>[
                      SaTabItem(label: '执行'),
                      SaTabItem(label: '蓝图'),
                    ],
                    selectedIndex: _modeTab,
                    onChanged: (i) => setState(() => _modeTab = i),
                  ),
                  const SizedBox(width: 12),
                  const SaBadge(label: '待确认', variant: SaBadgeVariant.warning),
                ],
              ),
              SaSegmentedTabs(
                items: const <SaTabItem>[
                  SaTabItem(
                    label: '计划产出',
                    icon: SaIcon(SaIconKind.list, size: 14),
                    count: 10,
                  ),
                  SaTabItem(
                    label: '上下文',
                    icon: SaIcon(SaIconKind.info, size: 14),
                  ),
                ],
                selectedIndex: _dockTab,
                onChanged: (i) => setState(() => _dockTab = i),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        const _SectionHeader(
          '11 · 右栏产物列表（置顶主卡 + 发丝线行）',
          'SaArtifactList · 10 items',
        ),
        const SizedBox(height: 12),
        SaCard(
          low: true,
          child: SaArtifactList(title: '核心产物', items: artifacts),
        ),
        const SizedBox(height: 24),
        const _SectionHeader('12 · 作用域隔离输入框（SaComposer）', 'Scoped Channel'),
        const SizedBox(height: 12),
        SaComposer(
          scopeLabel: '@plan:plansession',
          projectTag: 'superagent',
          scopeHint: '仅发送至本计划频道',
          placeholder: '在 @plan:plansession 中追问、补充说明或反馈修改…',
          onAttach: () => widget.onToast('添加附件'),
          onMention: () => widget.onToast('提及 @Coder'),
          onSubmit: (text) => widget.onToast('已发送：$text'),
        ),
        const SizedBox(height: 24),
        const _SectionHeader(
          '13 · 自动补全浮层（SaAutocomplete）',
          'Auto Above/Below · Keyboard Nav',
        ),
        const SizedBox(height: 12),
        SaAutocomplete(
          leading: const SaIcon(SaIconKind.atSign, size: 15),
          headerIcon: const SaIcon(SaIconKind.atSign, size: 14),
          headerTitle: '输入 @ 可指定角色、项目或附加文件',
          hint: '输入 @ 选择项目、角色或计划（底部自动向上弹出）…',
          groups: _mentionGroups(context, widget.reducedMotion),
          reducedMotionOverride: widget.reducedMotion,
          onSelected: (opt) => widget.onToast('已插入：${opt.token}'),
          onSubmitted: (q) => widget.onToast('发送：$q'),
        ),
        const SizedBox(height: 48),
      ],
    );
  }
}

List<SaAutocompleteGroup> _mentionGroups(
  BuildContext context,
  bool reducedMotion,
) {
  final t = context.saTokens;
  Widget pill(
    String label, {
    Widget? leading,
    Color? bg,
    Color? fg,
    Color? borderColor,
  }) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
    decoration: BoxDecoration(
      color: bg ?? (t.isDark ? t.surfaceContainerHigh : t.surfaceContainer),
      borderRadius: BorderRadius.circular(SaTokens.radiusFull),
      border: borderColor != null ? Border.all(color: borderColor) : null,
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (leading != null) ...<Widget>[leading, const SizedBox(width: 6)],
        Text(
          label,
          textHeightBehavior: SaTypography.textHeightBehavior,
          style: SaTypography.labelSm.copyWith(color: fg ?? t.onSurfaceVariant),
        ),
      ],
    ),
  );

  return <SaAutocompleteGroup>[
    SaAutocompleteGroup(
      items: <SaAutocompleteOption>[
        SaAutocompleteOption(
          title: '@superagent',
          token: '@superagent',
          description: '/Users/gjt/Documents/projects/superagent',
          monoDescription: true,
          icon: const SaIcon(SaIconKind.folder),
          trailing: pill(
            '负责人: Coder',
            leading: SaStatusDot(
              kind: SaStatusKind.verified,
              size: 6,
              reducedMotionOverride: reducedMotion,
            ),
            bg: t.isDark ? t.surface : t.surfaceContainerHigh,
            fg: t.onSurface,
            borderColor: t.isDark
                ? t.onSurface.withValues(alpha: 0.12)
                : t.outlineVariant,
          ),
          keywords: const <String>['project', 'repo'],
        ),
        SaAutocompleteOption(
          title: '@日常助理',
          token: '@日常助理',
          description: '你是一位可靠、高效的日常助理，负责端到端处理各类日常事务：信息查询与调研、文案起草与润色…',
          icon: const SaIcon(SaIconKind.headset),
          iconInCircle: true,
          trailing: pill(
            '角色',
            borderColor: t.isDark ? t.onSurface.withValues(alpha: 0.10) : null,
          ),
          keywords: const <String>['assistant', 'role'],
        ),
        SaAutocompleteOption(
          title: '@Coder',
          token: '@Coder',
          description: '你是资深软件工程师，负责端到端交付代码开发、缺陷排查、重构与技术方案实现。',
          icon: const SaIcon(SaIconKind.code),
          iconInCircle: true,
          trailing: pill(
            '角色',
            borderColor: t.isDark ? t.onSurface.withValues(alpha: 0.10) : null,
          ),
          keywords: const <String>['engineer', 'role'],
        ),
        SaAutocompleteOption(
          title: '@reviewer',
          token: '@reviewer',
          description: '你是资深代码审查工程师，负责以只读方式严格把关代码改动质量与回归风险，不直接修改业务代码。',
          icon: const SaIcon(SaIconKind.verified),
          iconInCircle: true,
          trailing: pill(
            '角色',
            borderColor: t.isDark ? t.onSurface.withValues(alpha: 0.10) : null,
          ),
          keywords: const <String>['review', 'role'],
        ),
        SaAutocompleteOption(
          title: '@plan:plansession',
          token: '@plan:plansession',
          description: '测试直连 PlanSession 起草与门禁验证矩阵 · 修订四',
          icon: const SaIcon(SaIconKind.factCheck),
          iconInCircle: true,
          trailing: pill('待确认', bg: t.badgeWarningBg, fg: t.badgeWarningFg),
          keywords: const <String>['plan', 'pending'],
        ),
      ],
    ),
  ];
}

// =============================================================================
// Section 5: GFM Markdown Typography Specimen (M1)
// =============================================================================
class _MarkdownSpecimenView extends StatelessWidget {
  const _MarkdownSpecimenView({
    required this.reducedMotion,
    required this.onToast,
  });

  final bool reducedMotion;
  final ValueChanged<String> onToast;

  static const _gateErrorText =
      'cannot dispatch_task while plan is in pending_review status; '
      'human approval is required first';

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final outerRadius = BorderRadius.circular(SaTokens.radiusDefault);
    final innerRadius = BorderRadius.circular(SaTokens.radiusDefault - 1);

    const tableRows = <(String, Widget, String, SaBadgeVariant)>[
      ('06', Text('Artifact 版本快照写入与侧栏回显'), '已验证', SaBadgeVariant.success),
      ('07', Text('计划频道消息隔离（不污染主会话流）'), '已验证', SaBadgeVariant.success),
      (
        '08',
        Wrap(
          spacing: 5,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            SaInlineCode('pending_review'),
            Text('下'),
            SaInlineCode('dispatch_task'),
            Text('门禁拦截'),
          ],
        ),
        '已验证',
        SaBadgeVariant.success,
      ),
      ('09', Text('人工审批后派发只读子工单并回收报告'), '待验证', SaBadgeVariant.warning),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const _SectionHeader(
          'M1 · GFM Markdown 排版标本',
          'Dual-Mode Contrast Verified',
        ),
        const SizedBox(height: 12),
        SaCard(
          padding: const EdgeInsets.all(SaTokens.spaceXl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                '验证点矩阵与门禁返回',
                style: SaTypography.headlineMd.copyWith(color: t.onSurface),
              ),
              const SizedBox(height: 10),
              Container(height: 1, color: t.outlineVariant),
              const SizedBox(height: 14),
              Text.rich(
                TextSpan(
                  style: SaTypography.bodyLg.copyWith(color: t.onSurface),
                  children: <InlineSpan>[
                    const TextSpan(text: '行内代码如 '),
                    const WidgetSpan(
                      alignment: PlaceholderAlignment.middle,
                      child: SaInlineCode('dispatch_task'),
                    ),
                    const TextSpan(text: ' 采用等宽字体与细线边框；链接在浅色模式使用钴蓝，在深色模式使用 '),
                    TextSpan(
                      text: '白色下划线高对比链接',
                      style: TextStyle(
                        color: t.linkColor,
                        fontWeight: SaTypography.weightMedium,
                        decoration: t.linkUnderline
                            ? TextDecoration.underline
                            : TextDecoration.none,
                        decorationColor: t.linkColor,
                      ),
                    ),
                    const TextSpan(text: ' 以满足 WCAG AA（>= 4.5:1）。'),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              // Blockquote
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  border: Border(left: BorderSide(color: t.outline, width: 3)),
                ),
                child: Text(
                  '引用块用于摘录外部约束或审查结论；正文中英混排统一走 PingFang SC 与 '
                  'even 行高分布，避免基线上下偏移。',
                  style: SaTypography.bodyMd.copyWith(
                    color: t.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Text(
                'GFM 提示块（Alerts）',
                style: SaTypography.titleLg.copyWith(color: t.onSurface),
              ),
              const SizedBox(height: 10),
              SaCallout(
                tone: SaCalloutTone.info,
                title: 'NOTE · 双模式对比度约束',
                body: const Text('浅色模式使用钴蓝标题，深色模式标题保持纯白 #FFFFFF，避免暗色蓝字对比度不足。'),
                reducedMotionOverride: reducedMotion,
              ),
              const SizedBox(height: 10),
              SaCallout(
                tone: SaCalloutTone.tertiary,
                title: 'WARNING · 审批门禁未通过',
                body: const Text('当前计划仍处于 pending_review 状态，不可绕过人工确认直接派发写任务。'),
                reducedMotionOverride: reducedMotion,
              ),
              const SizedBox(height: 18),
              Text(
                '验证清单（Task List）',
                style: SaTypography.titleLg.copyWith(color: t.onSurface),
              ),
              const SizedBox(height: 10),
              const _MdTaskRow(checked: true, text: '核对 Light / Dark 斑马纹背景色值'),
              const SizedBox(height: 6),
              const _MdTaskRow(checked: true, text: '校验表格与代码块圆角边框无遮挡'),
              const SizedBox(height: 6),
              const _MdTaskRow(
                checked: false,
                text: '在 macOS 与 Web Release 产物回归',
              ),
              const SizedBox(height: 18),
              Text(
                '验证矩阵（Table）',
                style: SaTypography.titleLg.copyWith(color: t.onSurface),
              ),
              const SizedBox(height: 10),
              Container(
                decoration: BoxDecoration(
                  color: t.surface,
                  borderRadius: outerRadius,
                ),
                foregroundDecoration: BoxDecoration(
                  borderRadius: outerRadius,
                  border: Border.all(color: t.outlineVariant),
                ),
                child: ClipRRect(
                  borderRadius: innerRadius,
                  child: Column(
                    children: <Widget>[
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: t.surfaceContainerLow,
                          border: Border(
                            bottom: BorderSide(color: t.outlineVariant),
                          ),
                        ),
                        child: Row(
                          children: <Widget>[
                            SizedBox(
                              width: 48,
                              child: Text(
                                '编号',
                                style: SaTypography.labelSm.copyWith(
                                  color: t.onSurfaceVariant,
                                  fontWeight: SaTypography.weightSemibold,
                                ),
                              ),
                            ),
                            Expanded(
                              child: Text(
                                '验证项',
                                style: SaTypography.labelSm.copyWith(
                                  color: t.onSurfaceVariant,
                                  fontWeight: SaTypography.weightSemibold,
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            SizedBox(
                              width: 68,
                              child: Align(
                                alignment: Alignment.centerRight,
                                child: Text(
                                  '状态',
                                  style: SaTypography.labelSm.copyWith(
                                    color: t.onSurfaceVariant,
                                    fontWeight: SaTypography.weightSemibold,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      for (var i = 0; i < tableRows.length; i++)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: i.isOdd ? t.tableStripe : t.surface,
                            border: i == 0
                                ? null
                                : Border(
                                    top: BorderSide(color: t.outlineVariant),
                                  ),
                          ),
                          child: Row(
                            children: <Widget>[
                              SizedBox(
                                width: 48,
                                child: Text(
                                  tableRows[i].$1,
                                  style: SaTypography.monoSm.copyWith(
                                    color: t.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              Expanded(
                                child: DefaultTextStyle.merge(
                                  style: SaTypography.bodyMd.copyWith(
                                    color: t.onSurface,
                                  ),
                                  child: tableRows[i].$2,
                                ),
                              ),
                              const SizedBox(width: 12),
                              SaBadge(
                                label: tableRows[i].$3,
                                variant: tableRows[i].$4,
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 18),
              // Fenced code block
              Container(
                decoration: BoxDecoration(
                  color: t.codeBg,
                  borderRadius: outerRadius,
                ),
                foregroundDecoration: BoxDecoration(
                  borderRadius: outerRadius,
                  border: Border.all(color: t.outlineVariant),
                ),
                child: ClipRRect(
                  borderRadius: innerRadius,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: t.surfaceContainerLow,
                          border: Border(
                            bottom: BorderSide(color: t.outlineVariant),
                          ),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: <Widget>[
                            Expanded(
                              child: Text(
                                'text · approval-gate response',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: SaTypography.monoSm.copyWith(
                                  color: t.onSurfaceVariant,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            SaButton(
                              label: 'Copy',
                              variant: SaButtonVariant.ghost,
                              size: SaButtonSize.sm,
                              onPressed: () {
                                Clipboard.setData(
                                  const ClipboardData(text: _gateErrorText),
                                );
                                onToast('已复制门禁返回文本');
                              },
                            ),
                          ],
                        ),
                      ),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.all(14),
                        child: Text(
                          _gateErrorText,
                          style: SaTypography.monoMd.copyWith(
                            color: t.onSurface,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _MdTaskRow extends StatelessWidget {
  const _MdTaskRow({required this.checked, required this.text});

  final bool checked;
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    return Row(
      children: <Widget>[
        SaCheckbox(value: checked, onChanged: (_) {}),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: SaTypography.bodyMd.copyWith(
              color: checked ? t.onSurfaceVariant : t.onSurface,
              decoration: checked ? TextDecoration.lineThrough : null,
            ),
          ),
        ),
      ],
    );
  }
}

// =============================================================================
// Section 6: Forms, Overlays & Feedback (docs/components/*.md)
// =============================================================================
class _OverlaysAndFormsView extends StatefulWidget {
  const _OverlaysAndFormsView({
    required this.reducedMotion,
    required this.onToast,
  });

  final bool reducedMotion;
  final void Function(
    String message, {
    SaToastVariant variant,
    String? actionLabel,
    VoidCallback? onAction,
  })
  onToast;

  @override
  State<_OverlaysAndFormsView> createState() => _OverlaysAndFormsViewState();
}

class _OverlaysAndFormsViewState extends State<_OverlaysAndFormsView> {
  bool _autoCheck = true;
  bool _sandboxNet = false;
  bool? _triCheck;
  bool _cbA = true;
  bool _cbB = false;
  String _model = 'claude-sonnet-4';
  double _progress = 0.64;
  int _selectedTile = 0;
  final List<String> _chips = <String>[
    '@plan:plansession',
    'src/routes/error-map.ts',
    'superagent',
  ];

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const _SectionHeader(
          '14 · 分组列表与开关（SaListGroup / SaSwitch / SaCheckbox）',
          'docs/design/components',
        ),
        const SizedBox(height: 12),
        SaListGroup(
          header: '运行偏好与执行策略',
          children: <Widget>[
            SaListTile(
              leading: const SaIcon(SaIconKind.verified),
              title: '自动执行基线检查',
              subtitle: '每次合并前运行 format / analyze / test',
              selected: _selectedTile == 0,
              onTap: () => setState(() => _selectedTile = 0),
              trailing: SaSwitch(
                value: _autoCheck,
                reducedMotionOverride: widget.reducedMotion,
                onChanged: (v) => setState(() => _autoCheck = v),
              ),
            ),
            SaListTile(
              leading: const SaIcon(SaIconKind.terminal),
              title: '沙箱联网权限',
              subtitle: '默认禁用以隔离不可信依赖安装',
              selected: _selectedTile == 1,
              onTap: () => setState(() => _selectedTile = 1),
              trailing: SaSwitch(
                value: _sandboxNet,
                reducedMotionOverride: widget.reducedMotion,
                onChanged: (v) => setState(() => _sandboxNet = v),
              ),
            ),
            const SaListTile(
              leading: SaIcon(SaIconKind.archive),
              title: '远程集群同步（已弃用）',
              subtitle: 'v0.6 单节点边界下不可启用',
              disabled: true,
              trailing: SaBadge(label: '只读', variant: SaBadgeVariant.neutral),
            ),
          ],
        ),
        const SizedBox(height: 14),
        SaCard(
          low: true,
          child: Wrap(
            spacing: 20,
            runSpacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              SaCheckbox(
                value: _cbA,
                label: '已选状态',
                onChanged: (v) => setState(() => _cbA = v ?? false),
              ),
              SaCheckbox(
                value: _cbB,
                label: '未选状态',
                onChanged: (v) => setState(() => _cbB = v ?? false),
              ),
              SaCheckbox(
                value: _triCheck,
                tristate: true,
                label: '半选（Indeterminate）',
                onChanged: (v) => setState(() => _triCheck = v),
              ),
              const SaCheckbox(value: true, label: '禁用态', onChanged: null),
            ],
          ),
        ),
        const SizedBox(height: 24),
        const _SectionHeader(
          '15 · 选择器、菜单与弹窗（SaSelect / SaMenu / SaDialog）',
          'OverlayPortal · Unified Surface',
        ),
        const SizedBox(height: 12),
        SaCard(
          low: true,
          child: Wrap(
            spacing: 12,
            runSpacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              SizedBox(
                width: 240,
                child: SaSelect<String>(
                  value: _model,
                  reducedMotionOverride: widget.reducedMotion,
                  options: const <SaSelectOption<String>>[
                    SaSelectOption<String>(
                      value: 'claude-sonnet-4',
                      label: 'Claude Sonnet 4',
                    ),
                    SaSelectOption<String>(
                      value: 'codex-mini',
                      label: 'Codex Mini',
                    ),
                    SaSelectOption<String>(
                      value: 'pi-local',
                      label: 'pi Local Runner',
                    ),
                  ],
                  onChanged: (v) {
                    setState(() => _model = v);
                    widget.onToast('已切换模型：$v', variant: SaToastVariant.success);
                  },
                ),
              ),
              SaMenu(
                reducedMotionOverride: widget.reducedMotion,
                entries: <SaMenuEntry>[
                  SaMenuItem(
                    label: '复制任务 ID',
                    icon: const SaIcon(SaIconKind.copy),
                    shortcut: '⌘C',
                    onSelected: () => widget.onToast(
                      '已复制 T-8789d8ab',
                      variant: SaToastVariant.success,
                    ),
                  ),
                  SaMenuItem(
                    label: '归档计划',
                    icon: const SaIcon(SaIconKind.archive),
                    shortcut: '⌘E',
                    onSelected: () => widget.onToast(
                      '已归档当前计划',
                      variant: SaToastVariant.warning,
                      actionLabel: '撤销',
                      onAction: () =>
                          widget.onToast('已撤销归档', variant: SaToastVariant.info),
                    ),
                  ),
                  const SaMenuDivider(),
                  SaMenuItem(
                    label: '删除会话',
                    icon: const SaIcon(SaIconKind.trash),
                    destructive: true,
                    onSelected: () => widget.onToast(
                      '已触发危险操作确认',
                      variant: SaToastVariant.error,
                    ),
                  ),
                ],
                triggerBuilder: (context, isOpen, toggle) => SaButton(
                  label: '操作菜单',
                  variant: SaButtonVariant.secondary,
                  size: SaButtonSize.sm,
                  leading: const SaIcon(SaIconKind.moreHorizontal, size: 15),
                  onPressed: toggle,
                ),
              ),
              SaButton(
                label: '打开确认弹窗',
                variant: SaButtonVariant.primary,
                size: SaButtonSize.sm,
                onPressed: () async {
                  final ok = await showSaDialog<bool>(
                    context: context,
                    reducedMotionOverride: widget.reducedMotion,
                    builder: (dialogCtx) => const SaDialog(
                      title: '重置本地工作区？',
                      description: '该操作将丢弃尚未提交的补丁文件并恢复至最近一次检查点，无法撤销。',
                      confirmLabel: '确认重置',
                      cancelLabel: '取消',
                      destructive: true,
                    ),
                  );
                  if (ok == true) {
                    widget.onToast('已确认重置', variant: SaToastVariant.warning);
                  }
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        const _SectionHeader(
          '16 · 加载指示器、进度条与提示反馈（SaSpinner / SaProgress / SaToast）',
          '750ms · Max 3 Stacked',
        ),
        const SizedBox(height: 12),
        SaCard(
          low: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Wrap(
                spacing: 16,
                runSpacing: 12,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  SaSpinner(
                    size: SaSpinnerSize.sm,
                    reducedMotionOverride: widget.reducedMotion,
                  ),
                  SaSpinner(
                    size: SaSpinnerSize.md,
                    reducedMotionOverride: widget.reducedMotion,
                  ),
                  SaSpinner(
                    size: SaSpinnerSize.lg,
                    reducedMotionOverride: widget.reducedMotion,
                  ),
                  SaButton(
                    label: '执行中',
                    size: SaButtonSize.sm,
                    leading: SaSpinner(
                      size: SaSpinnerSize.sm,
                      inverted: true,
                      reducedMotionOverride: widget.reducedMotion,
                    ),
                    onPressed: () {},
                  ),
                ],
              ),
              const SizedBox(height: 16),
              SaProgress(
                label: '基线门禁校验进度',
                value: _progress,
                completed: _progress >= 1.0,
                reducedMotionOverride: widget.reducedMotion,
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  SaButton(
                    label: '推进 +20%',
                    variant: SaButtonVariant.secondary,
                    size: SaButtonSize.sm,
                    onPressed: () => setState(
                      () => _progress = (_progress + 0.2).clamp(0.0, 1.0),
                    ),
                  ),
                  SaButton(
                    label: '重置进度',
                    variant: SaButtonVariant.ghost,
                    size: SaButtonSize.sm,
                    onPressed: () => setState(() => _progress = 0.2),
                  ),
                ],
              ),
              Container(
                height: 1,
                margin: const EdgeInsets.symmetric(vertical: 16),
                color: t.outlineVariant,
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  SaButton(
                    label: 'Info Toast',
                    variant: SaButtonVariant.secondary,
                    size: SaButtonSize.sm,
                    onPressed: () => widget.onToast(
                      '已同步最新工作区快照',
                      variant: SaToastVariant.info,
                    ),
                  ),
                  SaButton(
                    label: 'Success + 撤销',
                    variant: SaButtonVariant.secondary,
                    size: SaButtonSize.sm,
                    onPressed: () => widget.onToast(
                      '计划已归档',
                      variant: SaToastVariant.success,
                      actionLabel: '撤销',
                      onAction: () =>
                          widget.onToast('已恢复计划', variant: SaToastVariant.info),
                    ),
                  ),
                  SaButton(
                    label: 'Warning Toast',
                    variant: SaButtonVariant.secondary,
                    size: SaButtonSize.sm,
                    onPressed: () => widget.onToast(
                      '当前处于沙箱降级模式',
                      variant: SaToastVariant.warning,
                    ),
                  ),
                  SaButton(
                    label: 'Error Toast',
                    variant: SaButtonVariant.destructive,
                    size: SaButtonSize.sm,
                    onPressed: () => widget.onToast(
                      '连接 Hub 失败，请重试',
                      variant: SaToastVariant.error,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        const _SectionHeader(
          '17 · 气泡提示与上下文芯片（SaTooltip / SaChip）',
          '4-Way Placement · Removable',
        ),
        const SizedBox(height: 12),
        SaCard(
          low: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Wrap(
                spacing: 12,
                runSpacing: 12,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  SaTooltip(
                    message: '全局搜索',
                    shortcut: '⌘K',
                    placement: SaTooltipPlacement.top,
                    reducedMotionOverride: widget.reducedMotion,
                    child: SaIconButton(
                      icon: const SaIcon(SaIconKind.search, size: 16),
                      semanticLabel: '全局搜索',
                      bordered: true,
                      onPressed: () {},
                    ),
                  ),
                  SaTooltip(
                    message: '下方提示',
                    placement: SaTooltipPlacement.bottom,
                    reducedMotionOverride: widget.reducedMotion,
                    child: SaButton(
                      label: 'Bottom',
                      variant: SaButtonVariant.secondary,
                      size: SaButtonSize.sm,
                      onPressed: () {},
                    ),
                  ),
                  SaTooltip(
                    message: '左侧提示',
                    placement: SaTooltipPlacement.left,
                    reducedMotionOverride: widget.reducedMotion,
                    child: SaButton(
                      label: 'Left',
                      variant: SaButtonVariant.secondary,
                      size: SaButtonSize.sm,
                      onPressed: () {},
                    ),
                  ),
                  SaTooltip(
                    message: '右侧提示',
                    shortcut: 'Esc',
                    placement: SaTooltipPlacement.right,
                    reducedMotionOverride: widget.reducedMotion,
                    child: SaButton(
                      label: 'Right',
                      variant: SaButtonVariant.secondary,
                      size: SaButtonSize.sm,
                      onPressed: () {},
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  for (final c in _chips)
                    SaChip(
                      label: c,
                      onRemove: () => setState(() => _chips.remove(c)),
                    ),
                  if (_chips.isEmpty)
                    SaButton(
                      label: '恢复芯片',
                      variant: SaButtonVariant.ghost,
                      size: SaButtonSize.sm,
                      onPressed: () => setState(
                        () => _chips.addAll(const <String>[
                          '@plan:plansession',
                          'src/routes/error-map.ts',
                          'superagent',
                        ]),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 48),
      ],
    );
  }
}

// =============================================================================
// Section 7: Utility Atoms & Placeholders (P1 docs/components/*.md)
// =============================================================================
class _UtilityAtomsView extends StatelessWidget {
  const _UtilityAtomsView({required this.reducedMotion, required this.onToast});

  final bool reducedMotion;
  final void Function(
    String message, {
    SaToastVariant variant,
    String? actionLabel,
    VoidCallback? onAction,
  })
  onToast;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const _SectionHeader(
          '18 · 复制按钮、命令芯片与快捷键键帽（SaCopyButton / SaCommandChip / SaKeycap）',
          '1500ms Feedback · Elevated & Flat',
        ),
        const SizedBox(height: 12),
        SaCard(
          low: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Wrap(
                spacing: 12,
                runSpacing: 12,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  SaCopyButton(
                    text: 'T-8789d8ab',
                    semanticLabel: '复制任务 ID',
                    onCopied: () => onToast(
                      '已复制 T-8789d8ab',
                      variant: SaToastVariant.success,
                    ),
                  ),
                  SaCopyButton(
                    text: 'npm run verify',
                    label: '复制命令',
                    onCopied: () => onToast(
                      '已复制 npm run verify',
                      variant: SaToastVariant.success,
                    ),
                  ),
                  SaCommandChip(
                    command: 'git status -sb',
                    onCopied: () => onToast(
                      '已复制 git status -sb',
                      variant: SaToastVariant.success,
                    ),
                  ),
                  SaCommandChip(
                    command: 'superagent doctor --json',
                    onCopied: () =>
                        onToast('已复制诊断命令', variant: SaToastVariant.success),
                  ),
                ],
              ),
              const SaDivider(margin: EdgeInsets.symmetric(vertical: 16)),
              Wrap(
                spacing: 18,
                runSpacing: 12,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        '命令面板',
                        style: SaTypography.bodySm.copyWith(
                          color: t.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(width: 8),
                      const SaKeycapCombo(keys: <String>['⌘', 'K']),
                    ],
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        '切换侧栏',
                        style: SaTypography.bodySm.copyWith(
                          color: t.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(width: 8),
                      const SaKeycapCombo(keys: <String>['⌘', '⇧', 'B']),
                    ],
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        '扁平内联',
                        style: SaTypography.bodySm.copyWith(
                          color: t.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(width: 8),
                      const SaKeycapCombo(
                        keys: <String>['Esc'],
                        variant: SaKeycapVariant.flat,
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        const _SectionHeader(
          '19 · 角色头像与分割线（SaAvatar / SaDivider）',
          'Shape-Coded Roles · 1px Hairline',
        ),
        const SizedBox(height: 12),
        SaCard(
          low: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Wrap(
                spacing: 16,
                runSpacing: 12,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  const SaAvatar(
                    role: SaAvatarRole.user,
                    size: SaAvatarSize.sm,
                    initials: 'G',
                  ),
                  const SaAvatar(
                    role: SaAvatarRole.user,
                    size: SaAvatarSize.md,
                    initials: 'GJ',
                  ),
                  const SaAvatar(
                    role: SaAvatarRole.user,
                    size: SaAvatarSize.lg,
                    initials: 'GJ',
                  ),
                  SaAvatar(
                    role: SaAvatarRole.mainAgent,
                    status: SaStatusKind.running,
                    reducedMotionOverride: reducedMotion,
                  ),
                  const SaAvatar(
                    role: SaAvatarRole.subagent,
                    icon: SaIcon(SaIconKind.terminal),
                  ),
                  const SaAvatar(
                    role: SaAvatarRole.subagent,
                    icon: SaIcon(SaIconKind.code),
                  ),
                ],
              ),
              const SaDivider.labeled(
                '今日 14:20',
                margin: EdgeInsets.symmetric(vertical: 16),
              ),
              Row(
                children: <Widget>[
                  Text(
                    'Hub v0.6',
                    style: SaTypography.monoSm.copyWith(
                      color: t.onSurfaceVariant,
                    ),
                  ),
                  const SaDivider.vertical(
                    margin: EdgeInsets.symmetric(horizontal: 10),
                  ),
                  Text(
                    'macOS arm64',
                    style: SaTypography.monoSm.copyWith(
                      color: t.onSurfaceVariant,
                    ),
                  ),
                  const SaDivider.vertical(
                    margin: EdgeInsets.symmetric(horizontal: 10),
                  ),
                  Text(
                    'Impeller',
                    style: SaTypography.monoSm.copyWith(
                      color: t.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        const _SectionHeader(
          '20 · 空状态与错误占位（SaEmptyState / SaErrorState）',
          'Zero-Illustration Minimalism',
        ),
        const SizedBox(height: 12),
        SaEmptyState(
          title: '尚无待审计划',
          description: '在主会话中描述目标或使用 @ 挂载项目后，系统会自动生成可执行计划草稿。',
          actionLabel: '新建主会话',
          onAction: () => onToast('已触发新建主会话', variant: SaToastVariant.info),
        ),
        const SizedBox(height: 14),
        SaErrorState(
          title: '无法连接到本地 Hub',
          description: '守护进程未响应心跳探测，请确认服务已启动或检查端口配置。',
          errorCode: 'ERR_CONNECTION_REFUSED · 127.0.0.1:4312',
          primaryLabel: '重新连接',
          onPrimary: () =>
              onToast('正在尝试重新连接…', variant: SaToastVariant.warning),
          secondaryLabel: '查看诊断日志',
          onSecondary: () => onToast('已打开诊断日志', variant: SaToastVariant.info),
        ),
        const SizedBox(height: 48),
      ],
    );
  }
}
