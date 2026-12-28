/// A postit server address: an https URL with a host and nothing else that could change the
/// request's meaning (no userinfo, query or fragment). A trailing slash is trimmed.
Uri validateServerUrl(String raw) {
  final trimmed = raw.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      uri.scheme.toLowerCase() != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      trimmed.contains('?') ||
      trimmed.contains('#')) {
    throw FormatException('Invalid server address', raw);
  }
  var path = uri.path;
  while (path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  return uri.replace(path: path);
}
