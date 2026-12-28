import 'package:dio/dio.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_call.dart';

/// The active workspace's connected accounts, their owner actions, and writing style.
class AccountsRepository {
  AccountsRepository(Dio dio) : _api = AccountsClient(dio), _workspace = WorkspaceClient(dio);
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
}
