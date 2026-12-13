# Sianetak backend on Supabase

Project: **Sientak** (ref `bdamcmnwgvzwpbrjxxot`, region eu-west-1). The migrations in
`supabase/migrations` are already applied to it.

## Design

The database is the server. The app never writes tables directly.

* **One entry point.** `public.api(op text, args jsonb)` is a `SECURITY DEFINER` function the app
  calls with `supabase.rpc('api', params: {op, args})`. It identifies the caller from the JWT
  (`auth.uid()`), checks role and account state, and runs the operation from the `private`
  schema. Anonymous callers may only use `hasAdmin` and `phoneAvailable`.
* **Errors** are raised with `errcode P0001`, `message` = error code (e.g. `OFFER_TAKEN`),
  `hint` = HTTP-like status, `detail` = JSON details. The app maps them in
  `mobile/lib/supabase/api_client.dart`.
* **Row-level security** is on for every table. There are only `select` policies (what each role
  may read, used by Realtime and direct reads); `insert/update/delete` are revoked from `anon` and
  `authenticated`.
* **State machines** for requests, offers and technician applications are enforced by triggers,
  so even a buggy operation cannot make an illegal transition.
* **Exactly one technician wins.** `respondToOffer` locks the request row (`FOR UPDATE`) and a
  unique partial index (`offers_one_winner`) allows only one accepted offer per request. Losers
  get `OFFER_TAKEN`. Tested with 8 concurrent accepts.
* **Offers** go to every verified, available technician in the request's area and category, and
  expire after 15 minutes. A `pg_cron` job (`sianetak-sweep-offers`, every minute) expires them
  and marks requests with no taker as unmatched, so an admin can assign them.
* **Realtime** publication covers profiles, technician_applications, requests, offers, messages
  and notifications; RLS decides who receives which change.
* **Storage**: private bucket `media`, path `<user id>/<uuid>`, 10 MB, JPEG/PNG/PDF. Files are
  registered with `registerMedia`; who may read them follows the request or application they
  belong to.
* **Accounts**: sign-up creates a `profiles` row by trigger (customer or technician only).
  Admins are created by the Edge Function `admin-accounts` (service role, server side only):
  * `setup` creates the first admin when none exists and the caller knows `ADMIN_SETUP_CODE`;
  * `create` lets an existing admin add another admin.
  Disabling a user bans the auth user and ends their sessions.

## Files

| Path | What |
|------|------|
| `supabase/migrations/…_schema.sql` | tables, helpers, transition triggers, new-user trigger |
| `supabase/migrations/…_rls_realtime.sql` | RLS policies, revokes, Realtime publication |
| `supabase/migrations/…_api.sql` | all operations and `public.api` |
| `supabase/migrations/…_catalog_seed.sql` | starting areas, categories and services (admin op `seedCatalog`) |
| `supabase/migrations/…_storage_cron.sql` | `media` bucket, storage policies, cron job |
| `supabase/migrations/…_select_grants.sql` | `select` grants needed by RLS reads |
| `supabase/functions/admin-accounts` | admin setup and creation (Deno) |
| `supabase/tests/api_test.py` | server tests on plain Postgres 16 (CI job `supabase`) |
| `supabase/tests/record_fixtures.py` | records real `api` responses for the app's contract test |

Run the server tests locally:

```bash
pip install psycopg2-binary
PGHOST=localhost PGUSER=postgres PGPASSWORD=postgres python supabase/tests/api_test.py
```

## Manual steps in the Supabase dashboard

1. **Edge Functions → Secrets**: add `ADMIN_SETUP_CODE` (any secret phrase). Then open the app,
   choose "set up first admin" on the sign-in screen and enter it. After that only admins can add
   admins.
2. **Authentication → Sign In / Providers → Email**: "Confirm email" is on. The built-in mailer
   sends only a few emails per hour, so for a class demo either turn confirmation off or set up
   custom SMTP (Authentication → Emails → SMTP).
3. **Authentication → URL Configuration**: set the Site URL / redirect URLs if you want the
   password-reset link to open a page you control.
4. The starting catalog (6 areas, 6 categories, 11 services) is already loaded. If you ever empty
   it, an admin can reload it from the admin catalog screen.

## Known limits

* No push notifications (in-app notifications update live while the app is open).
* No SMS; the phone number is a profile field, checked for uniqueness only.
