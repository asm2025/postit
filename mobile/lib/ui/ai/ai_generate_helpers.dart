import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/composer_state.dart';
import 'package:postit/ui/compose/text_measure.dart';
import 'package:postit/ui/format.dart';

const aiPromptMaxChars = 8000;
const aiTargetsMax = 20;
const aiMediaMax = 10;
const _emailPatchKey = 'email';

/// The picker value for "the provider's default model"; a real model ID never starts with a space.
const aiProviderDefaultModel = ' provider-default';

/// Where the sheet's generation stands. It outlives the sheet, which can be closed meanwhile.
class AiDraftRun {
  const AiDraftRun({this.pending = false, this.error, this.applied = 0, this.retired = false});

  final bool pending;
  final Object? error;

  /// How many drafts were applied, so an open sheet knows when to close.
  final int applied;

  /// Whether the composer moved on to another post: the sheet closes and no draft is applied.
  final bool retired;
}

/// What the sheet and random mode share between openings: a modal bottom sheet loses its own
/// state when it closes, so the prompt, the picks, and a running generation live here instead.
class AiDraftChoices {
  final ValueNotifier<AiDraftRun> run = ValueNotifier(const AiDraftRun());

  String prompt = '';

  /// Targets the user unticked in the sheet.
  final Set<String> excludedTargets = {};

  /// A BCP 47 tag, or empty for automatic.
  String language = '';

  /// Media the user unticked in the sheet.
  final Set<String> excludedMedia = {};

  /// The provider the user chose; null means the default (else the first).
  String? providerId;

  /// A chosen model per provider ID; absent means the provider's default.
  final Map<String, String> modelByProvider = {};

  bool isTargetSelected(String id) => !excludedTargets.contains(id);

  void setTargetSelected(String id, bool on) {
    if (on) {
      excludedTargets.remove(id);
    } else {
      excludedTargets.add(id);
    }
  }

  bool isMediaSelected(String id) => !excludedMedia.contains(id);

  void setMediaSelected(String id, bool on) {
    if (on) {
      excludedMedia.remove(id);
    } else {
      excludedMedia.add(id);
    }
  }

  String? modelFor(String providerId) => modelByProvider[providerId];

  void setModel(String providerId, String? model) {
    if (model == null || model.isEmpty) {
      modelByProvider.remove(providerId);
    } else {
      modelByProvider[providerId] = model;
    }
  }
}

bool _emailHasContent(Object? email) {
  if (email == null) return false;
  if (email is! Map) return true;
  final subject = email['subject'];
  final preheader = email['preheader'];
  final blocks = email['blocks'];
  if (subject is String && subject.trim().isNotEmpty) return true;
  if (preheader is String && preheader.trim().isNotEmpty) return true;
  if (blocks is List && blocks.isNotEmpty) return true;
  return false;
}

/// Whether applying a draft for [sent] would write over something: text of a sent target (its
/// override or the shared text), or an override the user made. Unsent targets never count, and an
/// empty email document is not content.
bool wouldReplaceDraft(ComposerState state, List<String> sent) {
  for (final account in sent) {
    final patch = state.overrides[account]?.patch ?? const <String, Object?>{};
    final overrideText = patch['text'];
    final text = overrideText is String ? overrideText : state.base.text;
    if (text.trim().isNotEmpty) return true;
    for (final entry in patch.entries) {
      if (entry.key == 'text') continue;
      if (entry.key == _emailPatchKey) {
        if (_emailHasContent(entry.value)) return true;
        continue;
      }
      final value = entry.value;
      if (value == null) return true;
      if (value is String) {
        if (value.trim().isNotEmpty) return true;
      } else if (value is Iterable) {
        if (value.isNotEmpty) return true;
      } else if (value is Map) {
        if (value.isNotEmpty) return true;
      } else {
        return true;
      }
    }
  }
  return false;
}

sealed class AiRequestProblem {
  const AiRequestProblem();
}

final class AiEmptyPrompt extends AiRequestProblem {
  const AiEmptyPrompt();
}

final class AiPromptTooLong extends AiRequestProblem {
  const AiPromptTooLong(this.over);
  final int over;
}

final class AiNoTargets extends AiRequestProblem {
  const AiNoTargets();
}

final class AiTooManyTargets extends AiRequestProblem {
  const AiTooManyTargets();
}

final class AiTooManyMedia extends AiRequestProblem {
  const AiTooManyMedia();
}

final class AiInvalidLink extends AiRequestProblem {
  const AiInvalidLink();
}

final class AiNoProvider extends AiRequestProblem {
  const AiNoProvider();
}

final class AiNoModel extends AiRequestProblem {
  const AiNoModel();
}

/// The first rule a request would break, or null. The server's `422` stays the authority.
AiRequestProblem? checkGenerateRequest({
  required String prompt,
  required List<String> targets,
  required List<String> mediaIds,
  required String? link,
  required String? providerId,
  required String model,
}) {
  final length = measureText(prompt, TextMeasure.codePoints);
  if (prompt.trim().isEmpty) return const AiEmptyPrompt();
  if (length > aiPromptMaxChars) return AiPromptTooLong(length - aiPromptMaxChars);
  if (targets.isEmpty) return const AiNoTargets();
  if (targets.length > aiTargetsMax) return const AiTooManyTargets();
  if (mediaIds.length > aiMediaMax) return const AiTooManyMedia();
  if (link != null && link.trim().isNotEmpty) {
    final uri = Uri.tryParse(link.trim());
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https') || uri.host.isEmpty) {
      return const AiInvalidLink();
    }
  }
  if (providerId == null || providerId.isEmpty) return const AiNoProvider();
  if (model.isEmpty) return const AiNoModel();
  return null;
}

GenerateRequestDto buildGenerateRequest({
  required String prompt,
  required List<String> targets,
  required String? language,
  required List<String> mediaIds,
  required String? link,
  required String providerId,
  required String? model,
}) {
  final trimmedLink = link?.trim();
  return GenerateRequestDto(
    mode: AiModeDto.post,
    prompt: prompt,
    targets: targets,
    mediaIds: mediaIds,
    providerId: providerId,
    language: language == null || language.isEmpty ? null : language,
    link: trimmedLink == null || trimmedLink.isEmpty ? null : trimmedLink,
    model: model == null || model.isEmpty ? null : model,
  );
}

/// Text models first, then the others, preserving relative order.
List<AiModelDto> orderedModels(List<AiModelDto> models) => [
  for (final model in models)
    if (model.kind == AiModelKindDto.text) model,
  for (final model in models)
    if (model.kind != AiModelKindDto.text) model,
];

String aiRequestProblemText(BuildContext context, AiRequestProblem problem) {
  final l = AppLocalizations.of(context);
  return switch (problem) {
    AiEmptyPrompt() => l.ai_panel_problem_prompt_required,
    AiPromptTooLong(:final over) => l.ai_panel_problem_prompt_too_long(
      formatNumber(context, over),
      formatNumber(context, aiPromptMaxChars),
    ),
    AiNoTargets() => l.ai_panel_problem_no_targets,
    AiTooManyTargets() => l.ai_panel_problem_too_many_targets(formatNumber(context, aiTargetsMax)),
    AiTooManyMedia() => l.ai_panel_problem_too_many_media(formatNumber(context, aiMediaMax)),
    AiInvalidLink() => l.ai_panel_problem_link_invalid,
    AiNoProvider() => l.ai_panel_problem_no_provider,
    AiNoModel() => l.ai_panel_problem_no_model,
  };
}
