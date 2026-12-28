import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/data/config/server_url.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/server.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/widgets/logo.dart';

/// First launch: confirm or replace the server that came with the build.
class ServerScreen extends ConsumerStatefulWidget {
  const ServerScreen({super.key});

  @override
  ConsumerState<ServerScreen> createState() => _ServerScreenState();
}

class _ServerScreenState extends ConsumerState<ServerScreen> {
  late final TextEditingController _controller;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: ref.read(activeServerUrlProvider).toString());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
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
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.all(24),
              children: [
                const Center(child: PostitWordmark(height: 40)),
                const SizedBox(height: 24),
                Text(l.server_screen_title, style: text.headlineMedium, textAlign: TextAlign.center),
                const SizedBox(height: 8),
                Text(l.server_screen_body, textAlign: TextAlign.center),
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
      ),
    );
  }
}
