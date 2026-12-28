import 'package:dio/dio.dart';
import 'package:postit/api/exports.dart';
import 'package:postit/data/auth/not_signed_in.dart';

/// A failed API call: the problem+json `code` plus its HTTP status. Status 0 and code
/// `network` mean the server was not reached.
class ApiError implements Exception {
  const ApiError(
    this.status,
    this.code, [
    this.detail,
    this.field,
    this.violations = const [],
    this.agentMessage,
    this.retryAfter,
    this.check,
  ]);

  final int status;
  final String code;
  final String? detail;
  final String? field;
  final List<Violation> violations;
  final Message? agentMessage;
  final Duration? retryAfter;

  /// The validation answer carried by a `409 smaller_copies_not_confirmed`, when present.
  final ValidationDto? check;

  factory ApiError.from(int status, Object? body) {
    if (body is! Map) return ApiError(status, 'unknown');
    final code = body['code'];
    final detail = body['detail'];
    final field = body['field'];
    Message? agentMessage;
    final rawMessage = body['message'];
    if (rawMessage is Map) {
      try {
        agentMessage = Message.fromJson(Map<String, Object?>.from(rawMessage));
      } on Object {
        agentMessage = null;
      }
    }
    final violations = <Violation>[];
    final rawViolations = body['violations'];
    if (rawViolations is List) {
      for (final item in rawViolations) {
        if (item is! Map) continue;
        try {
          violations.add(Violation.fromJson(Map<String, Object?>.from(item)));
        } on Object {
          // A malformed violation is dropped; it never fails the whole error.
        }
      }
    }
    ValidationDto? check;
    final rawCheck = body['check'];
    if (rawCheck is Map) {
      try {
        check = ValidationDto.fromJson(Map<String, Object?>.from(rawCheck));
      } on Object {
        check = null;
      }
    }
    return ApiError(
      status,
      code is String ? code : 'unknown',
      detail is String ? detail : null,
      field is String ? field : null,
      violations,
      agentMessage,
      null,
      check,
    );
  }

  factory ApiError.fromDio(DioException e) {
    if (e.error is NotSignedIn) return const ApiError(401, 'unauthenticated');
    if (e.error is AuthUnavailable) return const ApiError(0, 'network');
    final response = e.response;
    if (response == null) return const ApiError(0, 'network');
    final base = ApiError.from(response.statusCode ?? 0, response.data);
    Duration? retryAfter;
    final header = response.headers.value('retry-after')?.trim();
    if (header != null) {
      final seconds = int.tryParse(header);
      if (seconds != null && seconds >= 0) retryAfter = Duration(seconds: seconds);
    }
    return ApiError(
      base.status,
      base.code,
      base.detail,
      base.field,
      base.violations,
      base.agentMessage,
      retryAfter,
      base.check,
    );
  }

  @override
  String toString() => 'ApiError($status, $code)';
}
