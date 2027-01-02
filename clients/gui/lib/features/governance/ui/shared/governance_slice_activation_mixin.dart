import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../state/governance_bloc.dart';

/// Activates [requiredGovernanceSlices] on the nearest ancestor
/// [GovernanceBloc] for the lifetime of this [State], safely transferring
/// reference counts when the ancestor [GovernanceBloc] instance is replaced or
/// removed — without subscribing the host widget to [GovernanceBloc] state
/// emissions.
mixin GovernanceSliceActivationMixin<T extends StatefulWidget> on State<T> {
  /// Deferred [GovernanceSlice]s required while this widget is mounted.
  Set<GovernanceSlice> get requiredGovernanceSlices;

  /// Subclasses implement this instead of [build] so the mixin can bind an
  /// instance-only dependency on the ancestor [GovernanceBloc].
  Widget buildWithGovernanceSlices(BuildContext context);

  GovernanceBloc? _activatedGovernanceBloc;
  Set<GovernanceSlice> _activatedSlices = const {};

  void _syncGovernanceSliceActivation(GovernanceBloc? nextBloc) {
    final nextSlices = Set<GovernanceSlice>.unmodifiable(
      requiredGovernanceSlices,
    );
    final sameBloc = identical(_activatedGovernanceBloc, nextBloc);
    final sameSlices =
        _activatedSlices.length == nextSlices.length &&
        _activatedSlices.containsAll(nextSlices);
    if (sameBloc && sameSlices) return;

    final previousBloc = _activatedGovernanceBloc;
    final previousSlices = _activatedSlices;
    if (previousBloc != null &&
        previousSlices.isNotEmpty &&
        !previousBloc.isClosed) {
      previousBloc.add(GovernanceSlicesDeactivated(previousSlices));
    }
    if (nextBloc != null && nextSlices.isNotEmpty && !nextBloc.isClosed) {
      _activatedGovernanceBloc = nextBloc;
      _activatedSlices = nextSlices;
      nextBloc.add(GovernanceSlicesActivated(nextSlices));
    } else {
      _activatedGovernanceBloc = null;
      _activatedSlices = const {};
    }
  }

  @override
  Widget build(BuildContext context) {
    // Select only the GovernanceBloc instance identity (not its state) so
    // replacing BlocProvider<GovernanceBloc> above a const subtree still
    // triggers a rebuild and transfers refcounts, while unrelated state
    // emissions (e.g. cronJobs/hookRuns) cause zero spurious rebuilds.
    final nextBloc = context.select<GovernanceBloc?, GovernanceBloc?>(
      (bloc) => bloc,
    );
    _syncGovernanceSliceActivation(nextBloc);
    return buildWithGovernanceSlices(context);
  }

  @override
  void dispose() {
    final bloc = _activatedGovernanceBloc;
    final slices = _activatedSlices;
    _activatedGovernanceBloc = null;
    _activatedSlices = const {};
    if (bloc != null && slices.isNotEmpty && !bloc.isClosed) {
      bloc.add(GovernanceSlicesDeactivated(slices));
    }
    super.dispose();
  }
}
