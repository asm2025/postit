import 'dart:async';
import 'dart:typed_data';

import 'package:postit/api/exports.dart';
import 'package:postit/data/repositories/accounts_repository.dart';
import 'package:postit/data/repositories/platforms_repository.dart';
import 'package:postit/data/repositories/target_groups_repository.dart';

AccountDto fakeAccount(
  String id, {
  String name = 'Shop',
  String platform = 'p1',
  AccountStatusDto status = AccountStatusDto.active,
  bool testAccount = false,
}) => AccountDto.fromJson({
  'id': id,
  'platform': platform,
  'display_name': name,
  'remote_account_id': 'remote-$id',
  'status': status.toJson(),
  'test_account': testAccount,
  'created_at': '2026-10-01T10:00:00Z',
  'updated_at': '2026-10-01T10:00:00Z',
});

AgentDescriptor fakePlatform({
  String id = 'p1',
  String name = 'Social One',
  String color = '#336699',
  List<String> capabilities = const [],
}) => AgentDescriptor.fromJson({
  'platform': id,
  'display_name': name,
  'brand_color': color,
  'kind': 'broadcast',
  'connect': {'method': 'credentials', 'schema': <String, Object?>{}},
  'formats': <Object?>[],
  'capabilities': capabilities,
  'config_schema_version': 1,
  'quota_buckets': <Object?>[],
  'options_schema': <String, Object?>{},
  'guide': {'steps': <Object?>[], 'url': null},
});

WritingStyleDto fakeWritingStyle(
  String accountId, {
  String tone = '',
  EmojiUseDto emoji = EmojiUseDto.none,
  HashtagUseDto hashtags = HashtagUseDto.none,
  String? language,
  String notes = '',
}) => WritingStyleDto(
  accountId: accountId,
  emoji: emoji,
  hashtags: hashtags,
  language: language,
  notes: notes,
  tone: tone,
);

class FakePlatformsRepository implements PlatformsRepository {
  FakePlatformsRepository([List<AgentDescriptor>? platforms]) : platforms = platforms ?? [fakePlatform()];

  List<AgentDescriptor> platforms;

  @override
  Future<List<AgentDescriptor>> list() async => platforms;

  @override
  Future<Uint8List?> icon(String id) async => null;
}

class FakeAccountsRepository implements AccountsRepository {
  FakeAccountsRepository(List<AccountDto> accounts) : accounts = [...accounts];

  List<AccountDto> accounts;
  final styles = <String, WritingStyleDto>{};
  final calls = <String>[];
  final savedStyles = <PutWritingStyleRequest>[];
  Object? failWith;
  CredentialCheckResponse? credentialResponse;
  Object? credentialError;
  final credentialCalls = <Map<String, Object?>>[];
  ConfirmResponse? confirmResponse;
  Object? confirmError;
  final confirmCalls = <Map<String, Object?>>[];
  final pendingCalls = <String>[];
  final cancelPendingCalls = <String>[];
  Object? cancelPendingError;
  final pending = <PendingSummaryDto>[];
  final connectInfoCalls = <String>[];
  PendingConnectionDto? connectInfoResult;
  Object? connectInfoError;
  void Function()? onConnectInfo;
  DnsCheckResponse? dnsResponse;
  Object? dnsError;
  final dnsCalls = <Map<String, Object?>>[];
  final startImportResults = <AccountImportDto>[];
  AccountImportDto? startImportResult;
  Object? startImportError;
  final importCalls = <Map<String, Object?>>[];
  AccountImportDto? currentImport;
  final importGetQueue = <AccountImportDto>[];
  final importGetErrors = <Object>[];
  final importGetCalls = <String>[];
  final continueCalls = <String>[];
  final cancelImportCalls = <String>[];
  OptionsSchema publishOptionsSchema = const OptionsSchema();
  Object? publishOptionsError;
  final publishOptionsCalls = <String>[];
  AccountImportDto? continueResult;
  AccountImportDto? cancelResult;
  final previewCalls = <({String id, EmailDocument email, Map<String, Object?> options})>[];
  Object? previewError;
  EmailPreviewDto Function(String id, EmailDocument email, Map<String, Object?> options)? previewAnswer;
  final testCalls = <({String id, EmailDocument email})>[];
  Object? testError;
  Completer<void>? testGate;

  @override
  Future<EmailPreviewDto> previewEmail(
    String id, {
    required EmailDocument email,
    Map<String, Object?> options = const {},
  }) async {
    previewCalls.add((id: id, email: email, options: Map<String, Object?>.from(options)));
    if (previewError case final error?) throw error;
    final answer = previewAnswer;
    if (answer != null) return answer(id, email, options);
    return EmailPreviewDto(
      subject: email.subject,
      preheader: email.preheader,
      html: '<p>${email.subject}</p>',
      text: 'Text of ${email.subject}',
      violations: const [],
    );
  }

  @override
  Future<void> testEmail(String id, {required EmailDocument email}) async {
    testCalls.add((id: id, email: email));
    final gate = testGate;
    if (gate != null) await gate.future;
    if (testError case final error?) throw error;
  }

  AccountDto _mutate(String id, AccountDto Function(AccountDto) change) {
    final i = accounts.indexWhere((a) => a.id == id);
    accounts[i] = change(accounts[i]);
    return accounts[i];
  }

  @override
  Future<OptionsSchema> publishOptions(String id) async {
    publishOptionsCalls.add(id);
    if (publishOptionsError case final error?) throw error;
    return publishOptionsSchema;
  }

  @override
  Future<PageAccountDto> list({bool includeDisconnected = false, int page = 1, int pageSize = 20}) async {
    calls.add('list');
    if (failWith case final error?) throw error;
    return PageAccountDto.fromJson({
      'data': [for (final a in accounts) a.toJson()],
      'page': 1,
      'page_size': pageSize,
      'total': accounts.length,
    });
  }

  @override
  Future<AccountDto> get(String id) async {
    calls.add('get $id');
    if (failWith case final error?) throw error;
    return accounts.firstWhere((a) => a.id == id);
  }

  @override
  Future<AccountDto> update(String id, {String? displayName, bool? testAccount}) async {
    calls.add('update ${[id, ?displayName, ?(testAccount == null ? null : '$testAccount')].join(' ')}');
    if (failWith case final error?) throw error;
    return _mutate(
      id,
      (a) => AccountDto.fromJson({...a.toJson(), 'display_name': ?displayName, 'test_account': ?testAccount}),
    );
  }

  @override
  Future<AccountDto> check(String id) async {
    calls.add('check $id');
    if (failWith case final error?) throw error;
    return accounts.firstWhere((a) => a.id == id);
  }

  @override
  Future<DisconnectResponse> disconnect(String id) async {
    calls.add('disconnect $id');
    if (failWith case final error?) throw error;
    return DisconnectResponse.fromJson({'canceled_deliveries': 0, 'native_scheduled_remaining': 0});
  }

  @override
  Future<WritingStyleDto> writingStyle(String id) async {
    calls.add('style $id');
    if (failWith case final error?) throw error;
    return styles[id] ?? fakeWritingStyle(id);
  }

  @override
  Future<CredentialCheckResponse> checkCredentials(String platform, Map<String, Object?> values) async {
    credentialCalls.add({'platform': platform, 'values': values});
    if (credentialError case final error?) throw error;
    return credentialResponse ?? CredentialCheckResponse(discovered: const []);
  }

  AccountImportDto _importFallback({required bool commit}) => AccountImportDto(
    commit: commit,
    counts: const {},
    id: 'imp1',
    lastLine: 1,
    lastRow: 0,
    platform: 'p1',
    rows: const [],
    rowsDone: 0,
    rowsTotal: 0,
    status: ImportStateDto.completed,
  );

  @override
  Future<AccountImportDto> importCsv(String platform, String csv, {required bool commit}) async {
    importCalls.add({'platform': platform, 'csv': csv, 'commit': commit});
    if (startImportError case final error?) throw error;
    final result = startImportResults.isNotEmpty
        ? startImportResults.removeAt(0)
        : startImportResult ?? _importFallback(commit: commit);
    currentImport = result;
    return result;
  }

  @override
  Future<AccountImportDto> getImport(String id) async {
    importGetCalls.add(id);
    if (importGetErrors.isNotEmpty) throw importGetErrors.removeAt(0);
    if (importGetQueue.isNotEmpty) {
      currentImport = importGetQueue.removeAt(0);
    }
    return currentImport ?? _importFallback(commit: false);
  }

  @override
  Future<AccountImportDto> continueImport(String id) async {
    continueCalls.add(id);
    if (continueResult case final result?) {
      currentImport = result;
    }
    return currentImport ?? _importFallback(commit: true);
  }

  @override
  Future<AccountImportDto> cancelImport(String id) async {
    cancelImportCalls.add(id);
    if (cancelResult case final result?) {
      currentImport = result;
    }
    return currentImport ?? _importFallback(commit: true);
  }

  @override
  Future<DnsCheckResponse> dnsCheck(String id, {String? dkimSelector}) async {
    dnsCalls.add({'id': id, 'selector': dkimSelector});
    if (dnsError case final error?) throw error;
    return dnsResponse ?? const DnsCheckResponse(findings: []);
  }

  @override
  Future<ConfirmResponse> confirmConnection(String connectId, List<String> accountIds) async {
    confirmCalls.add({'connect_id': connectId, 'account_ids': accountIds});
    if (confirmError case final error?) throw error;
    return confirmResponse ?? ConfirmResponse(connected: const [], skippedElsewhere: 0, unknown: const []);
  }

  @override
  Future<void> cancelPending(String pendingId) async {
    cancelPendingCalls.add(pendingId);
    if (cancelPendingError case final error?) throw error;
    pending.removeWhere((p) => p.pendingId == pendingId);
  }

  @override
  Future<List<PendingSummaryDto>> pendingConnections() async {
    pendingCalls.add('pending');
    if (failWith case final error?) throw error;
    return [...pending];
  }

  @override
  Future<OAuthStartResponse> startOAuth(String platform, String returnTo) => throw UnimplementedError();

  @override
  Future<PendingConnectionDto?> connectInfo(String connectId) async {
    connectInfoCalls.add(connectId);
    onConnectInfo?.call();
    if (connectInfoError case final error?) throw error;
    return connectInfoResult;
  }

  @override
  Future<WritingStyleDto> saveWritingStyle(String id, PutWritingStyleRequest body) async {
    calls.add('save-style $id');
    savedStyles.add(body);
    if (failWith case final error?) throw error;
    final current = styles[id] ?? fakeWritingStyle(id);
    final saved = WritingStyleDto(
      accountId: id,
      emoji: body.emoji ?? current.emoji,
      hashtags: body.hashtags ?? current.hashtags,
      language: body.language,
      notes: body.notes ?? current.notes,
      tone: body.tone ?? current.tone,
      updatedAt: DateTime(2026, 11, 20),
    );
    styles[id] = saved;
    return saved;
  }
}

class FakeTargetGroupsRepository implements TargetGroupsRepository {
  FakeTargetGroupsRepository([List<TargetGroupDto>? groups]) : groups = [...?groups];

  List<TargetGroupDto> groups;
  final calls = <String>[];
  final createCalls = <Map<String, Object?>>[];
  final replaceCalls = <Map<String, Object?>>[];
  final deleted = <String>[];
  Object? failWith;
  int _next = 1;

  @override
  Future<PageTargetGroupDto> list({int page = 1, int pageSize = 20}) async {
    calls.add('list');
    if (failWith case final error?) throw error;
    return PageTargetGroupDto.fromJson({
      'data': [for (final g in groups) g.toJson()],
      'page': 1,
      'page_size': pageSize,
      'total': groups.length,
    });
  }

  @override
  Future<TargetGroupDto> create({required String name, List<String>? accountIds}) async {
    calls.add('create $name');
    createCalls.add({'name': name, 'account_ids': accountIds});
    if (failWith case final error?) throw error;
    var id = 'g${_next++}';
    while (groups.any((g) => g.id == id)) {
      id = 'g${_next++}';
    }
    final group = TargetGroupDto.fromJson({
      'id': id,
      'name': name,
      'account_ids': accountIds ?? <String>[],
      'updated_at': '2026-11-20T10:00:00Z',
    });
    groups.add(group);
    return group;
  }

  @override
  Future<TargetGroupDto> replace(String id, {required String name, required List<String> accountIds}) async {
    calls.add('replace $id $name');
    replaceCalls.add({'id': id, 'name': name, 'account_ids': accountIds});
    if (failWith case final error?) throw error;
    final group = TargetGroupDto.fromJson({
      'id': id,
      'name': name,
      'account_ids': accountIds,
      'updated_at': '2026-11-20T10:00:00Z',
    });
    final i = groups.indexWhere((g) => g.id == id);
    if (i == -1) {
      groups.add(group);
    } else {
      groups[i] = group;
    }
    return group;
  }

  @override
  Future<void> delete(String id) async {
    calls.add('delete $id');
    deleted.add(id);
    if (failWith case final error?) throw error;
    groups.removeWhere((g) => g.id == id);
  }
}
