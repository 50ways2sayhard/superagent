import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../../connect/state/connection_bloc.dart';
import '../../../tickets/state/ticket_detail_bloc.dart';
import '../../../tickets/ui/inspector/context_snapshot_view.dart';

/// Lightweight pinned Active Context tab inside the tools-only Right Dock.
///
/// Displays live session/ticket context (Token usage, Prompt Cache, Stable and
/// Adaptive prompt zones) without duplicating plan or board sub-apps.
class ActiveContextDockTab extends StatelessWidget {
  const ActiveContextDockTab({super.key});

  @override
  Widget build(BuildContext context) {
    final slice = context.select(
      (TicketDetailBloc b) => (
        selectedTicketId: b.state.ticket?.id,
        contextSnapshot: b.state.contextSnapshot,
        contextTarget: b.state.contextTarget,
        loadingContext: b.state.loadingContext,
        compactingContext: b.state.compactingContext,
        contextError: b.state.contextError,
      ),
    );
    final selectedTicket = slice.selectedTicketId == null
        ? null
        : context.read<TicketDetailBloc>().state.ticket;
    final isAdmin = context.select(
      (ConnectionBloc b) => b.state.user?.admin == true,
    );

    return KeyedSubtree(
      key: const Key('shell.rightDock.activeContext'),
      child: ContextSnapshotView(
        selectedTicket: selectedTicket,
        contextSnapshot: slice.contextSnapshot,
        contextTarget: slice.contextTarget,
        loadingContext: slice.loadingContext,
        compactingContext: slice.compactingContext,
        contextError: slice.contextError,
        isAdmin: isAdmin,
      ),
    );
  }
}
