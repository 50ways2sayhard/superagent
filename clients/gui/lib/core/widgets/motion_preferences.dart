import 'package:flutter/widgets.dart';

/// Allows widget tests to opt into live repeating animations when verifying
/// reduced-motion transitions under a test [WidgetsBinding].
///
/// Must always be reset to `false` in `addTearDown` so subsequent tests keep
/// `pumpAndSettle` safe.
@visibleForTesting
bool debugAllowRepeatingMotionInTests = false;

/// Returns `true` when the active [MediaQuery] requests reduced motion
/// (`disableAnimations`), mapping to OS/browser Reduce Motion settings.
bool isReducedMotionActive(BuildContext context) =>
    MediaQuery.maybeDisableAnimationsOf(context) ?? false;

/// Returns `true` when ambient repeating animations (shimmer sweeps, pulsing
/// borders, live ripples, spinners) should run.
///
/// Returns `false` when OS/browser reduced motion is active or when running
/// under a test [WidgetsBinding] (unless [debugAllowRepeatingMotionInTests] is
/// enabled for a targeted test).
bool shouldRunRepeatingMotion(BuildContext context) {
  if (isReducedMotionActive(context)) return false;
  if (!debugAllowRepeatingMotionInTests &&
      WidgetsBinding.instance.runtimeType.toString().contains('Test')) {
    return false;
  }
  return true;
}
