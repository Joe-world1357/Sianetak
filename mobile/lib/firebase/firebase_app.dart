import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../app.dart';
import '../core/device/image_picker_service.dart';
import '../core/device/location_service.dart';
import '../core/device/map_launcher.dart';
import '../core/locale/locale_controller.dart';
import '../features/admin/data/admin_repository.dart';
import '../features/auth/application/auth_controller.dart';
import '../features/auth/data/auth_repository.dart';
import '../features/catalog/data/catalog_repository.dart';
import '../features/jobs/data/jobs_repository.dart';
import '../features/media/data/media_repository.dart';
import '../features/notifications/data/notifications_repository.dart';
import '../features/requests/data/requests_repository.dart';
import '../features/technician/data/technician_repository.dart';
import 'api_client.dart';
import 'firebase_config.dart';
import 'push_service.dart';
import 'realtime_sync.dart';

/// Wires the app to Firebase: Authentication, Cloud Firestore (live), Cloud Storage, Cloud
/// Functions (all writes) and Cloud Messaging. Firebase is the single source of truth; nothing
/// but the language and "welcome pages seen" is kept on the device.
class FirebaseApp {
  FirebaseApp._({
    required this.auth,
    required this.locale,
    required this.api,
    required this.sync,
    required this.firestore,
    required this.storage,
    required this.imagePicker,
    required this.location,
    required this.maps,
    required FirebaseAuth firebaseAuth,
    // ignore: prefer_initializing_formals
  }) : _firebaseAuth = firebaseAuth;

  final AuthController auth;
  final LocaleController locale;
  final ApiClient api;
  final RealtimeSync sync;
  final FirebaseFirestore firestore;
  final FirebaseStorage storage;
  final ImagePickerService imagePicker;
  final LocationService location;
  final MapLauncher maps;
  final FirebaseAuth _firebaseAuth;
  PushService? _push;
  StreamSubscription<User?>? _authSub;

  /// Initialises Firebase and restores the signed-in session (if any).
  static Future<FirebaseApp> start({
    required ImagePickerService imagePicker,
    required LocationService location,
    MapLauncher maps = const DeviceMapLauncher(),
    Locale initialLocale = LocaleController.arabic,
  }) async {
    await Firebase.initializeApp(options: FirebaseConfig.options);
    final firebaseAuth = FirebaseAuth.instance;
    final firestore = FirebaseFirestore.instance;
    final storage = FirebaseStorage.instance;
    final functions = FirebaseFunctions.instanceFor(
      region: FirebaseConfig.functionsRegion,
    );
    if (FirebaseConfig.useEmulator) {
      final host = FirebaseConfig.emulatorHost;
      await firebaseAuth.useAuthEmulator(host, 9099);
      firestore.useFirestoreEmulator(host, 8080);
      await storage.useStorageEmulator(host, 9199);
      functions.useFunctionsEmulator(host, 5001);
    }
    final api = ApiClient(functions);
    final auth = AuthController(
      repository: FirebaseAuthRepository(firebaseAuth, api, firestore),
    );
    final locale = LocaleController(initial: initialLocale);
    final sync = RealtimeSync(firestore, auth);
    final app = FirebaseApp._(
      auth: auth,
      locale: locale,
      api: api,
      sync: sync,
      firestore: firestore,
      storage: storage,
      imagePicker: imagePicker,
      location: location,
      maps: maps,
      firebaseAuth: firebaseAuth,
    );
    // The server may end a session (account disabled, password changed elsewhere).
    app._authSub = firebaseAuth.authStateChanges().listen((user) {
      if (user == null) auth.sessionEnded();
    });
    // A technician's approval or a role switch shows up without a restart.
    sync.onProfileChanged = auth.refresh;
    if (!kIsWeb) {
      app._push = PushService(FirebaseMessaging.instance, api, auth, locale);
    }
    await auth.restore();
    return app;
  }

  Widget build() => SianetakApp(
    catalog: FirebaseCatalogRepository(api),
    auth: auth,
    locale: locale,
    requests: FirebaseRequestsRepository(api),
    media: FirebaseMediaRepository(
      api,
      storage,
      firestore,
      () => _firebaseAuth.currentUser?.uid,
    ),
    technician: FirebaseTechnicianRepository(api),
    admin: FirebaseAdminRepository(api),
    imagePicker: imagePicker,
    location: location,
    maps: maps,
    jobs: FirebaseJobsRepository(api),
    notifications: FirebaseNotificationsRepository(api, () => sync.unreadCount),
    changes: sync,
  );

  void dispose() {
    _authSub?.cancel();
    _push?.dispose();
    sync.dispose();
  }
}
