# Sianetak app (Flutter + Supabase)

Flutter app for Android and iOS. Accounts, requests, technicians, notifications and photos live
in **Supabase** (Auth, Postgres with row-level security, Realtime, Storage, one Edge Function) and
are shared live between customers, technicians and administrators. An internet connection is
required; without one the app says so and nothing is pretended to be saved.

Backend, schema, security and dashboard steps: [`../docs/SUPABASE_BACKEND.md`](../docs/SUPABASE_BACKEND.md).

## Run

```bash
flutter pub get
flutter run
flutter build apk --release
```

The project URL and the **publishable** key of the Sianetak Supabase project are built in
(`lib/supabase/supabase_config.dart`). To point at another project:

```bash
flutter run --dart-define=SUPABASE_URL=https://<ref>.supabase.co \
            --dart-define=SUPABASE_PUBLISHABLE_KEY=sb_publishable_...
```

Never put the service-role / secret key in the app.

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
  supabase/   supabase_app (wiring), api_client (RPC `api`), realtime_sync (Realtime listeners),
              supabase_config (build-time settings)
  core/       theme, shared widgets (loading/empty/error), device services
  features/   auth, catalog, requests, jobs, technician, admin, notifications, shell
              each: data/ (Supabase repositories behind abstract interfaces), domain/, presentation/
  l10n/       app_ar.arb (template) and app_en.arb
```

Presentation never talks to Supabase directly: screens use repository interfaces from `AppScope`;
`Supabase*Repository` implementations call the server, and `RealtimeSync` is the "something
changed" signal that makes open screens reload.

## Tests

```bash
flutter analyze && flutter test
```

Widget and unit tests run against in-memory fakes of the repository interfaces.
`test/unit/server_contract_test.dart` parses real responses of the database `api` function
(`test/fixtures/api`, recorded by `../supabase/tests/record_fixtures.py`) with the app's models.
Server behaviour, permissions and the accept race are tested in `../supabase/tests/api_test.py`
against plain Postgres.

## Language and layout

Arabic is the default locale and the UI mirrors to RTL; English is one tap away. Cairo is bundled
(SIL OFL). New strings go in both ARB files, then `flutter gen-l10n`.
