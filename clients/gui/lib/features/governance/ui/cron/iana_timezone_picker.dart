import 'dart:math' as math;

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/timezone/iana_timezone.dart';
import '../../../../core/widgets/accessible_popover.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/completion_popup.dart';

/// Searchable IANA timezone picker backed by the bundled client-side database.
///
/// Supports direct text entry (so invalid strings like `UTC+8` can be validated
/// immediately inline), searchable dropdown selection with UTC offsets, and
/// clearing back to the local device default.
class IanaTimezonePicker extends StatefulWidget {
  final TextEditingController controller;
  final bool enabled;
  final String? errorText;
  final VoidCallback onChanged;

  const IanaTimezonePicker({
    super.key,
    required this.controller,
    required this.enabled,
    required this.onChanged,
    this.errorText,
  });

  @override
  State<IanaTimezonePicker> createState() => _IanaTimezonePickerState();
}

class _IanaTimezonePickerState extends State<IanaTimezonePicker> {
  late final List<IanaTimezoneOption> _allOptions;
  late String _lastText;

  @override
  void initState() {
    super.initState();
    _allOptions = listIanaTimezoneOptions();
    _lastText = widget.controller.text;
  }

  @override
  void didUpdateWidget(covariant IanaTimezonePicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    _lastText = widget.controller.text;
  }

  void _selectTimezone(String value) {
    widget.controller.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
    _lastText = value;
    widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final helperStyle = theme.typography.body.xs.copyWith(
      fontSize: 11,
      color: theme.colors.mutedForeground,
    );
    final currentTz = widget.controller.text.trim();
    final offsetHint = currentTz.isEmpty
        ? null
        : formatIanaTimezoneOffset(currentTz);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final viewportMaxWidth = (MediaQuery.sizeOf(context).width - 24.0)
                .clamp(0.0, 340.0);
            final popoverWidth = constraints.hasBoundedWidth
                ? math.min(viewportMaxWidth, constraints.maxWidth)
                : viewportMaxWidth;
            return AccessiblePopover(
              alignEnd: false,
              popupGap: 4,
              minWidth: 0,
              maxWidth: popoverWidth,
              bare: true,
              contentBuilder: (menuContext, close) => _IanaTimezoneDropdownBody(
                options: _allOptions,
                selectedTimezone: currentTz,
                maxWidth: popoverWidth,
                onSelect: (tzId) {
                  close();
                  _selectTimezone(tzId);
                },
              ),
              triggerBuilder: (ctx, expanded, triggerFocusNode, toggle) =>
                  SaTextField(
                    key: const Key('shell.cron.tzField'),
                    enabled: widget.enabled,
                    controller: widget.controller,
                    onChanged: (value) {
                      if (value == _lastText) return;
                      _lastText = value;
                      widget.onChanged();
                    },
                    labelWidget: const Text('时区'),
                    descriptionWidget: Text(
                      offsetHint != null
                          ? '当前偏移：$offsetHint · 从内置 IANA 时区库选择，留空为本机时区'
                          : '从内置 IANA 时区库选择，留空为本机时区',
                      style: helperStyle,
                    ),
                    hint: '留空为本机时区（例如：America/New_York、Asia/Shanghai）',
                    leading: Icon(
                      LucideIcons.globe,
                      size: 14,
                      color: theme.colors.mutedForeground,
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (widget.enabled && currentTz.isNotEmpty)
                          AppIconButton.compact(
                            key: const Key('shell.cron.tzClear'),
                            semanticLabel: '清除时区',
                            borderRadius: BorderRadius.circular(
                              AppVisualTokens.radiusXs,
                            ),
                            padding: const EdgeInsets.all(4),
                            onPress: () => _selectTimezone(''),
                            child: Icon(
                              LucideIcons.x,
                              size: 13,
                              color: theme.colors.mutedForeground,
                            ),
                          ),
                        AppIconButton.compact(
                          key: const Key('shell.cron.tzDropdown'),
                          focusNode: triggerFocusNode,
                          expanded: expanded,
                          semanticLabel: '选择内置 IANA 时区',
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radiusXs,
                          ),
                          padding: const EdgeInsets.all(4),
                          onPress: widget.enabled ? toggle : null,
                          child: Icon(
                            LucideIcons.chevronDown,
                            size: 14,
                            color: theme.colors.mutedForeground,
                          ),
                        ),
                      ],
                    ),
                  ),
            );
          },
        ),
        if (widget.errorText != null) ...[
          const SizedBox(height: 4),
          Text(
            widget.errorText!,
            key: const Key('shell.cron.tzError'),
            style: theme.typography.body.xs.copyWith(color: tokens.dangerText),
          ),
        ],
      ],
    );
  }
}

class _IanaTimezoneDropdownBody extends StatefulWidget {
  final List<IanaTimezoneOption> options;
  final String selectedTimezone;
  final double maxWidth;
  final ValueChanged<String> onSelect;

  const _IanaTimezoneDropdownBody({
    required this.options,
    required this.selectedTimezone,
    required this.maxWidth,
    required this.onSelect,
  });

  @override
  State<_IanaTimezoneDropdownBody> createState() =>
      _IanaTimezoneDropdownBodyState();
}

class _IanaTimezoneDropdownBodyState extends State<_IanaTimezoneDropdownBody> {
  final _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final filtered = _query.isEmpty
        ? widget.options
        : widget.options.where((o) => o.matchesQuery(_query)).toList();

    final viewportMaxWidth = (MediaQuery.sizeOf(context).width - 24.0).clamp(
      0.0,
      340.0,
    );
    final popoverWidth = math.min(widget.maxWidth, viewportMaxWidth);

    return SizedBox(
      width: popoverWidth,
      child: CompletionPopupSurface(
        containerKey: const Key('shell.cron.tzPopover'),
        maxHeight: 300,
        header: Padding(
          padding: const EdgeInsets.all(8),
          child: SaTextField(
            key: const Key('shell.cron.tzSearchField'),
            labelWidget: const Text('搜索 IANA 时区'),
            hint: '输入城市、区域或 UTC 偏移（如 London、+8）…',
            controller: _searchCtrl,
            onChanged: (v) {
              if (v == _query) return;
              setState(() => _query = v);
            },
            leading: Icon(
              LucideIcons.search,
              size: 13,
              color: theme.colors.mutedForeground,
            ),
          ),
        ),
        body: Flexible(
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _TimezoneRow(
                  itemKey: const Key('shell.cron.tzOption.default'),
                  label: '本机默认时区（留空）',
                  selected: widget.selectedTimezone.isEmpty,
                  onTap: () => widget.onSelect(''),
                ),
                const SizedBox(height: 2),
                if (filtered.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 12,
                    ),
                    child: Text(
                      '未找到匹配的 IANA 时区',
                      style: theme.typography.body.xs.copyWith(
                        color: tokens.textTertiary,
                      ),
                    ),
                  )
                else
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: filtered.length,
                      itemBuilder: (ctx, index) {
                        final opt = filtered[index];
                        return _TimezoneRow(
                          itemKey: Key('shell.cron.tzOption.${opt.id}'),
                          label: opt.displayLabel,
                          selected: widget.selectedTimezone == opt.id,
                          onTap: () => widget.onSelect(opt.id),
                        );
                      },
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

class _TimezoneRow extends StatelessWidget {
  final Key itemKey;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _TimezoneRow({
    required this.itemKey,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return CompletionPopupRow(
      itemKey: itemKey,
      selected: selected,
      onTap: onTap,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.typography.body.xs.copyWith(
                color: tokens.textPrimary,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ),
          if (selected)
            Icon(LucideIcons.check, size: 13, color: tokens.textPrimary),
        ],
      ),
    );
  }
}
