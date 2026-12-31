import 'package:flutter/widgets.dart' show TextDirection;
import 'package:intl/intl.dart' show Bidi;
import 'package:postit/api/exports.dart';

/// The stored email document of a target's patch, or null when there is none or this app cannot
/// read it. Use [hasUnreadableEmail] to tell the two apart.
EmailDocument? parseEmailFromPatch(Map<String, Object?> patch) {
  final raw = patch['email'];
  if (raw is! Map) return null;
  try {
    return EmailDocument.fromJson(Map<String, Object?>.from(raw));
  } on Object {
    return null;
  }
}

/// Whether the patch carries an email document this app cannot read (a block type or shape a
/// newer server added). Such a document is never treated as absent.
bool hasUnreadableEmail(Map<String, Object?> patch) => patch['email'] != null && parseEmailFromPatch(patch) == null;

/// Whether the document has any layout block the mobile app does not edit: a heading, image,
/// button, divider, or raw HTML block.
bool hasRichBlocks(EmailDocument doc) => doc.blocks.any((block) => block is! EmailTextBlock);

/// Whether the mobile app can edit this target's email: an absent email starts one, a text-only
/// one (single-block or AI-drafted multi-paragraph) stays editable, a rich or unreadable one does
/// not.
bool isMobileEditableEmail(Map<String, Object?> patch) {
  if (hasUnreadableEmail(patch)) return false;
  final doc = parseEmailFromPatch(patch);
  return doc == null || !hasRichBlocks(doc);
}

/// The text of a text-only document as one body field, its paragraphs joined by a blank line.
String plainBodyOf(EmailDocument? doc) {
  if (doc == null) return '';
  return doc.blocks.whereType<EmailTextBlock>().map((block) => block.text).join('\n\n');
}

/// Builds the document a mobile edit writes: one text block (none for an empty body), the
/// preheader as typed (an empty one is absent), and the document's own language.
EmailDocument buildPlainTextEmail({
  required String subject,
  String? preheader,
  required String body,
  required EmailLanguage language,
}) => EmailDocument(
  blocks: [if (body.isNotEmpty) EmailTextBlock(text: body)],
  language: language,
  preheader: preheader == null || preheader.isEmpty ? null : preheader,
  subject: subject,
);

/// The brand profile's default language when the app can write email in it, else `en-US`. An
/// unknown tag is never written into a new document.
EmailLanguage defaultEmailLanguage(BrandProfileDto? brand) {
  final tag = brand?.defaultLanguage;
  for (final value in EmailLanguageValue.values) {
    if (value.value == tag) return EmailLanguageKnown(value);
  }
  return EmailLanguage.enUs;
}

/// The reading direction of an email document, from its language (including a tag this app was
/// built before), regardless of the app's own direction.
TextDirection emailDirection(EmailLanguage language) =>
    Bidi.isRtlLanguage(language.toJson()) ? TextDirection.rtl : TextDirection.ltr;
