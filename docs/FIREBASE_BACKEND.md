# Sianetak on Firebase (free Spark plan)

Firebase project number `902348938500`, project ID `sientak`. Accounts, requests, technicians,
notifications and photos live in Firebase and are shared live by customers, technicians and
administrators. **Everything here works on the free Spark plan: no Cloud Functions, no Cloud
Storage, no billing account.**

## Architecture

```
Flutter app ──sign-in──▶ Firebase Authentication (email + password)
     │
     ├──reads: live listeners + server reads──▶ Cloud Firestore ◀── security rules = the server
     └──writes: transactions / batches ────────▶                     (who, which fields, which
                                                                      status changes, atomicity)
```

- **The security rules are the server.** With no server code, `firebase/firestore.rules` decides
  every write: who may write, which fields may change, which status transitions are legal, and
  that the timeline grows by exactly one entry. A modified app can do nothing the rules refuse.
  The app code (`mobile/lib/firebase/cloud/`) only has to be convenient, not trusted.
- **Real time.** `lib/firebase/realtime_sync.dart` attaches Firestore listeners for the signed-in
  role; any change reloads the open screens. Technicians listen to open requests, so a request
  appears for all eligible technicians at once and disappears when one wins.
- **No fake success.** Firestore's offline cache is disabled and reads use the server, so with no
  connection every action fails with "can't reach the service" instead of appearing to work.
- **Local storage** holds only the language and "welcome pages seen".

## Atomic acceptance (exactly one technician wins)

Accepting is a Firestore **transaction**: read the request, require `status == submitted` and
`technicianId == null`, then write the assignment. If several technicians accept together,
Firestore commits one and re-runs the others, which now see the request taken (`OFFER_TAKEN`).
The rules repeat the check against the stored document (`resource.data.technicianId == null`,
inside the 15-minute window, approved and available technician), so even a modified client cannot
overwrite an assignment. Tested: 8 simultaneous raw transactions in the rules suite, and 3
technicians through the real app code in the end-to-end test.

## Roles, lifecycle and permissions

Roles: `customer`, `technician` (needs admin approval), `admin`. Customer and technician accounts
can switch (`users.actingAs`). Nobody can give themselves a role: sign-up creates only customer or
technician; the **first admin is set in the Firebase Console** and admins promote others by email.

Status flow (stored in `service_requests.status`, with a `timeline` array):

```
submitted → assigned → en_route → arrived → quoted ⇄ quote_rejected
                                              ↓ (customer approves)
                                         in_progress → completed
cancel allowed until work starts (submitted … quote_rejected)
```

| Step | Who (enforced by the rules) |
|------|-----------------------------|
| submitted | the customer (own request, one idempotent create, id = idempotency key) |
| assigned | an approved, available technician accepting (transaction), or an admin assigning |
| en_route, arrived, quoted, completed | the assigned technician only; completion needs an approved quote and writes payment + 10% commission |
| in_progress / quote_rejected | the customer, on a quoted request |
| cancelled | the customer, or an admin |
| rating, problem report | the customer on a completed request (once); admin resolves problems |

`unmatched` is derived: a `submitted` request nobody took within 15 minutes is shown as
unmatched and waits for the admin to assign it (there is no scheduler on the free plan).

## Firestore schema

| Collection | Notes |
|------------|-------|
| `users/{uid}` | name, phone, email, role, locale, actingAs, disabled. Own read; admin reads all |
| `phones/{digits}` | `{uid}`; created with the user in one batch, makes phone numbers unique |
| `service_categories`, `services`, `areas` | catalog; signed-in read, admin write |
| `service_requests/{id}` | request, status, timeline, quote, payment, rating, problem, `customerName`, `technicianName/Phone` snapshots |
| `service_requests/{id}/private/location` | exact address + customer phone; customer, assigned technician, admin only |
| `service_requests/{id}/messages/{m}` | chat between the two parties |
| `technician_applications/{uid}` | status `pending_review → approved/rejected → suspended`, history, `available` |
| `notifications/{id}` | in-app notices, written by the person whose action caused them |
| `reviews/{requestId}` | star rating used for technician averages |
| `addresses/{id}` | a customer's saved addresses |
| `users/{uid}/dismissed/{requestId}` | requests a technician declined |
| `media/{id}` | photo/document bytes (≤ 800 KB, compressed by the app) |

Indexes (`firebase/firestore.indexes.json`) are deployed with the rules.

## Security summary

Default deny. Disabled accounts are refused everywhere. Clients cannot change roles, assignments,
technician status or anyone else's data. The exact address is invisible to technicians until they
win the job. Photos are readable by the owner, admins, the assigned technician and (while the
request is open) approved technicians. No secrets are in the app: the Firebase config values only
identify the project; security comes from the rules.

## One-time setup (Firebase Console, project `sientak`)

1. **Authentication → Sign-in method → Email/Password → enable.**
2. **Firestore Database → Create database** (production mode, a region near Egypt such as
   `eur3` or `europe-west1`).
3. **Project settings → Your apps**: add an **Android** app `eg.sianetak.sianetak_customer` and an
   **iOS** app `eg.sianetak.sianetakCustomer` (the Flutter project covers both).
4. On your computer, in `mobile/`: `dart pub global activate flutterfire_cli`, then
   `flutterfire configure --project=sientak` (writes `lib/firebase_options.dart`; the app uses it).
   Alternative without the CLI: fill `firebase_config.json` and build with
   `--dart-define-from-file=firebase_config.json`; for CI add it as the secret `FIREBASE_CONFIG_JSON`.
5. Deploy rules and indexes: `cd firebase && firebase login && firebase deploy --only firestore`.
6. **Create the first admin**: sign up in the app (as customer), then in the Console open
   Firestore → `users` → that user's document and change `role` to `admin`. Admins can then make
   other registered accounts admins from Account → Add an administrator.
7. Sign in as admin → Manage → Services → **Load the starting catalog**.
8. Password-reset emails use Firebase's default template; edit it under Authentication → Templates.

iOS needs only the iOS app registration above (no push, so no APNs key).

## Tests

```bash
cd firebase/tests && npm ci && npm test            # 41 Firestore rules tests (emulator)
cd mobile && flutter analyze && flutter test       # 89 unit/widget tests
# the app's real Firestore code against Auth + Firestore emulators, in headless Chrome:
cd firebase && firebase emulators:exec --config firebase.test.json --only firestore,auth \
  --project demo-sianetak "cd ../mobile && flutter test --platform chrome test/emulator"
```

## Known limits (honest list)

- **No push notifications.** FCM needs a server, which the free plan does not provide. Notices
  appear live inside the app while it is open (and in the Notifications screen); a closed app does
  not get a system alert.
- **No scheduled jobs.** Offer expiry is enforced by the rules and shown as "unmatched";
  nothing runs at 15 minutes exactly.
- **Photos are small.** Stored inside Firestore (≤ 800 KB each, resized by the picker); PDFs are
  not offered. Moving to Cloud Storage later needs the Blaze plan.
- The "5 open requests" limit and who gets notified are checked in the app, not by the rules; an
  admin is not notified of new applications or problems (their screens update live instead).
- Customer and technician notices are written by the acting client, within what the rules allow.
- The first admin is made in the Console; there is no setup screen.
