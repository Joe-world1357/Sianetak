import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/network/api_exception.dart';
import '../../../supabase/api_client.dart';
import '../../../supabase/supabase_config.dart';
import '../domain/auth_models.dart';

/// Accounts live in Supabase Auth (email + password); the profile, role and verification state
/// live in Postgres and are only ever changed by the server (`public.api`).
abstract class AuthRepository {
  /// The account still signed in from the last launch (Supabase keeps the session across
  /// restarts), or null. Throws [ApiException.network] when offline so the app can say so.
  Future<AppUser?> currentUser({bool renew = false});
  Future<AppUser> register({
    required String name,
    required String phone,
    required String email,
    required String password,
    required AccountType type,
  });
  Future<AppUser> signIn({required String email, required String password});
  Future<void> signOut();
  Future<AppUser> updateName(String name);

  /// Multi-role accounts: act as [role] (customer or technician) from now on.
  Future<AppUser> switchRole(UserRole role);
  Future<void> changePassword({required String current, required String next});

  /// Emails a password-reset link. Never reveals whether the address has an account.
  Future<void> sendPasswordReset(String email);

  /// True once an administrator exists; until then the first one can be set up.
  Future<bool> hasAdmin();

  /// First-run: the new account becomes the first administrator. [code] is the setup code
  /// configured on the server.
  Future<AppUser> setupAdmin({
    required String name,
    required String phone,
    required String email,
    required String password,
    required String code,
  });

  /// Admin only: adds another administrator account.
  Future<AppUser> createAdmin({
    required String name,
    required String phone,
    required String email,
    required String password,
  });
  Future<bool> onboardingSeen();
  Future<void> markOnboardingSeen();
}

class SupabaseAuthRepository implements AuthRepository {
  SupabaseAuthRepository(this._client, this._api);

  final SupabaseClient _client;
  final ApiClient _api;

  GoTrueClient get _auth => _client.auth;

  static const _onboardingKey = 'onboardingSeen';

  AppUser _user(Map<String, dynamic> json) => AppUser.fromJson(json);

  @override
  Future<AppUser?> currentUser({bool renew = false}) async {
    if (_auth.currentSession == null) return null;
    try {
      return _user(await _api.map('me'));
    } on ApiException catch (e) {
      if (e.code == 'UNAUTHENTICATED' || e.code == 'ACCOUNT_DISABLED') {
        // No profile, an expired session, or a disabled account: sign out.
        await _auth.signOut().catchError((_) {});
        return null;
      }
      rethrow;
    }
  }

  Future<T> _guard<T>(Future<T> Function() body) async {
    try {
      return await body();
    } on AuthException catch (e) {
      throw authError(e);
    } on ApiException {
      rethrow;
    } catch (e) {
      throw mapSupabaseError(e);
    }
  }

  /// Supabase Auth failures in the app's error codes.
  static ApiException authError(AuthException e) {
    final code = e.code ?? '';
    final text = e.message.toLowerCase();
    if (e is AuthRetryableFetchException) {
      return const ApiException(code: ApiException.network);
    }
    if (code == 'email_not_confirmed' || text.contains('not confirmed')) {
      return const ApiException(code: 'EMAIL_NOT_CONFIRMED', statusCode: 403);
    }
    if (code == 'invalid_credentials' || text.contains('invalid login')) {
      return const ApiException(code: 'INVALID_CREDENTIALS', statusCode: 401);
    }
    if (code == 'user_banned') {
      return const ApiException(code: 'ACCOUNT_DISABLED', statusCode: 403);
    }
    if (code == 'user_already_exists' || code == 'email_exists') {
      return const ApiException(code: 'EMAIL_TAKEN', statusCode: 409);
    }
    if (code == 'weak_password') {
      return const ApiException(code: 'WEAK_PASSWORD', statusCode: 422);
    }
    if (code == 'email_address_invalid' || code == 'validation_failed') {
      return const ApiException(code: 'INVALID_EMAIL', statusCode: 422);
    }
    if (code == 'over_request_rate_limit' ||
        code == 'over_email_send_rate_limit' ||
        e.statusCode == '429') {
      return const ApiException(code: 'TOO_MANY_ATTEMPTS', statusCode: 429);
    }
    // The profile trigger refused the sign-up (for example the phone number was taken
    // between the check and the sign-up).
    if (text.contains('database error')) {
      return const ApiException(code: 'PHONE_TAKEN', statusCode: 409);
    }
    return ApiException(code: 'INTERNAL', statusCode: 500, message: e.message);
  }

  @override
  Future<AppUser> register({
    required String name,
    required String phone,
    required String email,
    required String password,
    required AccountType type,
  }) => _guard(() async {
    // Friendly early answer; the database trigger is the authority (phone is unique).
    if ((await _api.call('phoneAvailable', {'phone': phone})) != true) {
      throw const ApiException(code: 'PHONE_TAKEN', statusCode: 409);
    }
    final res = await _auth.signUp(
      email: email.trim(),
      password: password,
      // Read by the database trigger that creates the profile. A client can only ever ask for
      // customer or technician here; administrators are made by the server alone.
      data: {'name': name.trim(), 'phone': phone, 'role': type.name},
    );
    if (res.session == null) {
      // The project asks new accounts to confirm their email first.
      throw const ApiException(code: 'EMAIL_NOT_CONFIRMED', statusCode: 403);
    }
    return _user(await _api.map('me'));
  });

  @override
  Future<AppUser> signIn({required String email, required String password}) =>
      _guard(() async {
        await _auth.signInWithPassword(email: email.trim(), password: password);
        try {
          return _user(await _api.map('me'));
        } catch (_) {
          await _auth.signOut().catchError((_) {});
          rethrow;
        }
      });

  @override
  Future<void> signOut() => _guard(() => _auth.signOut());

  @override
  Future<AppUser> updateName(String name) async =>
      _user(await _api.map('updateName', {'name': name}));

  @override
  Future<AppUser> switchRole(UserRole role) async =>
      _user(await _api.map('switchRole', {'role': role.name}));

  @override
  Future<void> changePassword({
    required String current,
    required String next,
  }) => _guard(() async {
    final email = _auth.currentUser?.email;
    if (email == null) {
      throw const ApiException(code: 'UNAUTHENTICATED', statusCode: 401);
    }
    try {
      // Re-checks the current password before changing it.
      await _auth.signInWithPassword(email: email, password: current);
    } on AuthException catch (e) {
      final mapped = authError(e);
      if (mapped.code == 'INVALID_CREDENTIALS') {
        throw const ApiException(code: 'WRONG_PASSWORD', statusCode: 422);
      }
      throw mapped;
    }
    await _auth.updateUser(UserAttributes(password: next));
  });

  @override
  Future<void> sendPasswordReset(String email) async {
    try {
      await _auth.resetPasswordForEmail(email.trim());
    } on AuthException catch (e) {
      final mapped = authError(e);
      // Same answer whether or not the address has an account.
      if (mapped.code == 'INVALID_EMAIL' ||
          mapped.code == 'INVALID_CREDENTIALS') {
        return;
      }
      throw mapped;
    }
  }

  @override
  Future<bool> hasAdmin() async {
    try {
      return (await _api.call('hasAdmin')) == true;
    } catch (_) {
      return true; // offline or not reachable: don't offer first-run setup
    }
  }

  Future<Map<String, dynamic>> _adminFunction(Map<String, dynamic> body) =>
      _guard(() async {
        try {
          final res = await _client.functions.invoke(
            SupabaseConfig.adminFunction,
            body: body,
          );
          return (res.data as Map).cast<String, dynamic>();
        } on FunctionException catch (e) {
          final details = e.details;
          if (details is Map && details['code'] is String) {
            throw ApiException(
              code: details['code'] as String,
              statusCode: e.status,
            );
          }
          if (e.status == 404) {
            throw const ApiException(
              code: 'SERVICE_UNAVAILABLE',
              statusCode: 503,
            );
          }
          throw ApiException(code: 'INTERNAL', statusCode: e.status);
        }
      });

  @override
  Future<AppUser> setupAdmin({
    required String name,
    required String phone,
    required String email,
    required String password,
    required String code,
  }) async {
    await _adminFunction({
      'action': 'setup',
      'name': name,
      'phone': phone,
      'email': email,
      'password': password,
      'code': code,
    });
    return signIn(email: email, password: password);
  }

  @override
  Future<AppUser> createAdmin({
    required String name,
    required String phone,
    required String email,
    required String password,
  }) async => _user(
    await _adminFunction({
      'action': 'create',
      'name': name,
      'phone': phone,
      'email': email,
      'password': password,
    }),
  );

  /// Whether the welcome pages were shown is a device preference, not business data.
  @override
  Future<bool> onboardingSeen() async =>
      (await SharedPreferences.getInstance()).getBool(_onboardingKey) ?? false;

  @override
  Future<void> markOnboardingSeen() async =>
      (await SharedPreferences.getInstance()).setBool(_onboardingKey, true);
}
