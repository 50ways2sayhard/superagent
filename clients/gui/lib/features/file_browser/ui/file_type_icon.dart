import 'package:material_ui/material_ui.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

/// Per-extension file type icons backed by a vendored subset of the
/// [Material Icon Theme](https://github.com/PKief/vscode-material-icon-theme)
/// (MIT, see `assets/file_icons/MATERIAL_ICON_THEME_LICENSE`).
///
/// [fileTypeIconAssetFor] maps a file name to the base name of a bundled SVG
/// asset, or null when the type has no themed icon. [FileTypeIcon] renders
/// that SVG — the `_light` variant when the app is in light mode and one is
/// bundled (the theme ships darker artwork for light backgrounds under that
/// suffix) — and falls back to the monochrome Lucide glyph of
/// [fileTypeIconFor] for everything else, so unknown types never break the
/// row layout.

/// Bundled SVG base names that also ship a `_light` variant for light themes.
const _bundledLightVariants = {'toml'};

/// Maps [fileName] to a bundled Material Icon Theme SVG base name, or null
/// when no themed icon covers it. More granular than the Lucide fallback:
/// jsx/tsx, js/ts and d.ts all get distinct icons, as do shells, data and
/// config formats.
String? fileTypeIconAssetFor(String fileName) {
  final lower = fileName.toLowerCase();
  // Exact well-known names first: several carry misleading or no extensions.
  switch (lower) {
    case 'package-lock.json':
    case 'pubspec.lock':
    case 'yarn.lock':
    case 'cargo.lock':
    case 'pnpm-lock.yaml':
    case 'poetry.lock':
    case 'gemfile.lock':
    case 'composer.lock':
    case 'podfile.lock':
      return 'lock';
    case 'go.mod':
      return 'go-mod';
  }
  if (lower.endsWith('.lockb') || lower.endsWith('.lock')) {
    return 'lock';
  }
  if (lower == 'dockerfile' ||
      lower == 'containerfile' ||
      lower.startsWith('dockerfile.') ||
      lower == 'docker-compose.yml' ||
      lower == 'docker-compose.yaml') {
    return 'docker';
  }
  if (lower == 'makefile' || lower == 'gnumakefile' || lower == 'justfile') {
    return 'makefile';
  }
  if (lower == 'license' ||
      lower == 'licence' ||
      lower == 'copying' ||
      lower == 'notice' ||
      lower.startsWith('license.') ||
      lower.startsWith('licence.')) {
    return 'license';
  }
  if (lower == '.gitignore' ||
      lower == '.gitattributes' ||
      lower == '.gitmodules') {
    return 'git';
  }
  // TypeScript declaration files before the plain .ts branch.
  if (lower.endsWith('.d.ts')) {
    return 'typescript-def';
  }
  final dot = lower.lastIndexOf('.');
  if (dot <= 0) {
    // Hidden dotfiles are config by nature; bare names stay unmapped.
    return dot == 0 && lower.length > 1 ? 'settings' : null;
  }
  return switch (lower.substring(dot + 1)) {
    'dart' => 'dart',
    'ts' || 'mts' || 'cts' => 'typescript',
    'js' || 'mjs' || 'cjs' => 'javascript',
    'jsx' => 'react',
    'tsx' => 'react_ts',
    'py' || 'pyi' => 'python',
    'rs' => 'rust',
    'go' => 'go',
    'java' => 'java',
    'kt' || 'kts' => 'kotlin',
    'c' => 'c',
    'h' => 'h',
    'cpp' || 'cc' || 'cxx' => 'cpp',
    'hpp' => 'hpp',
    'cs' => 'csharp',
    'swift' => 'swift',
    'rb' => 'ruby',
    'php' => 'php',
    'lua' => 'lua',
    'html' || 'htm' => 'html',
    'css' => 'css',
    'scss' || 'sass' => 'sass',
    'less' => 'less',
    'xml' || 'xaml' => 'xml',
    'vue' => 'vue',
    'svelte' => 'svelte',
    'sql' => 'database',
    'graphql' => 'graphql',
    'sh' || 'bash' || 'zsh' || 'fish' || 'awk' || 'sed' => 'console',
    'ps1' || 'psm1' => 'powershell',
    'bat' || 'cmd' => 'command',
    'yaml' || 'yml' => 'yaml',
    'json' || 'jsonc' || 'json5' || 'jsonl' || 'ndjson' || 'har' => 'json',
    'ipynb' => 'jupyter',
    'toml' => 'toml',
    'md' || 'markdown' || 'mdx' => 'markdown',
    'rst' || 'txt' || 'adoc' || 'org' || 'tex' => 'document',
    'pdf' => 'pdf',
    'doc' || 'docx' || 'rtf' => 'word',
    'png' ||
    'jpg' ||
    'jpeg' ||
    'gif' ||
    'webp' ||
    'ico' ||
    'bmp' ||
    'tif' ||
    'tiff' ||
    'avif' ||
    'heic' ||
    'heif' => 'image',
    'svg' => 'svg',
    'mp3' ||
    'wav' ||
    'ogg' ||
    'flac' ||
    'm4a' ||
    'aac' ||
    'opus' ||
    'mid' ||
    'midi' => 'audio',
    'mp4' || 'mov' || 'mkv' || 'webm' || 'avi' || 'm4v' || 'wmv' => 'video',
    'zip' ||
    'tar' ||
    'gz' ||
    'tgz' ||
    'bz2' ||
    'xz' ||
    '7z' ||
    'rar' ||
    'jar' ||
    'war' ||
    'dmg' ||
    'iso' => 'zip',
    'csv' || 'tsv' || 'xls' || 'xlsx' || 'ods' => 'table',
    'db' || 'sqlite' || 'sqlite3' || 'duckdb' || 'mdb' => 'database',
    'exe' ||
    'dll' ||
    'so' ||
    'dylib' ||
    'bin' ||
    'wasm' ||
    'o' ||
    'a' ||
    'class' ||
    'pyc' => 'exe',
    'key' || 'pem' => 'key',
    'crt' ||
    'cer' ||
    'p12' ||
    'der' ||
    'asc' ||
    'gpg' ||
    'sig' => 'certificate',
    'ttf' || 'otf' || 'woff' || 'woff2' => 'font',
    'diff' || 'patch' => 'diff',
    'ini' ||
    'cfg' ||
    'conf' ||
    'config' ||
    'properties' ||
    'env' ||
    'editorconfig' ||
    'plist' => 'settings',
    _ => null,
  };
}

/// Coarse monochrome Lucide fallback for file types the themed SVG set does
/// not cover. Differentiation comes from shape, in keeping with Forui's
/// visual language.
IconData fileTypeIconFor(String fileName) {
  final lower = fileName.toLowerCase();
  final dot = lower.lastIndexOf('.');
  if (dot <= 0) {
    return dot == 0 && lower.length > 1
        ? LucideIcons.fileCog
        : LucideIcons.file;
  }
  switch (lower.substring(dot + 1)) {
    case 'proto':
    case 'asm':
    case 's':
    case 'vim':
    case 'el':
    case 'clj':
    case 'ex':
    case 'exs':
    case 'erl':
    case 'hrl':
    case 'hs':
    case 'ml':
    case 'r':
    case 'jl':
    case 'pl':
    case 'pm':
    case 'groovy':
    case 'gradle':
    case 'zig':
    case 'scala':
      return LucideIcons.fileCode2;
    default:
      return LucideIcons.file;
  }
}

/// Renders the type-specific icon for [fileName] at [size]: the vendored
/// Material Icon Theme SVG when one covers the type, otherwise the monochrome
/// Lucide glyph in [fallbackColor].
class FileTypeIcon extends StatelessWidget {
  const FileTypeIcon({
    super.key,
    required this.fileName,
    required this.size,
    required this.fallbackColor,
    this.semanticLabel,
  });

  final String fileName;
  final double size;
  final Color fallbackColor;

  /// Optional semantic label for standalone call sites without adjacent file
  /// name text. When omitted or empty, the icon is excluded from semantics as
  /// decorative (WCAG 2.2 SC 1.1.1 Situation F).
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final asset = fileTypeIconAssetFor(fileName);
    final Widget visual;
    if (asset == null) {
      visual = Icon(
        fileTypeIconFor(fileName),
        size: size,
        color: fallbackColor,
      );
    } else {
      final light =
          Theme.of(context).brightness == Brightness.light &&
          _bundledLightVariants.contains(asset);
      visual = SvgPicture.asset(
        'assets/file_icons/${light ? '${asset}_light' : asset}.svg',
        width: size,
        height: size,
        excludeFromSemantics: true,
      );
    }
    final label = semanticLabel?.trim();
    if (label != null && label.isNotEmpty) {
      return Semantics(
        label: label,
        image: true,
        excludeSemantics: true,
        child: visual,
      );
    }
    return ExcludeSemantics(child: visual);
  }
}
