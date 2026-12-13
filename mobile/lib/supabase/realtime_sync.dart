import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../features/auth/application/auth_controller.dart';
import '../features/auth/domain/auth_models.dart';

/// Supabase Realtime for the signed-in account. Whenever anything the person can see changes on
/// the server (a new offer, an assignment, a status update, a message, a notification, an
/// application decision) this notifies, and open screens reload. That is what makes requests
/// appear for technicians, and disappear when another technician wins, without refreshing.
///
/// Realtime applies the tables' Row Level Security to every event, so each account only ever
/// hears about rows it may read.
class RealtimeSync extends ChangeNotifier {
  RealtimeSync(this._client, this._auth) {
    _auth.addListener(_rebind);
    _rebind();
  }

  final SupabaseClient _client;
  final AuthController _auth;
  RealtimeChannel? _channel;
  String? _boundKey;
  Timer? _debounce;
  List<Map<String, dynamic>> _unread = const [];

  /// Called when the account's own profile or technician application changes on the server.
  VoidCallback? onProfileChanged;

  /// Whether the live connection is up (false while offline or reconnecting).
  bool online = true;

  int get unreadCount {
    final role = _auth.user?.role.name;
    return _unread
        .where((n) => n['audience'] == null || n['audience'] == role)
        .length;
  }

  void _rebind() {
    final user = _auth.user;
    final key = user == null ? null : '${user.id}:${user.role.name}';
    if (key == _boundKey) return;
    _unbind();
    _boundKey = key;
    _unread = const [];
    if (user == null) {
      notifyListeners();
      return;
    }
    final uid = user.id;
    PostgresChangeFilter mine(String column) => PostgresChangeFilter(
      type: PostgresChangeFilterType.eq,
      column: column,
      value: uid,
    );

    final channel = _client.channel('sianetak-$uid-${user.role.name}');
    void listen(
      String table, {
      PostgresChangeFilter? filter,
      void Function()? also,
    }) {
      channel.onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: table,
        filter: filter,
        callback: (_) {
          also?.call();
          _changed();
        },
      );
    }

    listen('notifications', filter: mine('user_id'), also: _loadUnread);
    listen(
      'profiles',
      filter: mine('id'),
      also: () => onProfileChanged?.call(),
    );
    // Chat: RLS limits this to conversations the account takes part in (all, for admins).
    listen('messages');
    switch (user.role) {
      case UserRole.customer:
        listen('requests', filter: mine('customer_id'));
      case UserRole.technician:
        listen(
          'technician_applications',
          filter: mine('user_id'),
          also: () => onProfileChanged?.call(),
        );
        listen('requests', filter: mine('technician_id'));
        listen('offers', filter: mine('technician_id'));
      case UserRole.admin:
        listen('requests');
        listen('technician_applications');
      case UserRole.unknown:
        break;
    }
    channel.subscribe((status, [error]) {
      final up = status == RealtimeSubscribeStatus.subscribed;
      if (up != online) {
        online = up;
        // Back online: reload whatever may have changed meanwhile.
        if (up) _changed();
      }
    });
    _channel = channel;
    _loadUnread();
    notifyListeners();
  }

  /// Unread notices for the badge (RLS: own notifications only).
  Future<void> _loadUnread() async {
    final uid = _auth.user?.id;
    if (uid == null) return;
    try {
      final rows = await _client
          .from('notifications')
          .select('id, audience')
          .eq('user_id', uid)
          .eq('read', false)
          .limit(200);
      if (_auth.user?.id != uid) return;
      _unread = rows.cast<Map<String, dynamic>>();
      notifyListeners();
    } catch (_) {
      // Offline: keep the last count; screens surface errors on their own calls.
    }
  }

  /// Bursts of events (one action touches several rows) cause a single refresh.
  void _changed() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 150), notifyListeners);
  }

  /// Re-reads the unread count now (after marking notices read, for example).
  void refreshUnread() => _loadUnread();

  void _unbind() {
    final channel = _channel;
    _channel = null;
    if (channel != null) {
      _client.removeChannel(channel).catchError((_) => 'error');
    }
  }

  @override
  void dispose() {
    _auth.removeListener(_rebind);
    _debounce?.cancel();
    _unbind();
    super.dispose();
  }
}
