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
  Set<GovernanceSlice> _activatedSlices = const {};

  void _syncGovernanceSliceActivation({required bool listen}) {
    final nextBloc = listen
        ? context.watch<GovernanceBloc?>()
        : context.read<GovernanceBloc?>();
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
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncGovernanceSliceActivation(listen: true);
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

/// Activates [slices] on the nearest ancestor [GovernanceBloc] without
/// subscribing the host widget to unrelated [GovernanceBloc] state emissions.
///
/// Only reacts when the ancestor [GovernanceBloc] instance itself is replaced
/// or removed, or when [slices] changes.
class GovernanceSliceActivator extends StatefulWidget {
  final Set<GovernanceSlice> slices;
  final Widget child;

  const GovernanceSliceActivator({
    super.key,
    required this.slices,
    required this.child,
  });

  @override
  State<GovernanceSliceActivator> createState() =>
      _GovernanceSliceActivatorState();
}

class _GovernanceSliceActivatorState extends State<GovernanceSliceActivator> {
  GovernanceBloc? _activatedGovernanceBloc;
  Set<GovernanceSlice> _activatedSlices = const {};

  void _sync(GovernanceBloc? nextBloc) {
    final nextSlices = Set<GovernanceSlice>.unmodifiable(widget.slices);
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

  @override
  Widget build(BuildContext context) {
    final nextBloc = context.select<GovernanceBloc?, GovernanceBloc?>(
      (bloc) => bloc,
    );
    _sync(nextBloc);
    return widget.child;
  }
}
