import 'dart:async';

import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/timezone/iana_timezone.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';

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
  final Key fieldKey;

  const IanaTimezonePicker({
    super.key,
    required this.controller,
    required this.enabled,
    required this.onChanged,
    this.errorText,
    this.fieldKey = const Key('shell.cron.tzField'),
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
    final isKnownTz = currentTz.isNotEmpty && isValidIanaTimezone(currentTz);
    final offsetHint = isKnownTz
        ? formatIanaTimezoneLabel(currentTz).substring(currentTz.length).trim()
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FPopover(
          popoverAnchor: Alignment.topLeft,
          childAnchor: Alignment.bottomLeft,
          spacing: const FPortalSpacing(4),
          hideRegion: FPopoverHideRegion.excludeChild,
          popoverBuilder: (menuContext, popoverController) =>
              _IanaTimezoneDropdownBody(
                options: _allOptions,
                selectedTimezone: currentTz,
                onSelect: (tzId) {
                  unawaited(popoverController.hide());
                  _selectTimezone(tzId);
                },
              ),
          builder: (ctx, popoverController, _) => FTextField(
            key: widget.fieldKey,
            enabled: widget.enabled,
            control: FTextFieldControl.managed(
              controller: widget.controller,
              onChange: (value) {
                if (value.text == _lastText) return;
                _lastText = value.text;
                widget.onChanged();
              },
            ),
            label: const Text('时区'),
            description: Text(
              offsetHint != null
                  ? '当前偏移：$offsetHint · 从内置 IANA 时区库选择，留空为本机时区'
                  : '从内置 IANA 时区库选择，留空为本机时区',
              style: helperStyle,
            ),
            hint: '留空为本机时区（例如：America/New_York、Asia/Shanghai）',
            prefixBuilder: (_, _, _) => Padding(
              padding: const EdgeInsets.only(left: 10, right: 6),
              child: Icon(
                FLucideIcons.globe,
                size: 14,
                color: theme.colors.mutedForeground,
              ),
            ),
            suffixBuilder: (_, _, _) => Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Row(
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
                        FLucideIcons.x,
                        size: 13,
                        color: theme.colors.mutedForeground,
                      ),
                    ),
                  AppIconButton.compact(
                    key: const Key('shell.cron.tzDropdown'),
                    semanticLabel: '选择内置 IANA 时区',
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusXs,
                    ),
                    padding: const EdgeInsets.all(4),
                    onPress: widget.enabled ? popoverController.toggle : null,
                    child: Icon(
                      FLucideIcons.chevronDown,
                      size: 14,
                      color: theme.colors.mutedForeground,
                    ),
                  ),
                ],
              ),
            ),
          ),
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
  final ValueChanged<String> onSelect;

  const _IanaTimezoneDropdownBody({
    required this.options,
    required this.selectedTimezone,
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

    return Container(
      key: const Key('shell.cron.tzPopover'),
      width: 340,
      constraints: const BoxConstraints(maxHeight: 300),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: tokens.elevated,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
        border: Border.all(color: tokens.borderSubtle),
        boxShadow: tokens.popoverShadow,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FTextField(
            key: const Key('shell.cron.tzSearchField'),
            label: const Text('搜索 IANA 时区'),
            hint: '输入城市、区域或 UTC 偏移（如 London、+8）…',
            control: FTextFieldControl.managed(
              controller: _searchCtrl,
              onChange: (v) {
                if (v.text == _query) return;
                setState(() => _query = v.text);
              },
            ),
            prefixBuilder: (_, _, _) => Padding(
              padding: const EdgeInsets.only(left: 8, right: 6),
              child: Icon(
                FLucideIcons.search,
                size: 13,
                color: theme.colors.mutedForeground,
              ),
            ),
          ),
          const SizedBox(height: 6),
          _TimezoneRow(
            itemKey: const Key('shell.cron.tzOption.default'),
            label: '本机默认时区（留空）',
            selected: widget.selectedTimezone.isEmpty,
            onTap: () => widget.onSelect(''),
          ),
          const SizedBox(height: 4),
          if (filtered.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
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
    return FocusableInteractiveControl(
      key: itemKey,
      semanticLabel: label,
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? tokens.active : null,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
        ),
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
              Icon(FLucideIcons.check, size: 13, color: tokens.textPrimary),
          ],
        ),
      ),
    );
  }
}
