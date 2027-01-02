import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/editorial_card_primitives.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../shell/state/shell_layout_cubit.dart';
import '../../../shell/ui/ui_action_coordinator.dart';

class ControlActionReceiptStrip extends StatelessWidget {
  final int messageId;
  final int index;
  final ControlActionReceipt receipt;

  const ControlActionReceiptStrip({
    super.key,
    required this.messageId,
    required this.index,
    required this.receipt,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return EditorialReceiptSurface(
      cardKey: Key('shell.controlReceipt.$messageId.$index'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 16,
            child: Center(
              child: Icon(
                LucideIcons.circleCheck,
                size: 13.5,
                color: tokens.statusSuccess,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              receipt.summary,
              style: theme.typography.body.xs.copyWith(
                fontSize: 12.5,
                height: 1.4,
                color: tokens.textPrimary,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          if (receipt.navSection != null &&
              receipt.navSection!.trim().isNotEmpty) ...[
            const SizedBox(width: 8),
            FocusableInteractiveControl(
              key: Key('shell.controlReceipt.open.$messageId.$index'),
              onTap: () {
                final width = MediaQuery.sizeOf(context).width;
                UiActionCoordinator.dispatch(
                  context,
                  UiActionEvent(
                    actionId: 'receipt-$messageId-$index',
                    kind: 'navigate',
                    payload: {'section': receipt.navSection!},
                    at: DateTime.now().millisecondsSinceEpoch,
                  ),
                  sizeClass: WindowSizeClass.fromWidth(width),
                );
              },
              semanticLabel: '查看设置',
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
              child: Text(
                '查看设置',
                style: theme.typography.body.xs.copyWith(
                  color: theme.colors.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
