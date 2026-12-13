import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

/// Where the app finds its Firebase project.
///
/// The Firebase project (number 902348938500, ID `sientak`) is public configuration, not a
/// secret: the Android/iOS app IDs and API keys only identify the app. They are supplied at
/// build time so no key lives in the source tree:
///
///     flutter run --dart-define-from-file=firebase_config.json
///
/// (`firebase_config.example.json` lists the keys; `flutterfire configure` or the Firebase
/// console shows the values.) Security comes from Firestore/Storage rules and the server-side
/// functions, never from hiding these values.
///
/// For the local emulator suite pass `--dart-define=FIREBASE_EMULATOR_HOST=10.0.2.2` (Android
/// emulator) or `localhost`.
abstract final class FirebaseConfig {
  static const projectId = String.fromEnvironment(
    'FIREBASE_PROJECT_ID',
    defaultValue: 'sientak',
  );
  static const messagingSenderId = String.fromEnvironment(
    'FIREBASE_MESSAGING_SENDER_ID',
    defaultValue: '902348938500',
  );
  static const apiKey = String.fromEnvironment('FIREBASE_API_KEY');
  static const androidAppId = String.fromEnvironment('FIREBASE_ANDROID_APP_ID');
  static const iosAppId = String.fromEnvironment('FIREBASE_IOS_APP_ID');
  static const webAppId = String.fromEnvironment('FIREBASE_WEB_APP_ID');
  static const storageBucket = String.fromEnvironment(
    'FIREBASE_STORAGE_BUCKET',
    defaultValue: 'sientak.firebasestorage.app',
  );
  static const emulatorHost = String.fromEnvironment('FIREBASE_EMULATOR_HOST');
  static const functionsRegion = 'europe-west1';

  static bool get useEmulator => emulatorHost.isNotEmpty;

  /// True when the build has what it needs to talk to Firebase.
  static bool get isConfigured =>
      useEmulator || (apiKey.isNotEmpty && _appId.isNotEmpty);

  static String get _appId {
    if (kIsWeb) return webAppId;
    return switch (defaultTargetPlatform) {
      TargetPlatform.iOS || TargetPlatform.macOS => iosAppId,
      _ => androidAppId,
    };
  }

  static FirebaseOptions get options => FirebaseOptions(
    apiKey: apiKey.isEmpty ? 'emulator-key' : apiKey,
    appId: _appId.isEmpty ? '1:$messagingSenderId:android:emulator' : _appId,
    messagingSenderId: messagingSenderId,
    projectId: projectId,
    storageBucket: storageBucket,
  );
}
