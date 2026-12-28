import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/l10n/gen/app_localizations.dart';
import 'package:postit/state/platforms.dart';
import 'package:postit/ui/errors/messages.dart';
import 'package:postit/ui/widgets/platform_badge.dart';

/// Choose a platform to connect an account on.
class ConnectPlatformScreen extends ConsumerWidget {
  const ConnectPlatformScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final platforms = ref.watch(platformsProvider);
    return Scaffold(
      appBar: AppBar(title: Text(l.accounts_connect)),
      body: switch (platforms) {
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
                          leading: PlatformBadge(platform: platform, showName: false),
                          title: PlatformBadge(platform: platform),
                          subtitle: Text(
                            platform.connect.method == ConnectMethodMethod.credentials
                                ? l.connect_via_credentials
                                : l.connect_via_oauth,
                          ),
                          trailing: FilledButton(
                            key: ValueKey('connect-${platform.platform.toJson()}'),
                            onPressed: platform.connect.method == ConnectMethodMethod.credentials
                                ? () =>
                                      context.go('/profile/accounts/connect/${platform.platform.toJson()}/credentials')
                                : null,
                            child: Text(l.connect_button),
                          ),
                        ),
                      ),
                  ],
                ),
        AsyncError(:final error) => Center(child: Text(messageFor(context, error))),
        _ => const Center(child: CircularProgressIndicator()),
      },
    );
  }
}
