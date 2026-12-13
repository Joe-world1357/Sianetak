import 'package:flutter/material.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'core/device/image_picker_service.dart';
import 'core/device/location_service.dart';
import 'supabase/supabase_app.dart';
import 'supabase/supabase_config.dart';

/// Cloud app: every account and record lives in Supabase and is shared live between customers,
/// technicians and administrators. Needs an internet connection.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeDateFormatting();
  if (!SupabaseConfig.isConfigured) {
    runApp(const _MissingConfigApp());
    return;
  }
  final app = await SupabaseApp.start(
    imagePicker: DeviceImagePicker(),
    location: DeviceLocationService(),
  );
  runApp(app.build());
}

/// Shown only by a build made with an empty Supabase URL or key; says exactly what to do.
class _MissingConfigApp extends StatelessWidget {
  const _MissingConfigApp();

  @override
  Widget build(BuildContext context) => const MaterialApp(
    debugShowCheckedModeBanner: false,
    home: Scaffold(
      body: SafeArea(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Center(
            child: Text(
              'Supabase is not configured for this build.\n\n'
              'Build with --dart-define=SUPABASE_URL=... and\n'
              '--dart-define=SUPABASE_PUBLISHABLE_KEY=...\n'
              '(see mobile/README.md).',
              textAlign: TextAlign.center,
            ),
          ),
        ),
      ),
    ),
  );
}
