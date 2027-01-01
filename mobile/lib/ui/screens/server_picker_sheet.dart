import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/data/config/server_url.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/server.dart';
import 'package:postit/ui/compose/leave_guard.dart';
import 'package:postit/ui/errors/messages.dart';

Future<void> showServerPickerSheet(BuildContext context) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => const ServerPickerSheet(),
);

/// Shows the current server and lets the user probe and switch to another. Switching while
/// signed in asks first, because it signs the user out.
class ServerPickerSheet extends ConsumerStatefulWidget {
  const ServerPickerSheet({super.key});

  @override
  ConsumerState<ServerPickerSheet> createState() => _ServerPickerSheetState();
}

class _ServerPickerSheetState extends ConsumerState<ServerPickerSheet> {
  final _controller = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<bool> _confirmSwitch(AppLocalizations l, Uri url) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l.server_switch_title),
        content: Text(l.server_switch_body(url.toString())),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: Text(l.action_cancel)),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: Text(l.server_switch_confirm)),
        ],
      ),
    );
    return result ?? false;
  }

  Future<void> _submit() async {
    final l = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final url = validateServerUrl(_controller.text);
      final switcher = ref.read(serverSwitcherProvider);
      final probed = await switcher.probe(url);
      if (mounted) setState(() => _busy = false);
      final signedIn = ref.read(sessionStateProvider).status == SessionStatus.signedIn;
      final current = ref.read(activeServerUrlProvider);
      if (signedIn && url != current) {
        if (!mounted) return;
        if (!await _confirmSwitch(l, url)) return;
        if (!mounted) return;
        if (!await confirmLeaveComposer(context, ref)) return;
      }
      if (!mounted) return;
      Navigator.of(context).pop();
      await switcher.switchTo(url, probed: probed);
    } on FormatException {
      if (mounted) setState(() => _error = l.server_url_invalid);
    } on ServerNoClientException {
      if (mounted) setState(() => _error = l.server_no_client);
    } on Object catch (e) {
      if (mounted) setState(() => _error = messageFor(context, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final current = ref.watch(activeServerUrlProvider);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(l.profile_server, style: text.headlineSmall),
              const SizedBox(height: 16),
              Text(l.server_current, style: text.labelSmall),
              const SizedBox(height: 4),
              Text(current.toString(), style: text.labelSmall),
              const SizedBox(height: 16),
              TextField(
                controller: _controller,
                keyboardType: TextInputType.url,
                autocorrect: false,
                decoration: InputDecoration(labelText: l.server_address, errorText: _error),
                onSubmitted: (_) => _busy ? null : _submit(),
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _busy ? null : _submit,
                child: _busy
                    ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(l.server_continue),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
