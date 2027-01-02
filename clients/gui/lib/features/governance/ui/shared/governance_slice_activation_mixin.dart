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

  /// Whether [didChangeDependencies] subscribes to the ancestor
  /// [GovernanceBloc] via `context.watch`.
  ///
  /// Widgets with strict rebuild-isolation guarantees can override this to
  /// `false` and call [syncGovernanceBlocFromBuild] inside `build` so they
  /// only react to [GovernanceBloc] instance replacement via `context.select`
  /// without rebuilding on unrelated state emissions.
  bool get watchGovernanceBlocInDependencies => true;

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

  void _syncGovernanceSliceActivation({required bool listen}) {
    final nextBloc = listen
        ? context.watch<GovernanceBloc?>()
        : context.read<GovernanceBloc?>();
    _applyGovernanceSliceActivation(nextBloc);
  }

  /// Subscribes narrowly to the ancestor [GovernanceBloc] instance identity
  /// inside `build` and transfers slice activations if the instance changes.
  void syncGovernanceBlocFromBuild(BuildContext context) {
    final nextBloc = context.select<GovernanceBloc?, GovernanceBloc?>(
      (bloc) => bloc,
    );
    _applyGovernanceSliceActivation(nextBloc);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncGovernanceSliceActivation(listen: watchGovernanceBlocInDependencies);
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

/// Lightweight wrapper that activates [slices] on the nearest ancestor
/// [GovernanceBloc] without subscribing its parent widget or [child] to
/// unrelated [GovernanceBloc] state emissions.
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

class _GovernanceSliceActivatorState extends State<GovernanceSliceActivator>
    with GovernanceSliceActivationMixin<GovernanceSliceActivator> {
  @override
  Set<GovernanceSlice> get requiredGovernanceSlices => widget.slices;

  @override
  Widget build(BuildContext context) => widget.child;
}
