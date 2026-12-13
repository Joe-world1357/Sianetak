# Sianetak app (Flutter + Firebase or Supabase)

Flutter app for Android and iOS. Accounts, requests, technicians, notifications and photos live
in **Firebase** (Authentication and Cloud Firestore, free Spark plan) and
are shared live between customers, technicians and administrators. An internet connection is
required; without one the app says so and nothing is pretended to be saved.

Backend, schema, security rules and Console steps: [`../docs/FIREBASE_BACKEND.md`](../docs/FIREBASE_BACKEND.md).

The same app can instead be built against **Supabase** (Postgres with row-level security,
Realtime, Storage) with `--dart-define=BACKEND=supabase`; see
[`../docs/SUPABASE_BACKEND.md`](../docs/SUPABASE_BACKEND.md). Screens are identical: only the
repositories behind them change.

## Run

```bash
flutterfire configure --project=sientak   # once: writes lib/firebase_options.dart
flutter pub get
flutter run
# or, without the CLI: cp firebase_config.example.json firebase_config.json, fill it in, and add
#   --dart-define-from-file=firebase_config.json to run/build
flutter build apk --release
```

Against the local emulators instead (`firebase emulators:start` in `../firebase`):
`flutter run --dart-define=FIREBASE_EMULATOR_HOST=10.0.2.2`.

A build without the Firebase settings starts a screen that says what to add.

### Supabase build

```bash
flutter run --dart-define=BACKEND=supabase
flutter build apk --release --dart-define=BACKEND=supabase
```

The Sianetak Supabase project URL and its **publishable** key are built in
(`lib/supabase/supabase_config.dart`); override them with `--dart-define=SUPABASE_URL=...` and
`--dart-define=SUPABASE_PUBLISHABLE_KEY=...`. Never put the secret / service-role key in the app.

## Roles

| Role | What it can do |
|------|----------------|
| Customer | Browse services, request with photos/location/time, follow live status, chat with the assigned technician, approve quotes, cancel, rate |
| Technician | Apply with documents, wait for admin verification, set availability, see matching requests live, accept (first one wins), move the job on the way → arrived → quote → completed, earnings |
| Admin | Verify/reject/suspend technicians, see all requests, assign unmatched requests, resolve problems, manage users (disable/enable) and the service catalog, promote admins by email |

Sign-in is email + password with password recovery by email; the mobile number is a unique
profile field. Customer and technician accounts can switch role (Account tab).

## Layout

```
lib/
  firebase/   firebase_app (wiring), cloud/ (Firestore operations: transactions, views),
              realtime_sync (listeners), firebase_config (build-time settings)
  supabase/   supabase_app (wiring), api_client (RPC `api`), realtime_sync (Realtime listeners),
              repositories/ (Supabase*Repository), supabase_config (build-time settings)
  core/       theme, shared widgets (loading/empty/error), device services
  features/   auth, catalog, requests, jobs, technician, admin, notifications, shell
              each: data/ (Firebase repositories behind abstract interfaces), domain/, presentation/
  l10n/       app_ar.arb (template) and app_en.arb
```

Presentation never talks to Firebase directly: screens use repository interfaces from `AppScope`;
`Firebase*Repository` implementations call `cloud/` (Firestore, guarded by the security rules), and `RealtimeSync` is the "something
changed" signal that makes open screens reload.

## Tests

```bash
flutter analyze && flutter test
```

Widget and unit tests run against in-memory fakes of the repository interfaces. The rules and
the real Firestore code are tested against the emulators (`test/emulator`, `../firebase/tests`);
see `../docs/FIREBASE_BACKEND.md`. For Supabase, `test/unit/server_contract_test.dart` parses
real responses of the database `api` function (`test/fixtures/api`), and the server itself,
including the accept race, is tested by `../supabase/tests/api_test.py` (CI job `supabase`).

## Language and layout

Arabic is the default locale and the UI mirrors to RTL; English is one tap away. Cairo is bundled
(SIL OFL). New strings go in both ARB files, then `flutter gen-l10n`.
