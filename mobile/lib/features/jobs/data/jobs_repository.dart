import '../../../firebase/api_client.dart';
import '../../requests/domain/request_models.dart';
import '../domain/job_models.dart';

/// The technician's side of dispatch: offers, assigned jobs, quotes and closeout.
abstract class JobsRepository {
  Future<List<OfferedJob>> offers();
  Future<RequestDetail> accept(String offerId);
  Future<void> decline(String offerId);
  Future<List<RequestSummary>> jobs({required bool active});
  Future<RequestDetail> advance(String requestId, JobStep step);
  Future<RequestDetail> sendQuote(
    String requestId,
    int amountMinor, {
    String? note,
  });
  Future<Earnings> earnings();

  /// Whether this technician takes new offers and assignments (FR-MAT-01).
  Future<bool> availability();
  Future<bool> setAvailability(bool available);
}

class FirebaseJobsRepository implements JobsRepository {
  FirebaseJobsRepository(this._api);

  final ApiClient _api;

  @override
  Future<List<OfferedJob>> offers() async =>
      (await _api.list('offers'))
          .map(OfferedJob.fromJson)
          .toList(growable: false);

  /// Atomic on the server: exactly one technician can win a request.
  @override
  Future<RequestDetail> accept(String offerId) async => RequestDetail.fromJson(
    await _api.map('respondToOffer', {'offerId': offerId, 'accept': true}),
  );

  @override
  Future<void> decline(String offerId) =>
      _api.call('respondToOffer', {'offerId': offerId, 'accept': false});

  @override
  Future<List<RequestSummary>> jobs({required bool active}) async =>
      ((await _api.map('jobs', {'active': active}))['items'] as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .map(RequestSummary.fromJson)
          .toList(growable: false);

  @override
  Future<RequestDetail> advance(String requestId, JobStep step) async =>
      RequestDetail.fromJson(
        await _api.map('advanceJob', {
          'id': requestId,
          'to': switch (step) {
            JobStep.enRoute => 'en_route',
            JobStep.arrived => 'arrived',
            JobStep.complete => 'completed',
          },
        }),
      );

  @override
  Future<RequestDetail> sendQuote(
    String requestId,
    int amountMinor, {
    String? note,
  }) async => RequestDetail.fromJson(
    await _api.map('sendQuote', {
      'id': requestId,
      'amountMinor': amountMinor,
      'note': ?note,
    }),
  );

  @override
  Future<Earnings> earnings() async =>
      Earnings.fromJson(await _api.map('earnings'));

  @override
  Future<bool> availability() async =>
      (await _api.call('availability')) as bool;

  @override
  Future<bool> setAvailability(bool available) async =>
      (await _api.call('setAvailability', {'available': available})) as bool;
}
