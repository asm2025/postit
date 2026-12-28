import 'package:dio/dio.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/http/api_call.dart';

/// The expiry field of a grant change: unchanged, cleared to never expire, or set to a UTC time.
sealed class ExpiryPatch {
  const ExpiryPatch();
  const factory ExpiryPatch.keep() = _KeepExpiry;
  const factory ExpiryPatch.clear() = _ClearExpiry;
  const factory ExpiryPatch.set(DateTime utc) = _SetExpiry;

  Map<String, Object?> toJsonPatch();
}

final class _KeepExpiry extends ExpiryPatch {
  const _KeepExpiry();
  @override
  Map<String, Object?> toJsonPatch() => const {};
}

final class _ClearExpiry extends ExpiryPatch {
  const _ClearExpiry();
  @override
  Map<String, Object?> toJsonPatch() => const {'expires_at': null};
}

final class _SetExpiry extends ExpiryPatch {
  const _SetExpiry(this.utc);
  final DateTime utc;
  @override
  Map<String, Object?> toJsonPatch() => {'expires_at': utc.toUtc().toIso8601String()};
}

/// The account limit of a grant change. Only `all_accounts: true` or `account_ids` can be sent,
/// never both, and `all_accounts: false` is refused by the server.
sealed class AccountLimitPatch {
  const AccountLimitPatch();
  const factory AccountLimitPatch.keep() = _KeepLimit;
  const factory AccountLimitPatch.all() = _AllLimit;
  const factory AccountLimitPatch.only(List<String> accountIds) = _OnlyLimit;

  Map<String, Object?> toJsonPatch();
}

final class _KeepLimit extends AccountLimitPatch {
  const _KeepLimit();
  @override
  Map<String, Object?> toJsonPatch() => const {};
}

final class _AllLimit extends AccountLimitPatch {
  const _AllLimit();
  @override
  Map<String, Object?> toJsonPatch() => const {'all_accounts': true};
}

final class _OnlyLimit extends AccountLimitPatch {
  const _OnlyLimit(this.accountIds);
  final List<String> accountIds;
  @override
  Map<String, Object?> toJsonPatch() => {'account_ids': accountIds};
}

/// Delegations: grants the user gave, grants received, changes, revocation and leaving.
class DelegationsRepository {
  DelegationsRepository(Dio dio) : _dio = dio, _api = DelegationsClient(dio), _users = UsersClient(dio);

  final Dio _dio;
  final DelegationsClient _api;
  final UsersClient _users;

  Future<PageDelegationDto> granted({int page = 1, int pageSize = 20}) =>
      apiCall(() => _api.listDelegations(page: page, pageSize: pageSize));

  Future<PageDelegationDto> received({int page = 1, int pageSize = 20}) =>
      apiCall(() => _api.listReceivedDelegations(page: page, pageSize: pageSize));

  Future<LookupUserDto?> lookup(String email) => apiCall(() async => (await _users.lookupUser(email: email)).user);

  Future<DelegationDto> grant({
    required String delegateId,
    required LevelDto level,
    List<String>? accountIds,
    DateTime? expiresAt,
  }) => apiCall(
    () => _api.grantDelegation(
      body: GrantDelegationRequest(delegateId: delegateId, level: level, accountIds: accountIds, expiresAt: expiresAt),
    ),
  );

  /// Changes a grant with a raw JSON map so absent fields stay absent and `expires_at` can be
  /// explicitly `null` to clear it.
  Future<DelegationDto> change(
    String id, {
    LevelDto? level,
    AccountLimitPatch accounts = const AccountLimitPatch.keep(),
    ExpiryPatch expiresAt = const ExpiryPatch.keep(),
  }) async {
    final body = <String, Object?>{};
    if (level != null) body['level'] = level.toJson();
    body.addAll(accounts.toJsonPatch());
    body.addAll(expiresAt.toJsonPatch());
    return apiCall(() async {
      final response = await _dio.patch<Map<String, dynamic>>(
        '/api/v1/delegations/$id',
        data: body,
        options: Options(contentType: Headers.jsonContentType),
      );
      return DelegationDto.fromJson(response.data!);
    });
  }

  Future<void> revoke(String id) => apiCall(() => _api.revokeDelegation(id: id));

  Future<void> leave(String id) => apiCall(() => _api.leaveDelegation(id: id));
}
