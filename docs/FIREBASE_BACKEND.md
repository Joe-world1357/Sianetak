# Sianetak on Firebase

Firebase project number `902348938500`, project ID `sientak`. This replaces the earlier
on-device database: accounts, requests, technicians, notifications and photos now live in
Firebase and are shared live by customers, technicians and administrators.

## Architecture

```
Flutter app ──reads (live listeners)──▶ Cloud Firestore   (rules: read-only for clients)
     │                                      ▲
     ├──every change: callable `api`──▶ Cloud Functions ──writes atomically (transactions)
     │                                      │
     ├──photos/documents──▶ Cloud Storage   └──push──▶ Firebase Cloud Messaging
     └──sign-in──▶ Firebase Authentication (email + password)
```

- **Clients never write business data.** Firestore rules allow reads only. Every change (submit a
  request, accept a job, verify a technician) goes through one callable function, `api`
  (`firebase/functions/src`, region `europe-west1`), which takes the caller's identity from the
  verified ID token, checks the role and the state transition, and writes in a transaction.
- **Real time.** The app attaches Firestore listeners (`lib/firebase/realtime_sync.dart`) to the
  documents the signed-in role may read; any change reloads the open screens. A request shows up
  for eligible technicians the moment the offer documents are written, and disappears from the
  others the moment one technician wins.
- **Offline.** Calls fail with a clear "can't reach the service" error and nothing is shown as
  saved. At launch without a connection the app shows an offline screen with Retry.
- **Local storage** holds only the language and "welcome pages seen". No business data.

## Roles and accounts

Sign-in is **email + password** (Firebase Authentication; the earlier phone + password sign-in
cannot be built on Firebase Auth, and password recovery needs an email). The phone number is a
required, unique profile field (+20 mobile, normalised).

| Role | How it is created |
|------|-------------------|
| customer, technician | Self sign-up in the app (`register`). Roles other than these two are refused. |
| admin | First one: `setupAdmin` with the server's `ADMIN_SETUP_CODE`, once. After that only an admin adds admins (`createAdmin`). |

A technician is `not_submitted → pending_review → approved | rejected | suspended`. Only
`approved` technicians can see offers or accept jobs; the check is made on the server inside the
accept transaction. Roles are stored in `users/{uid}.role`; clients cannot write it (rules) and
the API never accepts a role from the request body except the customer/technician choice at
sign-up.

Customer and technician accounts can switch between the two roles (`users.actingAs`), as before.

## Request lifecycle

The existing business states are kept (the UI and approved rules are built on them). Mapping to
the suggested lifecycle:

| Suggested | Stored status | Who moves it there |
|-----------|---------------|--------------------|
| pending | `submitted` (`unmatched` if nobody eligible / all offers lapsed) | customer submits; server |
| accepted | `assigned` | the winning technician (`respondToOffer`) or an admin (`assign`) |
| technician_on_the_way | `en_route` | assigned technician |
| (on site) | `arrived` | assigned technician |
| (price agreed) | `quoted` → `in_progress` (or `quote_rejected`) | technician quotes; **customer** approves |
| completed | `completed` | assigned technician, only from `in_progress` |
| cancelled | `cancelled` | customer or admin, until work starts |
| rejected | offer-level `declined` / `expired` | a technician declining an offer does not reject the request |

Enforced on the server (see `functions/test/matching.test.ts`): a technician cannot move
another technician's job; a customer cannot complete a job; nothing can be accepted twice; an
unverified, suspended or unavailable technician cannot accept; completion needs an approved
quote; cancelling is refused once the job is in progress.

## Matching and the atomic accept

1. `submitRequest` (one transaction): validates, creates `service_requests/{id}`, and writes a
   `request_offers/{requestId}_{technicianId}` document (status `pending`, expires in 15 minutes)
   for **every** approved, available technician who covers the category and area. The customer's
   own technician profile is excluded. With nobody eligible the request is `unmatched` and admins
   are notified. Submitting is idempotent per `(account, idempotencyKey)`.
2. Each technician's app listens to their own offer documents, so the request appears live.
   Offered technicians see the area but **not** the exact address.
3. `respondToOffer(accept)` is one Firestore transaction that reads the request, this technician's
   offer, every other pending offer and the technician's application; it fails with `OFFER_TAKEN`
   unless the request is still `submitted` with no `technicianId`, then writes the assignment, marks
   the other offers `taken`, appends the timeline entry and notifies the customer. If two
   technicians race, Firestore retries the loser's transaction, which then sees the assignment and
   fails. An assignment can never be overwritten. Verified by an 8-way parallel test.
4. Everyone else's listener drops the offer; the customer gets an in-app notice and a push.
5. A scheduled function (`sweepOffers`, every minute) and every read expire lapsed offers; a
   request whose offers all lapsed becomes `unmatched` for an admin to assign by hand.

## Firestore schema

All documents carry `createdAt` / `updatedAt` (server timestamps). IDs are Firestore auto-IDs
unless noted. Suggested `customers` and `technicians` collections are not duplicated: customers
are `users` with `role == customer`, and a technician's public/operational data is their
`technician_applications/{uid}` document (one per account, keyed by uid).

| Collection | Key fields |
|------------|------------|
| `users/{uid}` | `name`, `phone` (+20…), `email`, `role` (customer/technician/admin), `actingAs`, `locale`, `fcmTokens[]`, `disabled` |
| `phones/{digits}` | `uid` — uniqueness guard for phone numbers (server only) |
| `meta/app` | `hasAdmin` (public read; gates first-run setup) |
| `service_categories/{cat-slug}` | `slug`, `name{ar,en}`, `description`, `iconKey`, `sortOrder`, `active` |
| `services/{svc-slug}` | `slug`, `categoryId`, `name`, `description`, `pricing{type,minMinor,maxMinor,currency}`, `active` |
| `areas/{area-slug}` | `slug`, `name{ar,en}`, `active` |
| `service_requests/{id}` | `reference`, `customerId`, `technicianId`, `serviceId`, `categoryId`, `description`, `photoIds[]`, `areaId`, `details`, `landmark`, `lat`, `lng`, `schedule`, `status`, `isOpen`, `submittedAt`, `assignedAt`, `completedAt`, `timeline[]`, `quote`, `payment`, `rating`, `problem`, `cancelReason`, `lastMessageAt` |
| `service_requests/{id}/messages/{id}` | `senderId`, `text`, `at` (order-bound chat) |
| `request_offers/{requestId_technicianId}` | `requestId`, `technicianId`, `status` (pending/accepted/declined/expired/taken), `expiresAt` |
| `technician_applications/{uid}` | `userId`, `status`, `fullName`, `yearsOfExperience`, `bio`, `specialtyIds[]`, `areaIds[]`, `documents[{mediaId,kind}]`, `available`, `history[]`, `decisionReason` |
| `notifications/{id}` | `userId`, `audience`, `type`, `requestId`, `reference`, `read`, `at` |
| `reviews/{requestId}` | `technicianId`, `customerId`, `stars`, `comment` |
| `addresses/{id}` | `userId`, `areaId`, `details`, `landmark`, `lat`, `lng`, `label` |
| `media/{id}` | `ownerId`, `purpose`, `contentType`, `byteSize`, `attached`, `readers[]` (file in Storage at `media/{ownerId}/{id}`) |
| `idempotency/{uid_key}` | `requestId` (server only) |

Indexes: `firestore.indexes.json` (customer and technician request lists by `submittedAt`, offer
expiry sweep, unread chat notice lookup). Everything else uses equality filters or in-code
filtering of small result sets.

## Security

- **Firestore rules** (`firebase/firestore.rules`): signed-in, non-disabled accounts only; read
  access to own profile, own requests, own offers/notifications/application; admins read
  operational data; **no client writes anywhere**; unknown paths denied.
- **Storage rules** (`firebase/storage.rules`): upload only to `media/{your uid}/…`, images
  (jpeg/png) or PDF, under 10 MB, no overwrite; read only for the owner, admins, and accounts in
  the file's `readers` list (the customer and the offered/assigned technician; narrowed to the
  winner on acceptance). After upload the server checks the real file bytes and size
  (`registerMedia`) and deletes anything that is not a genuine image/PDF.
- No service-account key or secret is in the app. The Firebase app config values are public
  identifiers supplied at build time; the only server secret is `ADMIN_SETUP_CODE`.
- Tests: `functions/test/rules.test.ts` covers rules for every collection and storage path.

## Notifications

Every notice is stored in `notifications` (shown live with an unread badge) and pushed with FCM
to the receiving account's device tokens, in Arabic or English per the account's language:
new offer, technician assigned, on the way, arrived, quote, quote decision, completed,
cancelled, chat message, rating, problem report/resolution, application decisions, unmatched
request (admins). Dead tokens are pruned automatically.

## One-time setup (Firebase Console, project `sientak`)

1. **Upgrade to the Blaze plan.** Cloud Functions, the scheduled sweep and FCM sending need it.
   Usage at school scale stays within the free allowance.
2. **Authentication → Sign-in method → Email/Password: enable.** (Optional: Templates →
   Password reset, set the language to Arabic.)
3. **Firestore Database → Create database** (production mode; choose a nearby location such as
   `eur3` / `europe-west`). **Storage → Get started** (same location).
4. **Project settings → Your apps:** register the Android app `eg.sianetak.sianetak_customer`
   and the iOS app `eg.sianetak.sianetakCustomer`. Add the debug/release SHA-1 for Android if
   you later add Google sign-in (not needed for email/password).
5. **iOS push only:** Project settings → Cloud Messaging → upload an APNs key; in Xcode enable
   Push Notifications and Background Modes → Remote notifications.
6. **Fill `mobile/firebase_config.json`** from `firebase_config.example.json` (API key and app IDs
   from Project settings). It is git-ignored. For CI add its contents as the repository secret
   `FIREBASE_CONFIG_JSON`.

## Deploy

```bash
npm i -g firebase-tools && firebase login
cd firebase
echo 'ADMIN_SETUP_CODE=<a long secret>' > functions/.env      # never committed
firebase deploy --project sientak                              # rules, indexes, functions
```

## First use

1. Run the app → sign-in → "Set up the administrator" → enter the setup code.
2. Manage users and services (top-right icon on the admin dashboard) → Services → **Load the
   starting catalog** (6 categories, 12 services, 6 Aswan areas), then edit as needed.
3. Create a technician account, submit the application, approve it as admin; create a customer
   account and submit a request.

## Testing

```bash
cd firebase/functions && npm ci && npm test      # emulator-backed: matching, lifecycle, rules
cd mobile && flutter analyze && flutter test     # includes the server-JSON contract test
```

`npm run fixtures` re-records the API responses that `mobile/test/unit/server_contract_test.dart`
parses with the app's models. To run the app against the local emulators:
`firebase emulators:start` (from `firebase/`), then
`flutter run --dart-define=FIREBASE_EMULATOR_HOST=10.0.2.2` (Android emulator).

## Known limits

- Photos are stored as picked (no EXIF stripping); the earlier local build stripped none either.
- The first-run admin setup relies on the setup code staying secret; rotate it by redeploying with
  a new `ADMIN_SETUP_CODE` (it is only used while no admin exists).
- Pushes cannot be tested without a device; the server-side path is covered by recording the
  queued pushes in tests, and dead-token pruning is handled in `push.ts`.
