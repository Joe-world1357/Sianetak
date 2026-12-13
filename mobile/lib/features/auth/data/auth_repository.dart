import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart' as fb;
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/network/api_exception.dart';
import '../../../firebase/api_client.dart';
import '../domain/auth_models.dart';

/// Accounts live in Firebase Authentication (email + password); the profile, role and
/// verification state live in Cloud Firestore and are only ever changed by the server.
abstract class AuthRepository {
  /// The account still signed in from the last launch (Firebase keeps the session across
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

class FirebaseAuthRepository implements AuthRepository {
  FirebaseAuthRepository(this._auth, this._api, this._db);

  final fb.FirebaseAuth _auth;
  final ApiClient _api;
  final FirebaseFirestore _db;

  static const _onboardingKey = 'onboardingSeen';

  AppUser _user(Map<String, dynamic> json) => AppUser.fromJson(json);

  @override
  Future<AppUser?> currentUser({bool renew = false}) async {
    if (_auth.currentUser == null) return null;
    try {
      return _user(await _api.map('me'));
    } on ApiException catch (e) {
      if (e.code == 'UNAUTHENTICATED' || e.code == 'ACCOUNT_DISABLED') {
        // No profile (sign-up was interrupted) or the account was disabled: sign out.
        await _auth.signOut();
        return null;
      }
      rethrow;
    }
  }

  Future<T> _guard<T>(Future<T> Function() body) async {
    try {
      return await body();
    } on fb.FirebaseAuthException catch (e) {
      throw _authError(e);
    }
  }

  ApiException _authError(fb.FirebaseAuthException e) => switch (e.code) {
    'user-not-found' ||
    'wrong-password' ||
    'invalid-credential' ||
    'invalid-email' => const ApiException(
      code: 'INVALID_CREDENTIALS',
      statusCode: 401,
    ),
    'user-disabled' => const ApiException(
      code: 'ACCOUNT_DISABLED',
      statusCode: 403,
    ),
    'email-already-in-use' => const ApiException(
      code: 'EMAIL_TAKEN',
      statusCode: 409,
    ),
    'weak-password' => const ApiException(
      code: 'WEAK_PASSWORD',
      statusCode: 422,
    ),
    'too-many-requests' => const ApiException(
      code: 'TOO_MANY_ATTEMPTS',
      statusCode: 429,
    ),
    'network-request-failed' => const ApiException(code: ApiException.network),
    'requires-recent-login' => const ApiException(
      code: 'UNAUTHENTICATED',
      statusCode: 401,
    ),
    _ => const ApiException(code: 'INTERNAL', statusCode: 500),
  };

  /// Creates the Firebase account, then the server-side profile. If the profile is refused
  /// (for example the phone number is taken) the half-made account is removed again.
  Future<AppUser> _createAccount(
    String email,
    String password,
    Future<Map<String, dynamic>> Function() makeProfile,
  ) => _guard(() async {
    final cred = await _auth.createUserWithEmailAndPassword(
      email: email.trim(),
      password: password,
    );
    try {
      return _user(await makeProfile());
    } catch (_) {
      await cred.user?.delete().catchError((_) {});
      await _auth.signOut();
      rethrow;
    }
  });

  @override
  Future<AppUser> register({
    required String name,
    required String phone,
    required String email,
    required String password,
    required AccountType type,
  }) => _createAccount(
    email,
    password,
    () =>
        _api.map('register', {'name': name, 'phone': phone, 'role': type.name}),
  );

  @override
  Future<AppUser> signIn({required String email, required String password}) =>
      _guard(() async {
        await _auth.signInWithEmailAndPassword(
          email: email.trim(),
          password: password,
        );
        try {
          return _user(await _api.map('me'));
        } catch (_) {
          await _auth.signOut();
          rethrow;
        }
      });

  @override
  Future<void> signOut() => _auth.signOut();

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
    final user = _auth.currentUser;
    final email = user?.email;
    if (user == null || email == null) {
      throw const ApiException(code: 'UNAUTHENTICATED', statusCode: 401);
    }
    try {
      await user.reauthenticateWithCredential(
        fb.EmailAuthProvider.credential(email: email, password: current),
      );
    } on fb.FirebaseAuthException catch (e) {
      if (e.code == 'wrong-password' || e.code == 'invalid-credential') {
        throw const ApiException(code: 'WRONG_PASSWORD', statusCode: 422);
      }
      rethrow;
    }
    await user.updatePassword(next);
  });

  @override
  Future<void> sendPasswordReset(String email) async {
    try {
      await _auth.sendPasswordResetEmail(email: email.trim());
    } on fb.FirebaseAuthException catch (e) {
      // Same answer whether or not the address has an account.
      if (e.code == 'user-not-found' || e.code == 'invalid-email') return;
      throw _authError(e);
    }
  }

  @override
  Future<bool> hasAdmin() async {
    try {
      final snap = await _db.doc('meta/app').get();
      return snap.data()?['hasAdmin'] == true;
    } catch (_) {
      return true; // offline or not yet set up: don't offer first-run setup
    }
  }

  @override
  Future<AppUser> setupAdmin({
    required String name,
    required String phone,
    required String email,
    required String password,
    required String code,
  }) => _createAccount(
    email,
    password,
    () => _api.map('setupAdmin', {'name': name, 'phone': phone, 'code': code}),
  );

  @override
  Future<AppUser> createAdmin({
    required String name,
    required String phone,
    required String email,
    required String password,
  }) async => _user(
    await _api.map('createAdmin', {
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
