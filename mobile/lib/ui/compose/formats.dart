import 'package:postit/api/exports.dart';

/// The formats that apply to [account]: its own when the platform reported any, else the
/// platform's.
List<FormatSpec> effectiveFormats(AccountDto account, AgentDescriptor platform) {
  final own = account.formats;
  if (own != null && own.isNotEmpty) return own;
  return platform.formats;
}

/// The format a post would go out in for one account, as far as the screen needs to know: the
/// format an option selects, else the one validation infers (no media is `text`; otherwise the
/// first format whose media rules take these files). The server decides what is valid.
FormatSpec? selectedFormat(List<FormatSpec> formats, Map<String, Object?> options, List<MediaKind> mediaKinds) {
  for (final format in formats) {
    final selector = format.selectedBy;
    if (selector != null && options[selector.option] == selector.value) return format;
  }
  final inferable = [
    for (final format in formats)
      if (format.selectedBy == null) format,
  ];
  if (mediaKinds.isEmpty) {
    for (final format in inferable) {
      if (format.id == FormatId.text) return format;
    }
    for (final format in inferable) {
      if (format.media.minCount == 0) return format;
    }
    return null;
  }
  for (final format in inferable) {
    final media = format.media;
    if (mediaKinds.length >= media.minCount &&
        mediaKinds.length <= media.maxCount &&
        mediaKinds.every((kind) => media.kinds.contains(kind))) {
      return format;
    }
  }
  return null;
}
