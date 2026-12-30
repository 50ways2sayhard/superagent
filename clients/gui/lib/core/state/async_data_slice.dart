import 'package:equatable/equatable.dart';

/// Immutable async state wrapper encapsulating loaded [data], loading status,
/// initial-load completion, and an optional domain-scoped [error] message.
///
/// Kept dependency-free (only `equatable`) so pure Dart BLoC state and unit
/// tests can adopt it without pulling in Flutter UI libraries.
class AsyncDataSlice<T> extends Equatable {
  /// Latest known value (either default/empty before first load, or cached
  /// data preserved across subsequent refreshes and refresh failures).
  final T data;

  /// Whether a load or refresh request for this slice is currently in flight.
  final bool isLoading;

  /// Whether this slice has completed at least one successful load.
  final bool hasLoaded;

  /// Human-readable error message from the most recent failed load, or `null`
  /// when healthy or currently retrying.
  final String? error;

  const AsyncDataSlice({
    required this.data,
    this.isLoading = false,
    this.hasLoaded = false,
    this.error,
  });

  /// Whether this slice currently holds a non-empty error message.
  bool get hasError => error != null && error!.trim().isNotEmpty;

  /// Whether the first load is in progress and no load has succeeded yet.
  bool get isInitialLoading => isLoading && !hasLoaded;

  /// Whether a background refresh is in progress over already-loaded data.
  bool get isRefreshing => isLoading && hasLoaded;

  /// Whether a refresh failed while previously loaded data is still cached.
  bool get hasStaleError => hasError && hasLoaded;

  /// Transitions to a loading state, clearing any prior [error] while
  /// preserving [data] and [hasLoaded].
  AsyncDataSlice<T> loading() => AsyncDataSlice<T>(
    data: data,
    isLoading: true,
    hasLoaded: hasLoaded,
    error: null,
  );

  /// Transitions to a loaded state with [nextData], clearing [isLoading] and
  /// [error] and marking [hasLoaded] as `true`.
  AsyncDataSlice<T> loaded(T nextData) => AsyncDataSlice<T>(
    data: nextData,
    isLoading: false,
    hasLoaded: true,
    error: null,
  );

  /// Transitions to a failed state with [message], clearing [isLoading] while
  /// preserving any previously cached [data] and [hasLoaded].
  AsyncDataSlice<T> failed(String message) => AsyncDataSlice<T>(
    data: data,
    isLoading: false,
    hasLoaded: hasLoaded,
    error: message,
  );

  /// Clears [error] without altering [data], [isLoading], or [hasLoaded].
  AsyncDataSlice<T> clearError() => AsyncDataSlice<T>(
    data: data,
    isLoading: isLoading,
    hasLoaded: hasLoaded,
    error: null,
  );

  @override
  List<Object?> get props => [data, isLoading, hasLoaded, error];
}
