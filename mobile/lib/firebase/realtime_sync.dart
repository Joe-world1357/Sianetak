import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../features/auth/application/auth_controller.dart';
import '../features/auth/domain/auth_models.dart';

/// Live Firestore listeners for the signed-in account. Whenever anything the person can see
/// changes on the server (a new offer, an assignment, a status update, a notification, an
/// application decision) this notifies, and open screens reload. That is what makes requests
/// appear for technicians, and disappear when another technician wins, without refreshing.
///
/// Listeners only read; they use exactly the queries the security rules allow.
class RealtimeSync extends ChangeNotifier {
  RealtimeSync(this._db, this._auth) {
    _auth.addListener(_rebind);
    _rebind();
  }

  final FirebaseFirestore _db;
  final AuthController _auth;
  final List<StreamSubscription<dynamic>> _subs = [];
  String? _boundKey;
  Timer? _debounce;
  List<Map<String, dynamic>> _notices = const [];

  /// Called when the account's own profile or technician application changes on the server.
  VoidCallback? onProfileChanged;

  /// Whether the last snapshot came from the server (false while offline).
  bool online = true;

  int get unreadCount {
    final role = _auth.user?.role.name;
    return _notices
        .where(
          (n) =>
              n['read'] != true &&
              (n['audience'] == null || n['audience'] == role),
        )
        .length;
  }

  void _rebind() {
    final user = _auth.user;
    final key = user == null ? null : '${user.id}:${user.role.name}';
    if (key == _boundKey) return;
    _cancelAll();
    _boundKey = key;
    _notices = const [];
    if (user == null) {
      notifyListeners();
      return;
    }
    final uid = user.id;
    _watch(_db.collection('notifications').where('userId', isEqualTo: uid), (
      snap,
    ) {
      _notices = [for (final d in snap.docs) d.data()];
    });
    _watchDoc(_db.doc('users/$uid'), profile: true);
    switch (user.role) {
      case UserRole.customer:
        _watch(
          _db
              .collection('service_requests')
              .where('customerId', isEqualTo: uid),
        );
      case UserRole.technician:
        _watchDoc(_db.doc('technician_applications/$uid'), profile: true);
        _watch(
          _db
              .collection('service_requests')
              .where('technicianId', isEqualTo: uid),
        );
        // The live feed: every open request an approved technician may take. (Rejected for
        // unapproved accounts; the listener then simply stays quiet.)
        _watch(
          _db
              .collection('service_requests')
              .where('status', isEqualTo: 'submitted'),
        );
      case UserRole.admin:
        _watch(_db.collection('service_requests'));
        _watch(_db.collection('technician_applications'));
      case UserRole.unknown:
        break;
    }
    notifyListeners();
  }

  void _watch(
    Query<Map<String, dynamic>> query, [
    void Function(QuerySnapshot<Map<String, dynamic>>)? onData,
  ]) {
    var first = true;
    _subs.add(
      query
          .snapshots(includeMetadataChanges: true)
          .listen(
            (snap) {
              online = !snap.metadata.isFromCache;
              onData?.call(snap);
              // The first snapshot is the current state the screens already loaded.
              if (first) {
                first = false;
                if (onData != null) _changed();
                return;
              }
              if (snap.metadata.hasPendingWrites) return;
              _changed();
            },
            onError: (_) {
              /* permission or network: screens surface errors on their own calls */
            },
          ),
    );
  }

  void _watchDoc(
    DocumentReference<Map<String, dynamic>> ref, {
    bool profile = false,
  }) {
    var first = true;
    _subs.add(
      ref.snapshots().listen((snap) {
        if (first) {
          first = false;
          return;
        }
        if (profile) onProfileChanged?.call();
        _changed();
      }, onError: (_) {}),
    );
  }

  /// Bursts of snapshots (one action touches several documents) cause a single refresh.
  void _changed() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 150), notifyListeners);
  }

  void _cancelAll() {
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
  }

  @override
  void dispose() {
    _auth.removeListener(_rebind);
    _debounce?.cancel();
    _cancelAll();
    super.dispose();
  }
}
