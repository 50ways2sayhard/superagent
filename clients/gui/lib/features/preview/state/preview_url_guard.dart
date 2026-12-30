/// Pure URL validation, normalization, and viewport preset definitions for the
/// Right Dock Preview tab (zero Flutter UI imports).
library;

/// Viewport width presets available in the Preview toolbar.
enum PreviewViewportPreset {
  desktop('桌面', null),
  tablet('平板', 768),
  mobile('手机', 390);

  final String label;
  final double? maxWidth;

  const PreviewViewportPreset(this.label, this.maxWidth);
}

/// Lifecycle state for the Preview tab's local Dev Server launcher.
enum PreviewDevServerStatus {
  idle('未启动'),
  starting('启动中…'),
  running('运行中'),
  error('未就绪');

  final String label;

  const PreviewDevServerStatus(this.label);
}

/// Returns `true` when [uri] uses `http` or `https` and targets a loopback
/// origin (`localhost`, `127.0.0.1`, or `[::1]` / `::1`).
bool isAllowedLoopbackUri(Uri uri) {
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return false;
  final rawHost = uri.host.trim().toLowerCase();
  if (rawHost.isEmpty) return false;
  final host = rawHost.startsWith('[') && rawHost.endsWith(']')
      ? rawHost.substring(1, rawHost.length - 1)
      : rawHost;
  return host == 'localhost' || host == '127.0.0.1' || host == '::1';
}

/// Parses a user-entered or agent-provided preview URL string.
///
/// Bare loopback addresses such as `localhost:3000` or `127.0.0.1:5173/app`
/// automatically default to `http://`. Returns `null` if [raw] is empty or
/// cannot be parsed into a valid HTTP(S) URI with a host.
Uri? parsePreviewUri(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  var candidate = trimmed;
  if (!candidate.contains('://')) {
    candidate = 'http://$candidate';
  }
  final parsed = Uri.tryParse(candidate);
  if (parsed == null) return null;
  final scheme = parsed.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return null;
  if (parsed.host.trim().isEmpty) return null;
  return parsed;
}

/// Formats a compact host[:port] label for tab titles and chips.
String formatPreviewHostLabel(String? rawUrl) {
  if (rawUrl == null || rawUrl.trim().isEmpty) return '预览';
  final uri = parsePreviewUri(rawUrl);
  if (uri == null) return '预览';
  final host = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
  return uri.hasPort ? '$host:${uri.port}' : host;
}
