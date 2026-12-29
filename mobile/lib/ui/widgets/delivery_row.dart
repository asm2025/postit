import 'package:material_ui/material_ui.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/ui/format.dart';
import 'package:postit/ui/i18n/agent_text.dart';
import 'package:postit/ui/publishing/delivery_states.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/delivery_actions_sheet.dart';
import 'package:postit/ui/widgets/notice_list.dart';
import 'package:postit/ui/widgets/platform_badge.dart';
import 'package:postit/ui/widgets/status_badge.dart';
import 'package:url_launcher/url_launcher.dart';

/// One delivery: where it goes, how far it got, why it is waiting or failed, and what the user
/// can do about it.
class DeliveryRow extends StatelessWidget {
  const DeliveryRow({
    super.key,
    required this.delivery,
    required this.deliveries,
    required this.account,
    required this.platform,
    required this.zone,
    required this.canAct,
    required this.onCancelReport,
    required this.refreshJob,
  });

  final DeliveryDto delivery;
  final List<DeliveryDto> deliveries;
  final AccountDto? account;
  final AgentDescriptor? platform;
  final String zone;
  final bool canAct;
  final void Function(CancelReportDto report) onCancelReport;
  final Future<void> Function() refreshJob;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final error = delivery.lastError;
    final terminal = isTerminalDelivery(delivery.state);
    final showError =
        error != null &&
        delivery.state != DeliveryStateDto.published &&
        delivery.state != DeliveryStateDto.simulated &&
        delivery.state != DeliveryStateDto.canceled;
    final actions = actionsForDelivery(delivery);
    final anyAction = actions.cancel || actions.retry || actions.agree || actions.resolve;
    final hint = parkHintFor(context, delivery, zone: zone);
    return Container(
      key: ValueKey('delivery-${delivery.id}'),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: tokens.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (platform != null) PlatformBadge(platform: platform!, size: 20, showName: false),
              AutoDirectionText(account?.displayName ?? delivery.accountId, style: text.titleSmall),
              StatusBadge(tone: deliveryStateTone(delivery.state), label: deliveryStateLabel(context, delivery.state)),
              if (delivery.remoteUrl case final url?)
                TextButton(
                  key: ValueKey('delivery-remote-${delivery.id}'),
                  onPressed: () => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication),
                  child: Text(l.delivery_remote),
                ),
            ],
          ),
          if (delivery.parkedReason case final reason?) ...[
            const SizedBox(height: 6),
            Text(parkReasonLabel(context, reason), style: text.bodySmall),
            if (hint != null) Text(hint, style: text.bodySmall),
          ],
          if (showError) ...[
            const SizedBox(height: 6),
            if (error.message case final message?)
              Text(
                l.delivery_error(agentText(message)),
                key: ValueKey('delivery-error-${delivery.id}'),
                style: text.bodySmall?.copyWith(color: tokens.danger),
              )
            else
              Wrap(
                spacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    l.delivery_error(errorClassLabel(context, error.class2)),
                    key: ValueKey('delivery-error-${delivery.id}'),
                    style: text.bodySmall?.copyWith(color: tokens.danger),
                  ),
                  Text(
                    error.code,
                    key: ValueKey('delivery-error-code-${delivery.id}'),
                    style: text.labelSmall?.copyWith(color: tokens.danger),
                  ),
                ],
              ),
          ],
          if (delivery.nextAttemptAt case final next? when !terminal) ...[
            const SizedBox(height: 4),
            Text(l.delivery_next(formatDateTime(context, next, zone: zone)), style: text.bodySmall),
          ],
          if (delivery.tries > 1 && delivery.lastTriedAt != null) ...[
            const SizedBox(height: 4),
            Text(
              l.delivery_tried(delivery.tries, formatDateTime(context, delivery.lastTriedAt!, zone: zone)),
              style: text.bodySmall,
            ),
          ],
          if (delivery.remotePublishAt case final remote?) ...[
            const SizedBox(height: 4),
            Text(l.delivery_native_at(formatDateTime(context, remote, zone: zone)), style: text.bodySmall),
          ],
          if (delivery.direct case final direct?) ...[
            const SizedBox(height: 4),
            Text(
              l.delivery_direct(direct.sent, direct.audience, direct.failed, direct.bounced, direct.skipped),
              key: ValueKey('delivery-direct-${delivery.id}'),
              style: text.bodySmall,
            ),
          ],
          if (delivery.smallerCopies.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: NoticeLines(notices: delivery.smallerCopies, platformName: platform?.displayName),
            ),
          if (canAct && anyAction) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                if (actions.cancel)
                  OutlinedButton(
                    key: ValueKey('delivery-cancel-${delivery.id}'),
                    onPressed: () => showCancelDeliverySheet(
                      context,
                      delivery: delivery,
                      deliveries: deliveries,
                      onReport: onCancelReport,
                      refreshJob: refreshJob,
                    ),
                    child: Text(l.queue_action_cancel),
                  ),
                if (actions.retry)
                  OutlinedButton(
                    key: ValueKey('delivery-retry-${delivery.id}'),
                    onPressed: () => showRetryDeliverySheet(context, delivery: delivery, refreshJob: refreshJob),
                    child: Text(l.queue_action_retry),
                  ),
                if (actions.agree)
                  OutlinedButton(
                    key: ValueKey('delivery-agree-${delivery.id}'),
                    onPressed: () => showAgreeSmallerCopiesSheet(
                      context,
                      delivery: delivery,
                      platformName: platform?.displayName,
                      refreshJob: refreshJob,
                    ),
                    child: Text(l.queue_action_agree),
                  ),
                if (actions.resolve)
                  OutlinedButton(
                    key: ValueKey('delivery-resolve-${delivery.id}'),
                    onPressed: () => showResolveDeliverySheet(context, delivery: delivery, refreshJob: refreshJob),
                    child: Text(l.queue_action_resolve),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
