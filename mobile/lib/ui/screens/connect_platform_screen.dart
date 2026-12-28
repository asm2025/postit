import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/data/deep_links/oauth_return_listener.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/errors/oauth_result.dart';
import 'package:postit/ui/theme/tokens.dart';
import 'package:postit/ui/widgets/auto_text.dart';
import 'package:postit/ui/widgets/load_error.dart';
import 'package:postit/ui/widgets/platform_badge.dart';
import 'package:url_launcher/url_launcher.dart';

/// Choose a platform to connect an account on.
class ConnectPlatformScreen extends ConsumerStatefulWidget {
  const ConnectPlatformScreen({super.key});

  @override
  ConsumerState<ConnectPlatformScreen> createState() => _ConnectPlatformScreenState();
}

class _ConnectPlatformScreenState extends ConsumerState<ConnectPlatformScreen> {
  String? _busyId;
  String? _error;

  Future<void> _startOAuth(AgentDescriptor platform) async {
    ref.read(oauthResultCodeProvider.notifier).set(null);
    setState(() {
      _busyId = platform.platform.toJson() as String;
      _error = null;
    });
    try {
      final config = ref.read(appConfigProvider);
      final started = await ref
          .read(accountsRepositoryProvider)
          .startOAuth(platform.platform.toJson() as String, '${config.scheme}://oauth-done');
      await launchUrl(Uri.parse(started.authorizeUrl), mode: LaunchMode.externalApplication);
    } on Object catch (e) {
      if (mounted) setState(() => _error = messageFor(context, e));
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final platforms = ref.watch(platformsProvider);
    final resultCode = ref.watch(oauthResultCodeProvider);
    final colors = context.tokens;
    return Scaffold(
      appBar: AppBar(title: Text(l.accounts_connect)),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (resultCode != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Text(
                oauthResultMessage(context, resultCode),
                key: const ValueKey('oauth-result-error'),
                style: TextStyle(color: colors.danger),
              ),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Text(_error!, style: TextStyle(color: colors.danger)),
            ),
          Expanded(
            child: switch (platforms) {
              AsyncData(:final value) =>
                value.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(l.connect_none, textAlign: TextAlign.center),
                        ),
                      )
                    : ListView(
                        padding: const EdgeInsets.all(16),
                        children: [
                          for (final platform in value)
                            Card(
                              key: ValueKey('platform-${platform.platform.toJson()}'),
                              child: ListTile(
                                // The title already says the name.
                                leading: ExcludeSemantics(child: PlatformBadge(platform: platform, showName: false)),
                                title: AutoDirectionText(platform.displayName),
                                subtitle: Text(
                                  platform.connect.method == ConnectMethodMethod.credentials
                                      ? l.connect_via_credentials
                                      : l.connect_via_oauth,
                                ),
                                trailing: FilledButton(
                                  key: ValueKey('connect-${platform.platform.toJson()}'),
                                  onPressed: _busyId != null
                                      ? null
                                      : platform.connect.method == ConnectMethodMethod.credentials
                                      ? () => context.go(
                                          '/profile/accounts/connect/${platform.platform.toJson()}/credentials',
                                        )
                                      : () => _startOAuth(platform),
                                  child: Text(l.connect_button),
                                ),
                              ),
                            ),
                        ],
                      ),
              AsyncError() => LoadError(state: platforms, onRetry: () => ref.invalidate(platformsProvider)),
              _ => const Center(child: CircularProgressIndicator()),
            },
          ),
        ],
      ),
    );
  }
}
