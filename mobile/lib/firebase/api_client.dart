import 'dart:convert';

import 'package:cloud_functions/cloud_functions.dart';

import '../core/network/api_exception.dart';

/// Calls the `api` Cloud Function. Every state-changing operation in the app goes through here,
/// so the server (not the device) decides whether it is allowed and whether it succeeded.
/// Failures arrive as [ApiException]s with the server's stable error code; no connection is
/// reported as [ApiException.network], never as success.
class ApiClient {
  ApiClient(this._functions);

  final FirebaseFunctions _functions;

  Future<dynamic> call(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    try {
      final result = await _functions
          .httpsCallable(
            'api',
            options: HttpsCallableOptions(timeout: const Duration(seconds: 30)),
          )
          .call<Object?>({'op': op, 'args': args});
      return _plain((result.data as Map<Object?, Object?>)['data']);
    } on FirebaseFunctionsException catch (e) {
      throw mapFunctionsError(e);
    }
  }

  Future<Map<String, dynamic>> map(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async => (await call(op, args)) as Map<String, dynamic>;

  Future<List<Map<String, dynamic>>> list(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async =>
      ((await call(op, args)) as List<dynamic>).cast<Map<String, dynamic>>();

  /// The platform channel hands back loosely typed maps; normalise to JSON types.
  static dynamic _plain(Object? value) => jsonDecode(jsonEncode(value));
}

ApiException mapFunctionsError(FirebaseFunctionsException e) {
  final details = e.details;
  if (details is Map && details['code'] is String) {
    final map = details.map((k, v) => MapEntry(k.toString(), v));
    return ApiException(
      code: details['code'] as String,
      statusCode: details['status'] as int?,
      details: map,
      message: e.message,
    );
  }
  switch (e.code) {
    case 'unavailable':
    case 'deadline-exceeded':
    case 'cancelled':
      return const ApiException(code: ApiException.network);
    case 'unauthenticated':
      return const ApiException(code: 'UNAUTHENTICATED', statusCode: 401);
    case 'permission-denied':
      return const ApiException(code: 'FORBIDDEN', statusCode: 403);
    case 'not-found':
      // A missing function/region is a deployment problem, not a missing record.
      return const ApiException(code: 'SERVICE_UNAVAILABLE', statusCode: 503);
    default:
      return ApiException(
        code: 'INTERNAL',
        statusCode: 500,
        message: e.message,
      );
  }
}
