import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sianetak_customer/core/network/api_exception.dart';
import 'package:sianetak_customer/supabase/repositories/auth_repository.dart';
import 'package:sianetak_customer/supabase/api_client.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  test('a server rule failure keeps its stable code and status', () {
    final e = mapSupabaseError(
      const PostgrestException(
        message: 'OFFER_TAKEN',
        code: 'P0001',
        hint: '409',
        details: '{"retryAfterMinutes":2}',
      ),
    );
    expect(e.code, 'OFFER_TAKEN');
    expect(e.statusCode, 409);
    expect(e.intDetail('retryAfterMinutes'), 2);
  });

  test('unexpected database errors are not shown as rule failures', () {
    final e = mapSupabaseError(
      const PostgrestException(message: 'boom', code: '42P01'),
    );
    expect(e.code, 'INTERNAL');
  });

  test('timeouts and lost connections are network errors, never success', () {
    expect(
      mapSupabaseError(TimeoutException('slow')).code,
      ApiException.network,
    );
    expect(
      mapSupabaseError(Exception('ClientException: Failed host lookup')).code,
      ApiException.network,
    );
  });

  test('auth failures map to the app codes', () {
    ApiException auth(String message, {String? code, String? status}) =>
        SupabaseAuthRepository.authError(
          AuthException(message, code: code, statusCode: status),
        );
    expect(
      auth('Invalid login credentials', code: 'invalid_credentials').code,
      'INVALID_CREDENTIALS',
    );
    expect(
      auth('Email not confirmed', code: 'email_not_confirmed').code,
      'EMAIL_NOT_CONFIRMED',
    );
    expect(
      auth('User is banned', code: 'user_banned').code,
      'ACCOUNT_DISABLED',
    );
    expect(
      auth('User already registered', code: 'user_already_exists').code,
      'EMAIL_TAKEN',
    );
    expect(
      auth('rate limit', code: 'over_request_rate_limit', status: '429').code,
      'TOO_MANY_ATTEMPTS',
    );
    expect(auth('Database error saving new user').code, 'PHONE_TAKEN');
  });
}
