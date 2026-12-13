import '../../../firebase/api_client.dart';
import '../domain/request_models.dart';

abstract class RequestsRepository {
  Future<RequestOptions> options();
  Future<List<SavedAddress>> savedAddresses();
  Future<void> deleteAddress(String id);

  /// [idempotencyKey] must stay the same when retrying the same submission.
  Future<RequestDetail> submit(
    RequestSubmission submission, {
    required String idempotencyKey,
  });
  Future<RequestPage> list({String? cursor});
  Future<RequestDetail> get(String id);

  /// Customer (or admin) cancels before work starts.
  Future<RequestDetail> cancel(String id, String reason);
  Future<RequestDetail> decideQuote(String id, {required bool approve});
  Future<RequestDetail> rate(String id, int stars, {String? comment});

  /// Customer reports a problem with a completed job (once per request).
  Future<RequestDetail> reportProblem(String id, String text);

  /// Order-bound chat between the customer and the assigned technician.
  Future<List<ChatMessage>> messages(String id);
  Future<void> sendMessage(String id, String text);
}

class FirebaseRequestsRepository implements RequestsRepository {
  FirebaseRequestsRepository(this._api);

  final ApiClient _api;

  @override
  Future<RequestOptions> options() async =>
      RequestOptions.fromJson(await _api.map('requestOptions'));

  @override
  Future<List<SavedAddress>> savedAddresses() async =>
      (await _api.list('addresses'))
          .map(SavedAddress.fromJson)
          .toList(growable: false);

  @override
  Future<void> deleteAddress(String id) =>
      _api.call('deleteAddress', {'id': id});

  @override
  Future<RequestDetail> submit(
    RequestSubmission submission, {
    required String idempotencyKey,
  }) async => RequestDetail.fromJson(
    await _api.map('submitRequest', {
      'body': submission.toJson(),
      'idempotencyKey': idempotencyKey,
    }),
  );

  @override
  Future<RequestPage> list({String? cursor}) async {
    final json = await _api.map('listRequests', {'cursor': ?cursor});
    return RequestPage(
      items: (json['items'] as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .map(RequestSummary.fromJson)
          .toList(growable: false),
      nextCursor: json['nextCursor'] as String?,
    );
  }

  @override
  Future<RequestDetail> get(String id) async =>
      RequestDetail.fromJson(await _api.map('getRequest', {'id': id}));

  @override
  Future<RequestDetail> cancel(String id, String reason) async =>
      RequestDetail.fromJson(
        await _api.map('cancelRequest', {'id': id, 'reason': reason}),
      );

  @override
  Future<RequestDetail> decideQuote(String id, {required bool approve}) async =>
      RequestDetail.fromJson(
        await _api.map('decideQuote', {'id': id, 'approve': approve}),
      );

  @override
  Future<RequestDetail> rate(String id, int stars, {String? comment}) async =>
      RequestDetail.fromJson(
        await _api.map('rate', {'id': id, 'stars': stars, 'comment': ?comment}),
      );

  @override
  Future<RequestDetail> reportProblem(String id, String text) async =>
      RequestDetail.fromJson(
        await _api.map('reportProblem', {'id': id, 'text': text}),
      );

  @override
  Future<List<ChatMessage>> messages(String id) async => (await _api.list(
    'messages',
    {'id': id},
  )).map(ChatMessage.fromJson).toList(growable: false);

  @override
  Future<void> sendMessage(String id, String text) =>
      _api.call('sendMessage', {'id': id, 'text': text});
}
