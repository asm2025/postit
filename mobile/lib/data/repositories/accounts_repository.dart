import 'package:dio/dio.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_call.dart';
import 'package:postit/data/http/api_error.dart';

/// How long a test send may take: the server allows 120 s, and the route must wait for it.
const testEmailTimeout = Duration(seconds: 130);

/// The active workspace's connected accounts, their owner actions, and writing style.
class AccountsRepository {
  AccountsRepository(Dio dio) : _dio = dio, _api = AccountsClient(dio), _workspace = WorkspaceClient(dio);
  final Dio _dio;
  final AccountsClient _api;
  final WorkspaceClient _workspace;

  Future<PageAccountDto> list({bool includeDisconnected = false, int page = 1, int pageSize = 20}) => apiCall(
    () => _api.listAccounts(includeDisconnected: includeDisconnected ? true : null, page: page, pageSize: pageSize),
  );

  Future<AccountDto> get(String id) => apiCall(() => _api.getAccount(id: id));

  Future<AccountDto> update(String id, {String? displayName, bool? testAccount}) => apiCall(
    () => _api.updateAccount(
      id: id,
      body: UpdateAccountRequest(displayName: displayName, testAccount: testAccount),
    ),
  );

  Future<AccountDto> check(String id) => apiCall(() => _api.check(id: id));

  Future<DisconnectResponse> disconnect(String id) => apiCall(() => _api.disconnectAccount(id: id));

  Future<WritingStyleDto> writingStyle(String id) => apiCall(() => _workspace.getWritingStyle(id: id));

  Future<WritingStyleDto> saveWritingStyle(String id, PutWritingStyleRequest body) =>
      apiCall(() => _workspace.putWritingStyle(id: id, body: body));

  Future<DnsCheckResponse> dnsCheck(String id, {String? dkimSelector}) =>
      apiCall(() => _api.dnsCheck(id: id, dkimSelector: dkimSelector));

  Future<OptionsSchema> publishOptions(String id) => apiCall(() => _api.getPublishOptions(id: id));

  Future<EmailPreviewDto> previewEmail(
    String id, {
    required EmailDocument email,
    Map<String, Object?> options = const {},
  }) => apiCall(
    () => _api.previewEmail(
      id: id,
      body: EmailPreviewRequest(
        email: email,
        options: EmailPreviewRequestOptions(additionalProperties: options),
      ),
    ),
  );

  Future<void> testEmail(String id, {required EmailDocument email}) => apiCall(
    () => _api.testEmail(
      id: id,
      body: TestEmailRequest(email: email),
      options: Options(receiveTimeout: testEmailTimeout),
    ),
  );

  Future<AccountImportDto> importCsv(String platform, String csv, {required bool commit}) =>
      apiCall(() => _api.import2(platform: platform, commit: commit, body: csv));

  Future<AccountImportDto> getImport(String id) => apiCall(() => _api.getAccountImport(id: id));

  Future<AccountImportDto> continueImport(String id) => apiCall(() => _api.continueAccountImport(id: id));

  Future<AccountImportDto> cancelImport(String id) => apiCall(() => _api.cancelAccountImport(id: id));

  Future<CredentialCheckResponse> checkCredentials(String platform, Map<String, Object?> values) => apiCall(() async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/v1/accounts/credentials/$platform',
      data: values,
      options: Options(contentType: Headers.jsonContentType),
    );
    return CredentialCheckResponse.fromJson(response.data!);
  });

  Future<ConfirmResponse> confirmConnection(String connectId, List<String> accountIds) => apiCall(
    () => _api.confirm(
      connectId: connectId,
      body: ConfirmRequest(accountIds: accountIds),
    ),
  );

  Future<void> cancelPending(String pendingId) => apiCall(() => _api.cancelPendingConnection(id: pendingId));

  Future<List<PendingSummaryDto>> pendingConnections() => apiCall(_api.listPendingConnections);

  Future<OAuthStartResponse> startOAuth(String platform, String returnTo) => apiCall(
    () => _api.startOauthConnection(
      id: platform,
      body: StartOAuthRequest(returnTo: returnTo),
    ),
  );

  /// The accounts an OAuth sign-in or credential check reached, or null when it is gone.
  Future<PendingConnectionDto?> connectInfo(String connectId) async {
    try {
      return await apiCall(() => _api.getPendingConnection(id: connectId));
    } on ApiError catch (e) {
      if (e.status == 404 || e.code == 'not_found') return null;
      rethrow;
    }
  }
}
