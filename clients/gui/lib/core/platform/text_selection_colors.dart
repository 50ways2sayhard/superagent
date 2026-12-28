import 'package:material_ui/material_ui.dart' show Brightness, Color;

const _selectionAccentLight = Color(0xFF539AF8);
const _selectionAccentDark = Color(0xFF63A8F8);
const _selectionHighlightLight = Color(0x59539AF8);
const _selectionHighlightDark = Color(0x6663A8F8);

Color textSelectionAccent(Brightness brightness) =>
    brightness == Brightness.dark
    ? _selectionAccentDark
    : _selectionAccentLight;

Color textSelectionHighlight(Brightness brightness) =>
    brightness == Brightness.dark
    ? _selectionHighlightDark
    : _selectionHighlightLight;
