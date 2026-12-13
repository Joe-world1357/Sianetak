import '../../../supabase/api_client.dart';

/// In-app notices for key state changes (offers, assignment, quotes, chat, verification).
class AppNotification {
  const AppNotification({
    required this.id,
    required this.type,
    required this.at,
    required this.read,
    this.requestId,
    this.reference,
    this.applicationId,
  });

  factory AppNotification.fromJson(Map<String, dynamic> json) =>
      AppNotification(
        id: json['id'] as String,
        type: json['type'] as String,
        at: DateTime.parse(json['at'] as String),
        read: json['read'] as bool? ?? false,
        requestId: json['requestId'] as String?,
        reference: json['reference'] as String?,
        applicationId: json['applicationId'] as String?,
      );

  final String id;
  final String type;
  final DateTime at;
  final bool read;
  final String? requestId;
  final String? reference;
  final String? applicationId;
}

abstract class NotificationsRepository {
  Future<List<AppNotification>> list();
  Future<void> markAllRead();

  /// Unread count for the signed-in user; cheap enough to call on every rebuild.
  int unreadCount();
}

class SupabaseNotificationsRepository implements NotificationsRepository {
  SupabaseNotificationsRepository(this._api, this._unread, {this.onRead});

  final ApiClient _api;

  /// Called after notices are marked read, so the badge updates at once.
  final void Function()? onRead;

  /// Live unread count, kept current by the Realtime listener.
  final int Function() _unread;

  @override
  Future<List<AppNotification>> list() async =>
      (await _api.list('notifications'))
          .map(AppNotification.fromJson)
          .toList(growable: false);

  @override
  Future<void> markAllRead() async {
    await _api.call('markNotificationsRead');
    onRead?.call();
  }

  @override
  int unreadCount() => _unread();
}
