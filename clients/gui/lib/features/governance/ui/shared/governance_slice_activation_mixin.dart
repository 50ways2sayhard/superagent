import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../state/governance_bloc.dart';

/// Activates [requiredGovernanceSlices] on the nearest ancestor
/// [GovernanceBloc] for the lifetime of this [State], safely transferring
/// reference counts when the ancestor [GovernanceBloc] instance is replaced or
/// removed.
mixin GovernanceSliceActivationMixin<T extends StatefulWidget> on State<T> {
  /// Deferred [GovernanceSlice]s required while this widget is mounted.
  Set<GovernanceSlice> get requiredGovernanceSlices;

  GovernanceBloc? _activatedGovernanceBloc;

  void _syncGovernanceSliceActivation() {
    final nextBloc = context.read<GovernanceBloc?>();
    if (identical(_activatedGovernanceBloc, nextBloc)) return;
    final previousBloc = _activatedGovernanceBloc;
    if (previousBloc != null && !previousBloc.isClosed) {
      previousBloc.add(GovernanceSlicesDeactivated(requiredGovernanceSlices));
    }
    if (nextBloc != null && !nextBloc.isClosed) {
      _activatedGovernanceBloc = nextBloc;
      nextBloc.add(GovernanceSlicesActivated(requiredGovernanceSlices));
    } else {
      _activatedGovernanceBloc = null;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncGovernanceSliceActivation();
  }

  @override
  void didUpdateWidget(covariant T oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncGovernanceSliceActivation();
  }

  @override
  void dispose() {
    final bloc = _activatedGovernanceBloc;
    _activatedGovernanceBloc = null;
    if (bloc != null && !bloc.isClosed) {
      bloc.add(GovernanceSlicesDeactivated(requiredGovernanceSlices));
    }
    super.dispose();
  }
}
