import 'package:flutter/material.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'core/device/image_picker_service.dart';
import 'core/device/location_service.dart';
import 'firebase/firebase_app.dart';
import 'supabase/supabase_app.dart';
import 'supabase/supabase_config.dart';

/// Which cloud backend this build uses: `firebase` (default) or `supabase`, chosen with
/// `--dart-define=BACKEND=supabase`. Both keep every account and record online, shared live
/// between customers, technicians and administrators, behind the same repository interfaces.
const backend = String.fromEnvironment('BACKEND', defaultValue: 'firebase');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeDateFormatting();
  final picker = DeviceImagePicker();
  final location = DeviceLocationService();
  if (backend == 'supabase') {
    if (!SupabaseConfig.isConfigured) {
      runApp(
        const _MissingConfigApp(
          'Supabase is not configured for this build.\n\n'
          'Build with --dart-define=SUPABASE_URL=... and\n'
          '--dart-define=SUPABASE_PUBLISHABLE_KEY=...\n'
          '(see mobile/README.md).',
        ),
      );
      return;
    }
    final app = await SupabaseApp.start(
      imagePicker: picker,
      location: location,
    );
    runApp(app.build());
    return;
  }
  try {
    final app = await FirebaseApp.start(
      imagePicker: picker,
      location: location,
    );
    runApp(app.build());
  } on UnsupportedError {
    // `DefaultFirebaseOptions` refuses to run without a configured Firebase project.
    runApp(
      const _MissingConfigApp(
        'Firebase is not configured for this build.\n\n'
        'Run: flutterfire configure --project=sientak\n'
        'or build with --dart-define-from-file=firebase_config.json\n'
        '(see mobile/README.md).\n\n'
        'Or build the Supabase version: --dart-define=BACKEND=supabase',
      ),
    );
  }
}

/// Shown only by a build made without the backend's settings; says exactly what to do.
class _MissingConfigApp extends StatelessWidget {
  const _MissingConfigApp(this.message);

  final String message;

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    home: Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Center(child: Text(message, textAlign: TextAlign.center)),
        ),
      ),
    ),
  );
}
