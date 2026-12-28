import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';

/// Performs a mouse secondary-button click (right-click) at [position]:
/// a full down/up cycle with `kSecondaryMouseButton` active, so both
/// `Listener`-level handlers (forui `FContextMenu`) and the framework's
/// desktop text-selection toolbar see a real right-click.
Future<void> rightClickOn(WidgetTester tester, Offset position) async {
  final gesture = await tester.createGesture(
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await gesture.down(position);
  await gesture.up();
  await gesture.removePointer();
}
