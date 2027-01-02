import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';

import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/save_mutation_tracker.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../../../connect/state/connection_bloc.dart';
import '../../state/governance_bloc.dart';
import 'governance_unsaved_guard.dart';

import 'package:superagent_ui/superagent_ui.dart';

import '../../../../core/widgets/app_dialog.dart';

/// Callback passed to governance editor dialog builders to arm the dialog's
/// save listener for a specific BLoC action and optional target ID. Returns
/// `false` if a save is already in flight (preventing rapid double-submits).
typedef MarkAwaitingGovernanceSave = bool Function({
  required String action,
  String? targetId,
});

/// Opens a padded, scrollable modal dialog hosting a governance create/edit form
/// (Projects, Roles, Executors, Hooks, or Integrations). Automatically dismisses
/// when `GovernanceState.saveSuccessNonce` advances for the expected action and
/// target, and stays open on validation or server errors so user edits are
/// preserved.
Future<void> showGovernanceEditorDialog(
  BuildContext context, {
  required Key dialogKey,
  required String title,
  Key? closeButtonKey,
  bool showDefaultHeader = true,
  double minWidth = 460,
  double maxWidth = 640,
  bool scrollable = true,
  required Widget Function(
    BuildContext dialogContext,
    HubConnectionState conn,
    GovernanceState gov,
    VoidCallback onCancel,
    MarkAwaitingGovernanceSave markAwaitingSave,
  )
  builder,
}) async {
  final connBloc = context.read<ConnectionBloc>();
  final govBloc = context.read<GovernanceBloc>();
  govBloc.add(const GovernanceSaveErrorCleared());

  await showAppDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (dialogCtx) => MultiBlocProvider(
      providers: [
        BlocProvider.value(value: connBloc),
        BlocProvider.value(value: govBloc),
      ],
      child: SaDialog.custom(
        constraints: responsiveDialogConstraints(
          dialogCtx,
          minWidth: minWidth,
          maxWidth: maxWidth,
        ),
        child: _GovernanceEditorDialogShell(
          dialogKey: dialogKey,
          title: title,
          closeButtonKey: closeButtonKey,
          showDefaultHeader: showDefaultHeader,
          scrollable: scrollable,
          builder: builder,
        ),
      ),
    ),
  );
}

class _GovernanceEditorDialogShell extends StatefulWidget {
  final Key dialogKey;
  final String title;
  final Key? closeButtonKey;
  final bool showDefaultHeader;
  final bool scrollable;
  final Widget Function(
    BuildContext dialogContext,
    HubConnectionState conn,
    GovernanceState gov,
    VoidCallback onCancel,
    MarkAwaitingGovernanceSave markAwaitingSave,
  )
  builder;

  const _GovernanceEditorDialogShell({
    required this.dialogKey,
    required this.title,
    this.closeButtonKey,
    required this.showDefaultHeader,
    required this.scrollable,
    required this.builder,
  });

  @override
  State<_GovernanceEditorDialogShell> createState() =>
      _GovernanceEditorDialogShellState();
}

class _GovernanceEditorDialogShellState
    extends State<_GovernanceEditorDialogShell> {
  final GovernanceEditorDirtyRegistry _dirtyRegistry =
      GovernanceEditorDirtyRegistry();
  final SaveMutationTracker _saveTracker = SaveMutationTracker();
  bool _confirmingDiscard = false;

  bool _markAwaitingSave({required String action, String? targetId}) {
    final govState = context.read<GovernanceBloc>().state;
    if (!_saveTracker.beginSave(
      saveSuccessNonce: govState.saveSuccessNonce,
      saveErrorNonce: govState.saveErrorNonce,
      isBusy: govState.isSaving,
      expectedAction: action,
      expectedTargetId: targetId,
      startedLoaded: govState.hasLoaded,
    )) {
      return false;
    }
    setState(() {});
    return true;
  }

  void _close() {
    _requestClose();
  }

  Future<void> _requestClose() async {
    if (!mounted ||
        _confirmingDiscard ||
        _saveTracker.isAwaiting ||
        context.read<GovernanceBloc>().state.isSaving) {
      return;
    }
    if (_dirtyRegistry.isDirty) {
      _confirmingDiscard = true;
      final copy = _dirtyRegistry.activePromptCopy;
      bool discard = false;
      try {
        discard = await confirmDiscardGovernanceChanges(
          context,
          title: copy.title,
          description: copy.description,
        );
      } finally {
        _confirmingDiscard = false;
      }
      if (!discard ||
          !mounted ||
          _saveTracker.isAwaiting ||
          context.read<GovernanceBloc>().state.isSaving) {
        return;
      }
    }
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final maxHeight = responsiveDialogMaxHeight(
      context,
      maxHeight: 760,
      viewportFraction: 0.88,
    );

    return BlocListener<GovernanceBloc, GovernanceState>(
      listener: (ctx, gov) {
        final errorCleared = _saveTracker.clearScopedErrorIfCleared(
          gov.saveError,
        );
        final outcome = _saveTracker.evaluate(
          saveSuccessNonce: gov.saveSuccessNonce,
          saveErrorNonce: gov.saveErrorNonce,
          lastSaveAction: gov.lastSaveAction,
          lastSaveTargetId: gov.lastSaveTargetId,
          saveError: gov.saveError,
          isReset: gov == const GovernanceState(),
          hasLoaded: gov.hasLoaded,
        );
        switch (outcome) {
          case SaveMutationOutcome.succeeded:
            Navigator.of(ctx).pop();
          case SaveMutationOutcome.failed:
          case SaveMutationOutcome.reset:
            setState(() {});
          case SaveMutationOutcome.none:
            if (errorCleared) {
              setState(() {});
            }
        }
      },
      child: BlocBuilder<ConnectionBloc, HubConnectionState>(
        builder: (ctx, conn) => BlocBuilder<GovernanceBloc, GovernanceState>(
          builder: (ctx, gov) {
            final isBusy = gov.isSaving || _saveTracker.isAwaiting;
            final effectiveGov = gov.copyWith(
              isSaving: isBusy,
              saveError: _saveTracker.scopedError,
              clearSaveError: _saveTracker.scopedError == null,
            );
            final body = widget.builder(
              ctx,
              conn,
              effectiveGov,
              _close,
              _markAwaitingSave,
            );
            final decoratedBody = widget.showDefaultHeader
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: SemanticHeading(
                              level: 2,
                              child: Text(
                                widget.title,
                                style: ctx.theme.typography.body.md.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                          AppIconButton(
                            key: widget.closeButtonKey,
                            semanticLabel: '关闭编辑器',
                            variant: SaButtonVariant.ghost,
                            size: SaButtonSize.xs,
                            onPress: isBusy ? null : _close,
                            child: const Icon(LucideIcons.x, size: 15),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      body,
                    ],
                  )
                : body;
            final child = widget.scrollable
                ? SingleChildScrollView(
                    key: widget.dialogKey,
                    padding: const EdgeInsets.fromLTRB(22, 20, 22, 20),
                    child: decoratedBody,
                  )
                : KeyedSubtree(key: widget.dialogKey, child: decoratedBody);
            return Semantics(
              role: SemanticsRole.dialog,
              container: true,
              explicitChildNodes: true,
              scopesRoute: true,
              namesRoute: true,
              label: widget.title,
              child: GovernanceEditorGuardScope(
                registry: _dirtyRegistry,
                child: Actions(
                  actions: <Type, Action<Intent>>{
                    DismissIntent: CallbackAction<DismissIntent>(
                      onInvoke: (_) {
                        _requestClose();
                        return null;
                      },
                    ),
                  },
                  child: FocusScope(
                    autofocus: true,
                    child: PopScope(
                      canPop: false,
                      onPopInvokedWithResult: (didPop, _) {
                        if (didPop) {
                          ctx.read<GovernanceBloc>().add(
                            const GovernanceSaveErrorCleared(),
                          );
                          return;
                        }
                        _requestClose();
                      },
                      child: ConstrainedBox(
                        constraints: BoxConstraints(maxHeight: maxHeight),
                        child: child,
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
