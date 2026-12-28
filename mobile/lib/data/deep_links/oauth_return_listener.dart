import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:postit/api/exports.dart' show PendingConnectionDto;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/data/auth/session_manager.dart';
import 'package:postit/state/accounts.dart';
import 'package:postit/state/gate.dart';
import 'package:postit/state/pending_connection.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/server.dart';
import 'package:postit/state/workspace.dart';
import 'package:postit/ui/router.dart';

/// The oauth-done links the platform sends back. Overridden in tests with a controlled stream.
final oauthLinksProvider = Provider<Stream<Uri>>((ref) {
  final appLinks = AppLinks();
  final initial = appLinks.getInitialLink();
  final controller = StreamController<Uri>.broadcast();
  final subscription = appLinks.uriLinkStream.listen(controller.add, onError: controller.addError);
  unawaited(
    initial.then((uri) {
      if (uri != null) controller.add(uri);
    }, onError: (_) {}),
  );
  ref.onDispose(() async {
    await subscription.cancel();
    await controller.close();
  });
  return controller.stream;
});

class OAuthResultCodeController extends Notifier<String?> {
  @override
  String? build() => null;

  void set(String? code) => state = code;
}

/// An OAuth callback that ended with an error, shown on the platform picker.
final oauthResultCodeProvider = NotifierProvider<OAuthResultCodeController, String?>(OAuthResultCodeController.new);

/// Listens for `{scheme}://oauth-done` and finishes a connection: fetches the pending OAuth
/// result and opens the checklist, or surfaces the translated error. A link that arrives before
/// the shell is ready is held in memory until it is, then handled once.
class OAuthReturnListener extends ConsumerStatefulWidget {
  const OAuthReturnListener({super.key, required this.links, required this.child});

  final Stream<Uri> links;
  final Widget child;

  @override
  ConsumerState<OAuthReturnListener> createState() => _OAuthReturnListenerState();
}

class _OAuthReturnListenerState extends ConsumerState<OAuthReturnListener> {
  StreamSubscription<Uri>? _subscription;
  Uri? _held;
  final Set<String> _handled = {};
  bool _handling = false;

  @override
  void initState() {
    super.initState();
    _subscription = widget.links.listen(_onLink);
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  bool _valid(Uri link) {
    final config = ref.read(appConfigProvider);
    return link.scheme == config.scheme && link.host == 'oauth-done' && (link.path.isEmpty || link.path == '/');
  }

  void _onLink(Uri link) {
    if (!_valid(link)) return;
    final params = link.queryParameters;
    final result = params['result'];
    if (result == 'ok') {
      final connectId = params['connect_id'];
      if (connectId == null || connectId.isEmpty) return;
      if (!_handled.add(connectId)) return;
      _held = link;
      _maybeHandle();
    } else if (result == 'error') {
      final code = params['code'];
      if (code == null || code.isEmpty) return;
      _held = link;
      _maybeHandle();
    }
  }

  bool _ready() {
    final target = gateTarget(
      startup: ref.read(sessionManagerProvider),
      session: ref.read(sessionStateProvider),
      me: ref.read(meProvider),
      serverChosen: ref.read(serverChosenProvider),
    );
    return target == GateTarget.shell && ref.read(meProvider).hasValue;
  }

  void _maybeHandle() {
    if (_held == null || _handling || !mounted) return;
    if (!_ready()) return;
    final link = _held!;
    _held = null;
    _handling = true;
    unawaited(
      _handle(link).catchError((_) {}).whenComplete(() {
        _handling = false;
        if (_held != null) _maybeHandle();
      }),
    );
  }

  Future<void> _ensureOwnWorkspace() async {
    if (ref.read(activeWorkspaceOwnerIdProvider) == null) return;
    ref.read(activeWorkspaceOwnerIdProvider.notifier).switchTo(null);
    await WidgetsBinding.instance.endOfFrame;
    await Future<void>.delayed(Duration.zero);
  }

  Future<void> _handle(Uri link) async {
    final params = link.queryParameters;
    if (params['result'] == 'error') {
      final code = params['code']!;
      await _ensureOwnWorkspace();
      if (!mounted) return;
      ref.read(oauthResultCodeProvider.notifier).set(code);
      ref.read(routerProvider).go('/profile/accounts/connect');
      return;
    }
    final connectId = params['connect_id']!;
    await _ensureOwnWorkspace();
    if (!mounted) return;
    final PendingConnectionDto? info;
    try {
      info = await ref.read(accountsRepositoryProvider).connectInfo(connectId);
    } on Object {
      if (!mounted) return;
      _handled.remove(connectId);
      ref.read(oauthResultCodeProvider.notifier).set('fetch_failed');
      ref.read(routerProvider).go('/profile/accounts/connect');
      return;
    }
    if (!mounted) return;
    if (info == null) {
      ref.read(pendingConnectionProvider.notifier).clear();
      ref.read(routerProvider).go('/profile/accounts/connect/confirm');
      return;
    }
    final userId = ref.read(meProvider).value?.id;
    if (userId == null) return;
    ref
        .read(pendingConnectionProvider.notifier)
        .save(
          PendingConnectionHolder(
            connectId: connectId,
            pendingId: info.pendingId,
            platform: info.platform,
            discovered: info.discovered,
            expiresAt: info.expiresAt,
            userId: userId,
          ),
        );
    ref.read(oauthResultCodeProvider.notifier).set(null);
    ref.read(routerProvider).go('/profile/accounts/connect/confirm');
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(activeServerUrlProvider, (previous, next) {
      if (previous == next) return;
      _held = null;
      _handled.clear();
    });
    ref.listen(sessionStateProvider.select((s) => s.status), (previous, next) {
      if (next != SessionStatus.signedIn) {
        _held = null;
        _handled.clear();
      }
      Future.microtask(_maybeHandle);
    });
    ref.listen(sessionManagerProvider, (previous, next) => Future.microtask(_maybeHandle));
    ref.listen(meProvider, (previous, next) => Future.microtask(_maybeHandle));
    ref.listen(serverChosenProvider, (previous, next) => Future.microtask(_maybeHandle));
    return widget.child;
  }
}
