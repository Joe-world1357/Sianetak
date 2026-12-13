import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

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
import 'realtime_sync.dart';
import 'supabase_config.dart';

/// Wires the app to Supabase: Auth (email + password), Postgres through `public.api` (every
/// write and every business rule), Storage (photos and documents) and Realtime (live updates).
/// Supabase is the single source of truth; only the language and "welcome pages seen" are kept
/// on the device.
class SupabaseApp {
  SupabaseApp._({
    required this.client,
    required this.auth,
    required this.locale,
    required this.api,
    required this.sync,
    required this.imagePicker,
    required this.location,
    required this.maps,
  });

  final SupabaseClient client;
  final AuthController auth;
  final LocaleController locale;
  final ApiClient api;
  final RealtimeSync sync;
  final ImagePickerService imagePicker;
  final LocationService location;
  final MapLauncher maps;
  StreamSubscription<AuthState>? _authSub;

  /// Connects to Supabase and restores the signed-in session (if any).
  static Future<SupabaseApp> start({
    required ImagePickerService imagePicker,
    required LocationService location,
    MapLauncher maps = const DeviceMapLauncher(),
    Locale initialLocale = LocaleController.arabic,
  }) async {
    await Supabase.initialize(
      url: SupabaseConfig.url,
      publishableKey: SupabaseConfig.publishableKey,
    );
    final client = Supabase.instance.client;
    final api = ApiClient(client);
    final auth = AuthController(
      repository: SupabaseAuthRepository(client, api),
    );
    final app = SupabaseApp._(
      client: client,
      auth: auth,
      locale: LocaleController(initial: initialLocale),
      api: api,
      sync: RealtimeSync(client, auth),
      imagePicker: imagePicker,
      location: location,
      maps: maps,
    );
    // The server may end a session (account disabled, password changed elsewhere).
    app._authSub = client.auth.onAuthStateChange.listen((state) {
      if (state.event == AuthChangeEvent.signedOut) auth.sessionEnded();
    }, onError: (_) {});
    // A technician's approval or a role switch shows up without a restart.
    app.sync.onProfileChanged = auth.refresh;
    await auth.restore();
    return app;
  }

  Widget build() => SianetakApp(
    catalog: SupabaseCatalogRepository(api),
    auth: auth,
    locale: locale,
    requests: SupabaseRequestsRepository(api),
    media: SupabaseMediaRepository(api, client),
    technician: SupabaseTechnicianRepository(api),
    admin: SupabaseAdminRepository(api),
    imagePicker: imagePicker,
    location: location,
    maps: maps,
    jobs: SupabaseJobsRepository(api),
    notifications: SupabaseNotificationsRepository(
      api,
      () => sync.unreadCount,
      onRead: sync.refreshUnread,
    ),
    changes: sync,
  );

  void dispose() {
    _authSub?.cancel();
    sync.dispose();
  }
}
