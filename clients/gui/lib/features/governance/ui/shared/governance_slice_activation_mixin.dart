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

  /// When true, the subclass calls [syncGovernanceSliceActivationInBuild] from
  /// `build` (using `context.select` on bloc identity) instead of subscribing
  /// via `context.watch` in [didChangeDependencies], avoiding rebuilds on
  /// unrelated [GovernanceState] emissions.
  bool get selectGovernanceBlocIdentityInBuild => false;

  GovernanceBloc? _activatedGovernanceBloc;
  Set<GovernanceSlice> _activatedSlices = const {};

  void _applyGovernanceSliceActivation(GovernanceBloc? nextBloc) {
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

  /// Subscribes only to ancestor [GovernanceBloc] instance identity changes
  /// (not [GovernanceState] emissions) and synchronizes slice activation.
  void syncGovernanceSliceActivationInBuild(BuildContext context) {
    final nextBloc = context.select<GovernanceBloc?, GovernanceBloc?>(
      (bloc) => bloc,
    );
    _applyGovernanceSliceActivation(nextBloc);
  }

  void _syncGovernanceSliceActivation({required bool listen}) {
    final nextBloc = listen
        ? context.watch<GovernanceBloc?>()
        : context.read<GovernanceBloc?>();
    _applyGovernanceSliceActivation(nextBloc);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!selectGovernanceBlocIdentityInBuild) {
      _syncGovernanceSliceActivation(listen: true);
    }
  }

  @override
  void didUpdateWidget(covariant T oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncGovernanceSliceActivation(listen: false);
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
