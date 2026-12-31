import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/status_badge.dart';

/// The provider failure reason an `ai_provider_failed` answer carries in `detail`, or null.
AiFailureReasonDto? problemReason(Object? error) {
  if (error is! ApiError || error.code != 'ai_provider_failed') return null;
  final detail = error.detail;
  if (detail == null) return null;
  final parsed = AiFailureReasonDto.fromJson(detail);
  return parsed is AiFailureReasonDtoKnown ? parsed : null;
}

/// The provider's own words an `ai_provider_failed` answer carries, when it gave any.
String? providerMessageOf(Object? error) =>
    error is ApiError && error.code == 'ai_provider_failed' ? error.providerMessage : null;

/// The seconds a rate-limited answer asks the user to wait, the provider's or ours, when it says.
int? waitSecondsOf(Object? error) {
  if (error is! ApiError) return null;
  if (error.code == 'rate_limited' || problemReason(error) == AiFailureReasonDto.rateLimited) {
    return error.retryAfter?.inSeconds;
  }
  return null;
}

/// One sentence for why a provider call failed: what happened and what to do next.
String failureText(BuildContext context, AiFailureReasonDto reason, {int? retryAfterSeconds}) {
  final l = AppLocalizations.of(context);
  final known = reason is AiFailureReasonDtoKnown ? reason.value : null;
  if (known == AiFailureReasonDtoValue.rateLimited && retryAfterSeconds != null) {
    return l.ai_failure_rate_limited_wait(retryAfterSeconds < 1 ? 1 : retryAfterSeconds);
  }
  return switch (known) {
    AiFailureReasonDtoValue.keyRejected => l.ai_failure_key_rejected,
    AiFailureReasonDtoValue.modelNotFound => l.ai_failure_model_not_found,
    AiFailureReasonDtoValue.rateLimited => l.ai_failure_rate_limited,
    AiFailureReasonDtoValue.noCredit => l.ai_failure_no_credit,
    AiFailureReasonDtoValue.badRequest => l.ai_failure_bad_request,
    AiFailureReasonDtoValue.unavailable => l.ai_failure_unavailable,
    AiFailureReasonDtoValue.timeout => l.ai_failure_timeout,
    AiFailureReasonDtoValue.addressRefused => l.ai_failure_address_refused,
    AiFailureReasonDtoValue.invalidResponse => l.ai_failure_invalid_response,
    AiFailureReasonDtoValue.invalidOutput => l.ai_failure_invalid_output,
    null => l.error_ai_provider_failed,
  };
}

/// Whether a call was refused because its provider is gone or none is set up.
bool isProviderRequired(Object? error) => error is ApiError && error.code == 'ai_provider_required';

/// The sentence for any error an AI call can end with: a provider failure by its reason, our own
/// rate limit with the wait, a request timeout, and the generic message for the rest.
String aiErrorText(BuildContext context, Object error, {int? leftSeconds}) {
  final l = AppLocalizations.of(context);
  final reason = problemReason(error);
  if (reason != null) return failureText(context, reason, retryAfterSeconds: leftSeconds ?? waitSecondsOf(error));
  if (error is ApiError) {
    final left = leftSeconds ?? waitSecondsOf(error);
    if (error.code == 'rate_limited' && left != null) return l.ai_limit_wait(left < 1 ? 1 : left);
    if (error.code == 'request_timeout') return l.ai_request_timeout;
  }
  return messageFor(context, error);
}

/// The name to show for a provider: its preset's, or "Custom provider" for a pasted entry.
String presetName(BuildContext context, String presetKey, List<AiPresetDto>? presets) {
  for (final preset in presets ?? const <AiPresetDto>[]) {
    if (preset.key == presetKey) return preset.name;
  }
  return AppLocalizations.of(context).ai_custom_preset;
}

String aiModeLabel(BuildContext context, AiModeDto mode) {
  final l = AppLocalizations.of(context);
  return switch (mode) {
    AiModeDtoKnown(value: AiModeDtoValue.post) => l.ai_mode_post,
    AiModeDtoKnown(value: AiModeDtoValue.reply) => l.ai_mode_reply,
    AiModeDtoKnown(value: AiModeDtoValue.rewrite) => l.ai_mode_rewrite,
    _ => l.ai_mode_unknown,
  };
}

String aiOutcomeLabel(BuildContext context, AiGenerationOutcomeDto outcome) {
  final l = AppLocalizations.of(context);
  return switch (outcome) {
    AiGenerationOutcomeDtoKnown(value: AiGenerationOutcomeDtoValue.ok) => l.ai_outcome_ok,
    AiGenerationOutcomeDtoKnown(value: AiGenerationOutcomeDtoValue.invalidOutput) => l.ai_outcome_invalid_output,
    AiGenerationOutcomeDtoKnown(value: AiGenerationOutcomeDtoValue.failed) => l.ai_outcome_failed,
    _ => l.ai_outcome_unknown,
  };
}

PostitStatusTone aiOutcomeTone(AiGenerationOutcomeDto outcome) => switch (outcome) {
  AiGenerationOutcomeDtoKnown(value: AiGenerationOutcomeDtoValue.ok) => PostitStatusTone.success,
  AiGenerationOutcomeDtoKnown(value: AiGenerationOutcomeDtoValue.invalidOutput) => PostitStatusTone.warning,
  AiGenerationOutcomeDtoKnown(value: AiGenerationOutcomeDtoValue.failed) => PostitStatusTone.danger,
  _ => PostitStatusTone.muted,
};

/// How a provider's connection test ended: that it answered, or why not and the provider's own
/// words when it gave any.
class AiTestResultText extends StatelessWidget {
  const AiTestResultText({super.key, required this.result});

  final AiTestResultDto result;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    if (result.ok) {
      final found = result.modelsFound;
      return Text(found != null ? l.ai_provider_test_ok_models(found) : l.ai_provider_test_ok, style: text.bodyMedium);
    }
    final reason = result.reason;
    final message = result.providerMessage;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          reason != null ? failureText(context, reason) : l.ai_provider_test_failed,
          style: text.bodyMedium?.copyWith(color: tokens.danger),
        ),
        if (message != null && message.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Wrap(
              spacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(l.ai_provider_said, style: text.bodySmall?.copyWith(color: tokens.inkMuted)),
                AutoDirectionText('“$message”', style: text.bodySmall?.copyWith(color: tokens.inkMuted)),
              ],
            ),
          ),
      ],
    );
  }
}

/// An AI call's error: our sentence, then the provider's own words when it gave any. A rate limit
/// that names its wait counts down and goes when the wait is over.
class AiErrorBanner extends StatefulWidget {
  const AiErrorBanner({super.key, required this.error});

  final Object? error;

  @override
  State<AiErrorBanner> createState() => _AiErrorBannerState();
}

class _AiErrorBannerState extends State<AiErrorBanner> {
  Timer? _timer;
  int? _left;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void didUpdateWidget(covariant AiErrorBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.error, widget.error)) _start();
  }

  void _start() {
    _timer?.cancel();
    _timer = null;
    final wait = waitSecondsOf(widget.error);
    if (wait == null) {
      _left = null;
      return;
    }
    if (wait <= 0) {
      _left = 0;
      return;
    }
    _left = wait;
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) return;
      final next = (_left ?? 1) - 1;
      if (next <= 0) {
        timer.cancel();
        _timer = null;
        setState(() => _left = 0);
      } else {
        setState(() => _left = next);
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final error = widget.error;
    if (error == null) return const SizedBox.shrink();
    final tokens = context.tokens;
    final l = AppLocalizations.of(context);
    final style = Theme.of(context).textTheme.bodyMedium?.copyWith(color: tokens.danger);
    final message = providerMessageOf(error);
    final providerSaid = message == null
        ? null
        : Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Wrap(
              spacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  l.ai_provider_said,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: tokens.inkMuted),
                ),
                AutoDirectionText(
                  '“$message”',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: tokens.inkMuted),
                ),
              ],
            ),
          );

    if (waitSecondsOf(error) != null && _left != null) {
      final left = _left!;
      if (left <= 0) return const SizedBox.shrink();
      final full = aiErrorText(context, error);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // The label never changes while the seconds do, so a live region speaks it once.
          Semantics(
            liveRegion: true,
            label: full,
            child: ExcludeSemantics(
              child: Text(aiErrorText(context, error, leftSeconds: left), style: style),
            ),
          ),
          ?providerSaid,
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(liveRegion: true, child: Text(aiErrorText(context, error), style: style)),
        ?providerSaid,
      ],
    );
  }
}
