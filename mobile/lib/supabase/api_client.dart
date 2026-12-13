import 'dart:async';
import 'dart:convert';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/network/api_exception.dart';

/// Calls `public.api(op, args)` on Supabase. Every state-changing operation in the app goes
/// through here, so the database (not the device) decides whether it is allowed and whether it
/// succeeded. Failures arrive as [ApiException]s with the server's stable error code; no
/// connection is reported as [ApiException.network], never as success.
class ApiClient {
  ApiClient(this._client);

  final SupabaseClient _client;

  Future<dynamic> call(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    try {
      final result = await _client
          .rpc<dynamic>('api', params: {'op': op, 'args': args})
          .timeout(const Duration(seconds: 30));
      return _plain(result);
    } catch (e) {
      throw mapSupabaseError(e);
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

  /// Normalise to plain JSON types.
  static dynamic _plain(Object? value) => jsonDecode(jsonEncode(value));
}

/// Turns any Supabase/PostgREST/network failure into the app's [ApiException].
ApiException mapSupabaseError(Object e) {
  if (e is ApiException) return e;
  if (e is PostgrestException) {
    // public.api raises its stable code in `message`, the HTTP-like status in `hint`.
    if (e.code == 'P0001' && RegExp(r'^[A-Z_]+$').hasMatch(e.message)) {
      Map<String, dynamic> details = const {};
      final raw = e.details;
      if (raw is String && raw.startsWith('{')) {
        try {
          details = (jsonDecode(raw) as Map).cast<String, dynamic>();
        } on FormatException {
          // Keep the code; details are optional.
        }
      }
      return ApiException(
        code: e.message,
        statusCode: int.tryParse(e.hint ?? ''),
        details: details,
      );
    }
    if (e.code == 'PGRST301' || e.code == '401') {
      return const ApiException(code: 'UNAUTHENTICATED', statusCode: 401);
    }
    return ApiException(code: 'INTERNAL', statusCode: 500, message: e.message);
  }
  if (e is TimeoutException || e is AuthRetryableFetchException) {
    return const ApiException(code: ApiException.network);
  }
  final text = e.toString();
  if (text.contains('SocketException') ||
      text.contains('ClientException') ||
      text.contains('Failed host lookup') ||
      text.contains('Connection')) {
    return const ApiException(code: ApiException.network);
  }
  return ApiException(code: 'INTERNAL', statusCode: 500, message: text);
}
