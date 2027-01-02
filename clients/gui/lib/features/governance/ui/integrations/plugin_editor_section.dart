import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Renders a single schema-driven plugin config/secret field.
class PluginSchemaFieldInput extends StatelessWidget {
  final PluginConfigFieldView field;
  final bool? effectiveRequired;
  final TextEditingController? textCtrl;
  final bool boolValue;
  final String? enumValue;
  final IntegrationSecretStatusView? secretStatus;
  final bool secretCleared;
  final ValueChanged<bool> onBoolChanged;
  final ValueChanged<String> onEnumChanged;
  final ValueChanged<bool> onSecretClearChanged;
  final Widget? kvEditor;

  const PluginSchemaFieldInput({
    super.key,
    required this.field,
    this.effectiveRequired,
    this.textCtrl,
    this.boolValue = false,
    this.enumValue,
    this.secretStatus,
    this.secretCleared = false,
    required this.onBoolChanged,
    required this.onEnumChanged,
    required this.onSecretClearChanged,
    this.kvEditor,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final isRequired = effectiveRequired ?? field.requiredField;
    final labelText = isRequired ? '${field.label} *' : field.label;

    if (field.type == 'boolean') {
      return SaCheckbox(
        key: Key('shell.integrations.editor.schema.${field.key}'),
        value: boolValue,
        onChanged: (raw) => (onBoolChanged)(raw ?? false),
        labelWidget: Text(labelText),
        descriptionWidget: field.description != null
            ? Text(field.description!)
            : null,
      );
    }

    if (field.type == 'enum') {
      final options = field.options;
      final items = <String, String>{
        for (final opt in options) (opt.label ?? opt.value): opt.value,
      };
      if (enumValue != null &&
          enumValue!.isNotEmpty &&
          !items.containsValue(enumValue)) {
        items[enumValue!] = enumValue!;
      }
      final selectedValue =
          enumValue != null &&
              enumValue!.isNotEmpty &&
              items.containsValue(enumValue)
          ? enumValue
          : null;
      return SaSelect<String>(
        key: Key('shell.integrations.editor.schema.${field.key}'),
        labelWidget: Text(labelText),
        descriptionWidget: field.description != null
            ? Text(field.description!)
            : null,
        placeholder: field.placeholder ?? '请选择',
        options: [
          for (final entry in (items).entries)
            SaSelectOption<String>(value: entry.value, label: entry.key),
        ],
        value: selectedValue,
        onChangedNullable: (v) {
          if (v != null) onEnumChanged(v);
        },
      );
    }

    if (field.type == 'kv') {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            labelText,
            style: theme.typography.body.sm.copyWith(
              fontWeight: FontWeight.w500,
              color: tokens.textPrimary,
            ),
          ),
          if (field.description != null) ...[
            const SizedBox(height: 2),
            Text(
              field.description!,
              style: theme.typography.body.xs.copyWith(
                color: tokens.textTertiary,
              ),
            ),
          ],
          const SizedBox(height: 6),
          ?kvEditor,
        ],
      );
    }

    final ctrl = textCtrl;
    if (ctrl == null) return const SizedBox.shrink();

    if (field.type == 'secret') {
      final configured = secretStatus?.configured == true;
      final hint = configured
          ? '已保存（${secretStatus?.hint ?? '留空保持不变'}）'
          : (field.placeholder ?? '输入密钥');
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SaTextField(
            key: Key('shell.integrations.editor.schema.${field.key}'),
            controller: ctrl,
            obscureText: true,
            labelWidget: Text(labelText),
            descriptionWidget: field.description != null
                ? Text(field.description!)
                : null,
            hint: hint,
          ),
          if (configured) ...[
            const SizedBox(height: 4),
            SaCheckbox(
              value: secretCleared,
              onChanged: (raw) => (onSecretClearChanged)(raw ?? false),
              labelWidget: Text(
                '清除已保存的 ${field.label}',
                style: theme.typography.body.xs.copyWith(
                  color: tokens.textSecondary,
                ),
              ),
            ),
          ],
        ],
      );
    }

    return SaTextField(
      key: Key('shell.integrations.editor.schema.${field.key}'),
      controller: ctrl,
      labelWidget: Text(labelText),
      descriptionWidget: field.description != null
          ? Text(field.description!)
          : null,
      hint: field.placeholder ?? (field.type == 'string_list' ? '逗号分隔' : null),
      maxLines: field.type == 'string_list' ? 2 : 1,
    );
  }
}
