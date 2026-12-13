import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';

import '../core/locale/locale_controller.dart';
import '../features/auth/application/auth_controller.dart';
import 'api_client.dart';

/// Firebase Cloud Messaging: registers this device's token with the signed-in account so the
/// server can push "new request", "technician assigned", status and cancellation notices.
/// (The same notices are always stored in Firestore and shown live in the Notifications tab.)
class PushService {
  PushService(this._messaging, this._api, this._auth, this._locale) {
    _auth.addListener(_onAuth);
    _locale.addListener(_register);
    // The registration-token APIs are what the Admin SDK's multicast send targets.
    // ignore: deprecated_member_use
    _tokenSub = _messaging.onTokenRefresh.listen((t) {
      _token = t;
      _register();
    }, onError: (_) {});
    _onAuth();
  }

  final FirebaseMessaging _messaging;
  final ApiClient _api;
  final AuthController _auth;
  final LocaleController _locale;
  StreamSubscription<String>? _tokenSub;
  String? _token;
  String? _registeredFor;

  Future<void> _onAuth() async {
    final user = _auth.user;
    if (user == null) {
      final old = _registeredFor;
      _registeredFor = null;
      // Best effort: the account is already signed out, so the server may refuse; the token is
      // also pruned server-side when FCM reports it dead.
      if (old != null && _token != null) {
        _api.call('unregisterDevice', {'token': _token}).catchError((_) {});
      }
      return;
    }
    if (_registeredFor == user.id) return;
    try {
      await _messaging.requestPermission();
      // ignore: deprecated_member_use
      _token ??= await _messaging.getToken();
    } catch (e) {
      debugPrint('Push unavailable: $e');
      return;
    }
    await _register();
  }

  Future<void> _register() async {
    final user = _auth.user;
    final token = _token;
    if (user == null || token == null) return;
    try {
      await _api.call('registerDevice', {
        'token': token,
        'locale': _locale.locale.languageCode,
      });
      _registeredFor = user.id;
    } catch (_) {
      // Retried on the next sign-in or token refresh.
    }
  }

  void dispose() {
    _auth.removeListener(_onAuth);
    _locale.removeListener(_register);
    _tokenSub?.cancel();
  }
}
