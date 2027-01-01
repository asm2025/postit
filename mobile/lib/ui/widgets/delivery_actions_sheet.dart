import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_error.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/publishing.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/publishing/delivery_states.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/notice_list.dart';

List<String> _smallerCopyMediaIds(DeliveryDto delivery) {
  final ids = <String>[];
  for (final notice in delivery.smallerCopies) {
    final media = notice.params?.additionalProperties['media_id'];
    if (media is String && !ids.contains(media)) ids.add(media);
  }
  return ids;
}

Widget _sheetBody({
  required BuildContext context,
  required String title,
  String? description,
  required List<Widget> children,
}) {
  final text = Theme.of(context).textTheme;
  return SafeArea(
    top: false,
    child: Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: text.headlineSmall),
            if (description != null) ...[const SizedBox(height: 6), Text(description, style: text.bodySmall)],
            ...children,
          ],
        ),
      ),
    ),
  );
}

Future<void> showCancelDeliverySheet(
  BuildContext context, {
  required DeliveryDto delivery,
  required List<DeliveryDto> deliveries,
  required void Function(CancelReportDto report) onReport,
  required Future<void> Function() refreshJob,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) =>
      _CancelDeliverySheet(delivery: delivery, deliveries: deliveries, onReport: onReport, refreshJob: refreshJob),
);

class _CancelDeliverySheet extends ConsumerStatefulWidget {
  const _CancelDeliverySheet({
    required this.delivery,
    required this.deliveries,
    required this.onReport,
    required this.refreshJob,
  });

  final DeliveryDto delivery;
  final List<DeliveryDto> deliveries;
  final void Function(CancelReportDto report) onReport;
  final Future<void> Function() refreshJob;

  @override
  ConsumerState<_CancelDeliverySheet> createState() => _CancelDeliverySheetState();
}

class _CancelDeliverySheetState extends ConsumerState<_CancelDeliverySheet> {
  bool _busy = false;
  Object? _error;

  Future<void> _confirm() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final report = await ref.read(publishingRepositoryProvider).cancelDelivery(widget.delivery.id);
      await widget.refreshJob();
      if (!mounted) return;
      widget.onReport(report);
      Navigator.of(context).pop();
    } on Object catch (e) {
      if (!mounted) return;
      if (e is ApiError && e.status == 409) await widget.refreshJob();
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final delivery = widget.delivery;
    final body = delivery.state == DeliveryStateDto.inFlight
        ? l.cancel_delivery_body_in_flight
        : delivery.operation == OperationDto.direct && delivery.state == DeliveryStateDto.processing
        ? '${l.cancel_delivery_body} ${l.cancel_delivery_body_direct}'
        : l.cancel_delivery_body;
    return _sheetBody(
      context: context,
      title: l.cancel_delivery_title,
      description: body,
      children: [
        if (_error case final error?)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              messageFor(context, error),
              key: const ValueKey('action-error'),
              style: text.bodySmall?.copyWith(color: tokens.danger),
            ),
          ),
        const SizedBox(height: 16),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: 8,
          runSpacing: 8,
          children: [
            TextButton(
              key: const ValueKey('delivery-cancel-dismiss'),
              onPressed: _busy ? null : () => Navigator.of(context).pop(),
              child: Text(l.action_cancel),
            ),
            FilledButton(
              key: const ValueKey('delivery-cancel-confirm'),
              style: FilledButton.styleFrom(backgroundColor: tokens.danger),
              onPressed: _busy ? null : _confirm,
              child: Text(l.cancel_delivery_button),
            ),
          ],
        ),
      ],
    );
  }
}

Future<void> showRetryDeliverySheet(
  BuildContext context, {
  required DeliveryDto delivery,
  required Future<void> Function() refreshJob,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => _RetryDeliverySheet(delivery: delivery, refreshJob: refreshJob),
);

class _RetryDeliverySheet extends ConsumerStatefulWidget {
  const _RetryDeliverySheet({required this.delivery, required this.refreshJob});
  final DeliveryDto delivery;
  final Future<void> Function() refreshJob;

  @override
  ConsumerState<_RetryDeliverySheet> createState() => _RetryDeliverySheetState();
}

class _RetryDeliverySheetState extends ConsumerState<_RetryDeliverySheet> {
  bool _confirmed = false;
  bool _acknowledged = false;
  late bool _askAck = actionsForDelivery(widget.delivery).acknowledgeUnknown;
  bool _busy = false;
  Object? _error;

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(publishingRepositoryProvider)
          .retryDelivery(widget.delivery.id, confirm: true, acknowledgeOutcomeUnknown: _askAck && _acknowledged);
      await widget.refreshJob();
      if (mounted) Navigator.of(context).pop();
    } on ApiError catch (e) {
      if (!mounted) return;
      if (e.code == 'acknowledgment_required') {
        setState(() {
          _askAck = true;
          _acknowledged = false;
          _busy = false;
          _error = e;
        });
        return;
      }
      if (e.status == 409) await widget.refreshJob();
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e;
        });
      }
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    return _sheetBody(
      context: context,
      title: l.retry_title,
      description: l.retry_body,
      children: [
        CheckboxListTile(
          key: const ValueKey('retry-confirm'),
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          title: Text(l.retry_confirm),
          value: _confirmed,
          onChanged: _busy ? null : (on) => setState(() => _confirmed = on ?? false),
        ),
        if (_askAck)
          CheckboxListTile(
            key: const ValueKey('retry-acknowledge'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(l.retry_acknowledge),
            value: _acknowledged,
            onChanged: _busy ? null : (on) => setState(() => _acknowledged = on ?? false),
          ),
        if (_error case final error?)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              messageFor(context, error),
              key: const ValueKey('action-error'),
              style: text.bodySmall?.copyWith(color: tokens.danger),
            ),
          ),
        const SizedBox(height: 12),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: 8,
          runSpacing: 8,
          children: [
            TextButton(
              key: const ValueKey('retry-dismiss'),
              onPressed: _busy ? null : () => Navigator.of(context).pop(),
              child: Text(l.action_cancel),
            ),
            FilledButton(
              key: const ValueKey('retry-submit'),
              onPressed: _busy || !_confirmed || (_askAck && !_acknowledged) ? null : _submit,
              child: Text(l.retry_button),
            ),
          ],
        ),
      ],
    );
  }
}

Future<void> showAgreeSmallerCopiesSheet(
  BuildContext context, {
  required DeliveryDto delivery,
  required String? platformName,
  required Future<void> Function() refreshJob,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => _AgreeSmallerCopiesSheet(delivery: delivery, platformName: platformName, refreshJob: refreshJob),
);

class _AgreeSmallerCopiesSheet extends ConsumerStatefulWidget {
  const _AgreeSmallerCopiesSheet({required this.delivery, required this.platformName, required this.refreshJob});
  final DeliveryDto delivery;
  final String? platformName;
  final Future<void> Function() refreshJob;

  @override
  ConsumerState<_AgreeSmallerCopiesSheet> createState() => _AgreeSmallerCopiesSheetState();
}

class _AgreeSmallerCopiesSheetState extends ConsumerState<_AgreeSmallerCopiesSheet> {
  bool _confirmed = false;
  bool _busy = false;
  Object? _error;

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(publishingRepositoryProvider)
          .agreeSmallerCopies(widget.delivery.id, confirm: true, mediaIds: _smallerCopyMediaIds(widget.delivery));
      await widget.refreshJob();
      if (mounted) Navigator.of(context).pop();
    } on ApiError catch (e) {
      if (e.status == 409) await widget.refreshJob();
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e;
        });
      }
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final empty = widget.delivery.smallerCopies.isEmpty;
    return _sheetBody(
      context: context,
      title: empty ? l.agree_empty_title : l.agree_title,
      description: empty ? l.agree_empty_body : l.agree_body,
      children: [
        const SizedBox(height: 8),
        NoticeLines(notices: widget.delivery.smallerCopies, platformName: widget.platformName),
        CheckboxListTile(
          key: const ValueKey('agree-confirm'),
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          title: Text(empty ? l.agree_empty_confirm : l.agree_confirm),
          value: _confirmed,
          onChanged: _busy ? null : (on) => setState(() => _confirmed = on ?? false),
        ),
        if (_error case final error?)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              messageFor(context, error),
              key: const ValueKey('action-error'),
              style: text.bodySmall?.copyWith(color: tokens.danger),
            ),
          ),
        const SizedBox(height: 12),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: 8,
          runSpacing: 8,
          children: [
            TextButton(
              key: const ValueKey('agree-dismiss'),
              onPressed: _busy ? null : () => Navigator.of(context).pop(),
              child: Text(l.action_cancel),
            ),
            FilledButton(
              key: const ValueKey('agree-submit'),
              onPressed: _busy || !_confirmed ? null : _submit,
              child: Text(empty ? l.agree_empty_button : l.agree_button),
            ),
          ],
        ),
      ],
    );
  }
}

Future<void> showResolveDeliverySheet(
  BuildContext context, {
  required DeliveryDto delivery,
  required Future<void> Function() refreshJob,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => _ResolveDeliverySheet(delivery: delivery, refreshJob: refreshJob),
);

class _ResolveDeliverySheet extends ConsumerStatefulWidget {
  const _ResolveDeliverySheet({required this.delivery, required this.refreshJob});
  final DeliveryDto delivery;
  final Future<void> Function() refreshJob;

  @override
  ConsumerState<_ResolveDeliverySheet> createState() => _ResolveDeliverySheetState();
}

class _ResolveDeliverySheetState extends ConsumerState<_ResolveDeliverySheet> {
  bool _busy = false;
  Object? _error;

  Future<void> _resolve(ResolvedOutcome outcome) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(publishingRepositoryProvider).resolveDelivery(widget.delivery.id, outcome);
      await widget.refreshJob();
      if (mounted) Navigator.of(context).pop();
    } on ApiError catch (e) {
      if (e.status == 409) await widget.refreshJob();
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e;
        });
      }
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final tokens = context.tokens;
    return _sheetBody(
      context: context,
      title: l.resolve_title,
      description: l.resolve_body,
      children: [
        if (_error case final error?)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              messageFor(context, error),
              key: const ValueKey('action-error'),
              style: text.bodySmall?.copyWith(color: tokens.danger),
            ),
          ),
        const SizedBox(height: 16),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton(
              key: const ValueKey('resolve-failed'),
              onPressed: _busy ? null : () => _resolve(ResolvedOutcome.failed),
              child: Text(l.resolve_failed),
            ),
            FilledButton(
              key: const ValueKey('resolve-published'),
              onPressed: _busy ? null : () => _resolve(ResolvedOutcome.published),
              child: Text(l.resolve_published),
            ),
          ],
        ),
      ],
    );
  }
}
