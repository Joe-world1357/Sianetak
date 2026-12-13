import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;

import 'firebase/firebase_config.dart';

/// Firebase options for this build.
///
/// Running `flutterfire configure --project=sientak` replaces this file with the generated
/// one (same class name), and the app then uses that. Until then the options come from the
/// build's `--dart-define-from-file=firebase_config.json`, and a build with neither fails with
/// a clear "not configured" screen instead of connecting to the wrong place.
class DefaultFirebaseOptions {
  static FirebaseOptions get currentPlatform {
    if (!FirebaseConfig.isConfigured) {
      throw UnsupportedError(
        'Firebase is not configured. Run `flutterfire configure --project=sientak`, or '
        'build with --dart-define-from-file=firebase_config.json.',
      );
    }
    return FirebaseConfig.options;
  }
}
