/// Shared plumbing for the Firestore operations: who is calling, reading from the server
/// (never a stale local copy), notices, and mapping Firestore errors to the app's error codes.
library;

import 'package:cloud_firestore/cloud_firestore.dart';

import '../../core/network/api_exception.dart';

typedef Row = Map<String, dynamic>;
typedef Doc = DocumentSnapshot<Map<String, dynamic>>;
typedef DocRef = DocumentReference<Map<String, dynamic>>;

/// Business rules in one place (approved by the product owner). The same numbers are enforced
/// by `firebase/firestore.rules`, so a modified app cannot get around them.
abstract final class AppRules {
  /// How long an open request waits for a technician before it needs operations.
  static const offerMinutes = 15;
  static const commissionPercent = 10;
  static const maxPhotos = 5;
  static const maxPhotoBytes =
      800000; // stored in Firestore (documents are limited to 1 MiB)
  static const maxOpenRequests = 5;
  static const scheduleLeadMinutes = 120;
  static const scheduleDaysAhead = 7;
  static const slotWindows = [
    (9 * 60, 12 * 60),
    (12 * 60, 15 * 60),
    (15 * 60, 18 * 60),
    (18 * 60, 21 * 60),
  ];
}

const cancellable = {
  'submitted',
  'unmatched',
  'assigned',
  'en_route',
  'arrived',
  'quoted',
  'quote_rejected',
};
const finalStatuses = {'completed', 'cancelled'};
const switchable = ['customer', 'technician'];

/// Technician-driven transitions: target -> allowed current statuses.
const technicianSteps = {
  'en_route': ['assigned'],
  'arrived': ['en_route'],
  'completed': ['in_progress'],
};

Never fail(String code, [int status = 400, Map<String, dynamic>? details]) =>
    throw ApiException(code: code, statusCode: status, details: details ?? {});

/// The signed-in account as the operations see it.
class Viewer {
  const Viewer({
    required this.id,
    required this.role,
    required this.accountRole,
    required this.doc,
  });

  final String id;

  /// The role the account is acting in now.
  final String role;
  final String accountRole;
  final Row doc;

  String get name => (doc['name'] as String?) ?? '';
  String get phone => (doc['phone'] as String?) ?? '';
}

Viewer viewerFromDoc(String id, Row? u) {
  if (u == null) fail('UNAUTHENTICATED', 401);
  if (u['disabled'] == true) fail('ACCOUNT_DISABLED', 403);
  final accountRole = u['role'] as String;
  final acting = u['actingAs'];
  final role = switchable.contains(accountRole) && switchable.contains(acting)
      ? acting as String
      : accountRole;
  return Viewer(id: id, role: role, accountRole: accountRole, doc: u);
}

class Ctx {
  Ctx(this.db, this._uid, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final FirebaseFirestore db;
  final String? Function() _uid;
  final DateTime Function() _clock;

  String get uid =>
      _uid() ??
      (throw const ApiException(code: 'UNAUTHENTICATED', statusCode: 401));

  DateTime now() => _clock().toUtc();
  String iso([DateTime? t]) => (t ?? now()).toUtc().toIso8601String();

  DocRef doc(String path) => db.doc(path);

  /// Reads always go to the server: offline they fail visibly instead of showing old data.
  static const server = GetOptions(source: Source.server);

  Future<Doc> get(DocRef ref) => ref.get(server);
  Future<Row?> data(DocRef ref) async => (await get(ref)).data();
  Future<QuerySnapshot<Row>> query(Query<Row> q) => q.get(server);

  /// Runs [body] as a transaction. An [ApiException] thrown inside (a business-rule check)
  /// ends the transaction without writing and is rethrown here as itself: the Firestore
  /// plugins would otherwise wrap it. Checks must come before the writes, as they do.
  Future<void> transact(Future<void> Function(Transaction tx) body) async {
    ApiException? failure;
    await db.runTransaction((tx) async {
      failure = null;
      try {
        await body(tx);
      } on ApiException catch (e) {
        failure = e;
      }
    });
    if (failure != null) throw failure!;
  }

  Map<String, dynamic> stamp({bool creating = false}) => {
    if (creating) 'createdAt': FieldValue.serverTimestamp(),
    'updatedAt': FieldValue.serverTimestamp(),
  };

  /// Loads the signed-in account and checks the role it is acting in.
  Future<Viewer> requireUser([List<String>? roles, Transaction? tx]) async {
    final ref = doc('users/$uid');
    final snap = tx != null ? await tx.get(ref) : await get(ref);
    final v = viewerFromDoc(uid, snap.data());
    if (roles != null && !roles.contains(v.role)) fail('FORBIDDEN', 403);
    return v;
  }

  /// Adds the in-app notice for [userId] to [tx] or [batch]. Rules require the writer to be a
  /// party to the request (or an administrator), so only legitimate notices can be written.
  void notify(
    Object writer,
    String userId,
    String audience,
    String type, {
    String? requestId,
    String? reference,
    String? applicationId,
  }) {
    final ref = db.collection('notifications').doc();
    final data = <String, dynamic>{
      'userId': userId,
      'audience': audience,
      'type': type,
      'requestId': ?requestId,
      'reference': ?reference,
      'applicationId': ?applicationId,
      'at': iso(),
      'read': false,
      'fromId': uid,
    };
    if (writer is Transaction) {
      writer.set(ref, data);
    } else {
      (writer as WriteBatch).set(ref, data);
    }
  }
}

/// Appends a status change to a request row's timeline (the caller writes the row).
Row timelineEntry(Ctx ctx, String status, [String? note]) => {
  'status': status,
  'at': ctx.iso(),
  'note': ?note,
};

List<Row> timelineOf(Row r) => [
  for (final e in (r['timeline'] as List<dynamic>? ?? const []))
    Map<String, dynamic>.from(e as Map),
];

DateTime? parseTime(Object? v) {
  if (v is Timestamp) return v.toDate().toUtc();
  if (v is String) return DateTime.tryParse(v)?.toUtc();
  return null;
}

/// When the open request stops accepting technicians.
DateTime offerExpiry(Row r) {
  final t = parseTime(r['submittedTs']) ?? parseTime(r['submittedAt']);
  return (t ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)).add(
    const Duration(minutes: AppRules.offerMinutes),
  );
}

/// A request nobody took within the window is "unmatched" and waits for operations.
String displayStatus(Ctx ctx, Row r) {
  final s = r['status'] as String;
  if (s == 'submitted' && offerExpiry(r).isBefore(ctx.now())) {
    return 'unmatched';
  }
  return s;
}

ApiException mapFirebaseError(FirebaseException e) {
  switch (e.code) {
    case 'unavailable':
    case 'deadline-exceeded':
    case 'cancelled':
    case 'network-request-failed':
      return const ApiException(code: ApiException.network);
    case 'unauthenticated':
      return const ApiException(code: 'UNAUTHENTICATED', statusCode: 401);
    case 'permission-denied':
      return const ApiException(code: 'FORBIDDEN', statusCode: 403);
    case 'not-found':
      return const ApiException(code: 'NOT_FOUND', statusCode: 404);
    case 'aborted':
    case 'failed-precondition':
      // A missing index shows up here too; the message names the index to create.
      return ApiException(
        code: 'REQUEST_STATE_CONFLICT',
        statusCode: 409,
        message: e.message,
      );
    default:
      return ApiException(
        code: 'INTERNAL',
        statusCode: 500,
        message: e.message,
      );
  }
}

/// Runs [body]; Firestore errors become [ApiException]s.
Future<T> guarded<T>(Future<T> Function() body) async {
  try {
    return await body();
  } on FirebaseException catch (e) {
    throw mapFirebaseError(e);
  }
}
