/// Parses [rawUrl] and returns a [Uri] only when it uses the `http` or `https`
/// scheme with a non-empty host and no embedded userinfo.
///
/// Leading and trailing whitespace is trimmed before parsing. Returns `null`
/// for empty inputs, malformed URIs, scheme-only strings (for example
/// `https://`), relative URLs, URIs containing userinfo (for example
/// `https://trusted.com@evil.com`), or any non-HTTP(S) scheme such as `file:`,
/// `javascript:`, or custom OS protocol handlers.
Uri? parseAllowedExternalUri(String rawUrl) {
  final trimmed = rawUrl.trim();
  if (trimmed.isEmpty) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri == null) return null;
  if (uri.scheme != 'http' && uri.scheme != 'https') return null;
  if (uri.host.isEmpty) return null;
  if (uri.userInfo.isNotEmpty) return null;
  return uri;
}
