import '../../features/notifications/data/notifications_repository.dart';
import '../api_client.dart';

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
