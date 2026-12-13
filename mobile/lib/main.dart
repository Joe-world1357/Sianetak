import 'package:flutter/material.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'core/device/image_picker_service.dart';
import 'core/device/location_service.dart';
import 'firebase/firebase_app.dart';
import 'firebase/firebase_config.dart';

/// Cloud app: every account and record lives in Firebase and is shared live between customers,
/// technicians and administrators. Needs an internet connection.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeDateFormatting();
  if (!FirebaseConfig.isConfigured) {
    runApp(const _MissingConfigApp());
    return;
  }
  final app = await FirebaseApp.start(
    imagePicker: DeviceImagePicker(),
    location: DeviceLocationService(),
  );
  runApp(app.build());
}

/// Shown only by a build made without the Firebase settings; says exactly what to do.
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
              'Firebase is not configured for this build.\n\n'
              'Build with --dart-define-from-file=firebase_config.json\n'
              '(see mobile/README.md).',
              textAlign: TextAlign.center,
            ),
          ),
        ),
      ),
    ),
  );
}
