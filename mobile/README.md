# Sianetak app (Flutter + Firebase)

Flutter app for Android and iOS. Accounts, requests, technicians, notifications and photos live
in **Firebase** (Authentication, Cloud Firestore, Storage, Cloud Functions, Cloud Messaging) and
are shared live between customers, technicians and administrators. An internet connection is
required; without one the app says so and nothing is pretended to be saved.

Backend, schema, security rules and Console steps: [`../docs/FIREBASE_BACKEND.md`](../docs/FIREBASE_BACKEND.md).

## Run

```bash
cp firebase_config.example.json firebase_config.json   # fill in the Firebase app IDs and API key
flutter pub get
flutter run --dart-define-from-file=firebase_config.json
flutter build apk --release --dart-define-from-file=firebase_config.json
```

Against the local emulators instead (`firebase emulators:start` in `../firebase`):
`flutter run --dart-define=FIREBASE_EMULATOR_HOST=10.0.2.2`.

A build without the Firebase settings starts a screen that says what to add.

## Roles

| Role | What it can do |
|------|----------------|
| Customer | Browse services, request with photos/location/time, follow live status, chat with the assigned technician, approve quotes, cancel, rate |
| Technician | Apply with documents, wait for admin verification, set availability, see matching requests live, accept (first one wins), move the job on the way → arrived → quote → completed, earnings |
| Admin | Verify/reject/suspend technicians, see all requests, assign unmatched requests, resolve problems, manage users (disable/enable) and the service catalog, add admins |

Sign-in is email + password with password recovery by email; the mobile number is a unique
profile field. Customer and technician accounts can switch role (Account tab).

## Layout

```
lib/
  firebase/   firebase_app (wiring), api_client (callable `api`), realtime_sync (listeners),
              push_service (FCM), firebase_config (build-time settings)
  core/       theme, shared widgets (loading/empty/error), device services
  features/   auth, catalog, requests, jobs, technician, admin, notifications, shell
              each: data/ (Firebase repositories behind abstract interfaces), domain/, presentation/
  l10n/       app_ar.arb (template) and app_en.arb
```

Presentation never talks to Firebase directly: screens use repository interfaces from `AppScope`;
`Firebase*Repository` implementations call the server, and `RealtimeSync` is the "something
changed" signal that makes open screens reload.

## Tests

```bash
flutter analyze && flutter test
```

Widget and unit tests run against in-memory fakes of the repository interfaces.
`test/unit/server_contract_test.dart` parses real recorded Cloud Functions responses
(`test/fixtures/api`) with the app's models. Server behaviour, concurrency and security rules are
tested in `../firebase/functions` against the Firebase emulators.

## Language and layout

Arabic is the default locale and the UI mirrors to RTL; English is one tap away. Cairo is bundled
(SIL OFL). New strings go in both ARB files, then `flutter gen-l10n`.
