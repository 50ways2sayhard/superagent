import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/features/file_browser/ui/file_type_icon.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('file type icons', () {
    test('every mapped asset name exists in the vendored icon directory', () {
      // Catches typos in the mapping table and icons dropped when the vendored
      // subset gets refreshed: enumerate the mapping by probing representative
      // file names, then require a real SVG file for each asset base name.
      const probes = [
        'a.dart',
        'a.ts',
        'a.mts',
        'a.js',
        'a.jsx',
        'a.tsx',
        'a.d.ts',
        'a.py',
        'a.rs',
        'a.go',
        'a.java',
        'a.kt',
        'a.c',
        'a.h',
        'a.cpp',
        'a.hpp',
        'a.cs',
        'a.swift',
        'a.rb',
        'a.php',
        'a.lua',
        'a.html',
        'a.css',
        'a.scss',
        'a.less',
        'a.xml',
        'a.vue',
        'a.svelte',
        'a.sql',
        'a.graphql',
        'a.sh',
        'a.ps1',
        'a.bat',
        'a.yaml',
        'a.json',
        'a.ipynb',
        'a.toml',
        'a.md',
        'a.txt',
        'a.pdf',
        'a.doc',
        'a.png',
        'a.svg',
        'a.mp3',
        'a.mp4',
        'a.zip',
        'a.csv',
        'a.db',
        'a.exe',
        'a.key',
        'a.crt',
        'a.ttf',
        'a.diff',
        'a.ini',
        'package-lock.json',
        'Dockerfile',
        'Makefile',
        'LICENSE',
        '.gitignore',
        '.env',
        'go.mod',
      ];
      final assets = <String>{};
      for (final probe in probes) {
        final asset = fileTypeIconAssetFor(probe);
        expect(asset, isNotNull, reason: '$probe should map to a themed icon');
        assets.add(asset!);
      }
      final dir = Directory('assets/file_icons');
      for (final base in assets) {
        expect(
          File('${dir.path}/$base.svg').existsSync(),
          isTrue,
          reason: '$base.svg must be vendored in assets/file_icons',
        );
      }
      // Light variants referenced by the widget must exist too.
      expect(File('${dir.path}/toml_light.svg').existsSync(), isTrue);
    });

    testWidgets('uses the _light variant in light mode and base in dark mode', (
      tester,
    ) async {
      Future<String> assetNameFor(Brightness brightness) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            home: const Scaffold(
              body: FileTypeIcon(
                fileName: 'Cargo.toml',
                size: 16,
                fallbackColor: Colors.grey,
              ),
            ),
          ),
        );
        // MaterialApp animates theme changes; let the interpolation finish
        // before reading the resolved brightness-dependent asset.
        await tester.pumpAndSettle();
        final svg = tester.widget<SvgPicture>(find.byType(SvgPicture));
        return (svg.bytesLoader as SvgAssetLoader).assetName;
      }

      expect(
        await assetNameFor(Brightness.light),
        'assets/file_icons/toml_light.svg',
      );
      expect(await assetNameFor(Brightness.dark), 'assets/file_icons/toml.svg');
    });

    testWidgets('unmapped types render the lucide fallback instead of SVG', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: FileTypeIcon(
              fileName: 'schema.proto',
              size: 16,
              fallbackColor: Colors.grey,
            ),
          ),
        ),
      );
      expect(find.byType(SvgPicture), findsNothing);
      expect(find.byType(Icon), findsOneWidget);
    });
  });
}
