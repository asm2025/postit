import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:postit/api/auth/auth_client.dart';
import 'package:postit/api/exports.dart' show AuthConfigDto;
import 'package:postit/data/config/server_url.dart';
import 'package:postit/data/http/dev_trust.dart';
import 'package:postit/data/http/dio_factory.dart';
import 'package:postit/data/repositories/auth_config_repository.dart';
import 'package:postit/state/locale.dart';
import 'package:postit/state/media_uploads.dart';
import 'package:postit/state/pending_connection.dart';
import 'package:postit/state/providers.dart';
import 'package:postit/state/workspace.dart';

export 'package:postit/state/providers.dart' show activeServerUrlProvider;

/// The server answered, but it has no sign-in client for this app.
class ServerNoClientException implements Exception {
  const ServerNoClientException();
}

typedef ProbeDio = Dio Function(Uri url);

/// The temporary Dio used to probe a candidate server. Overridden in tests.
final serverProbeDioProvider = Provider<ProbeDio>(
  (ref) => (url) {
    final config = ref.read(appConfigProvider);
    return createDio(
      url,
      trust: trustFor(config, ref.read(trustProvider), url),
      acceptLanguage: () => ref.read(localeProvider).apiTag,
    );
  },
);

class ServerChosenController extends Notifier<bool> {
  @override
  bool build() => ref.watch(preferencesProvider).serverChosen;

  Future<void> markChosen() async {
    state = true;
    await ref.read(preferencesProvider).setServerChosen(true);
  }
}

/// Whether the first-launch server screen has been completed. Stays in memory when storage is
/// unavailable.
final serverChosenProvider = NotifierProvider<ServerChosenController, bool>(ServerChosenController.new);

class ServerSwitcherController {
  ServerSwitcherController(this._ref);
  final Ref _ref;

  /// Fetches the candidate's public auth config and checks that it has a sign-in client for this
  /// platform. Throws [ServerNoClientException] when it does not.
  Future<AuthConfigDto> probe(Uri url) async {
    final dio = _ref.read(serverProbeDioProvider)(url);
    try {
      final auth = await AuthConfigRepository(AuthClient(dio)).load();
      final clientId = clientIdFor(auth, _ref.read(platformProvider));
      if (clientId == null) throw const ServerNoClientException();
      return auth;
    } finally {
      dio.close();
    }
  }

  /// Switches to [url]: probes it unless [probed] is given, signs out and clears the stored
  /// session, persists the URL, marks a server chosen, and rebuilds the server-dependent providers.
  /// The address already in use only marks it chosen and signs nobody out.
  Future<void> switchTo(Uri url, {AuthConfigDto? probed}) async {
    url = validateServerUrl(url.toString());
    if (url == _ref.read(activeServerUrlProvider)) {
      await _ref.read(serverChosenProvider.notifier).markChosen();
      return;
    }
    if (probed == null) await probe(url);
    await _ref.read(uploadQueueProvider.notifier).clearAll();
    final manager = _ref.read(sessionManagerProvider).value;
    if (manager != null) {
      try {
        await manager.signOut();
      } on Object {
        // Best effort: the local sign-out and store clear below still happen.
      }
    }
    try {
      await _ref.read(sessionStoreProvider).clear();
    } on Object {
      // The old refresh token may stay, but the new server's IdP cannot accept it.
    }
    _ref.read(activeWorkspaceOwnerIdProvider.notifier).resetToOwn();
    _ref.read(workspaceNoticeProvider.notifier).dismiss();
    _ref.read(pendingConnectionProvider.notifier).clear();
    await _ref.read(preferencesProvider).setServerUrl(url.toString());
    await _ref.read(serverChosenProvider.notifier).markChosen();
    _ref.invalidate(activeServerUrlProvider);
  }
}

final serverSwitcherProvider = Provider<ServerSwitcherController>(ServerSwitcherController.new);
