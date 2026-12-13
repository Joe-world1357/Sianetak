import '../../features/jobs/data/jobs_repository.dart';
import '../../features/jobs/domain/job_models.dart';
import '../../features/requests/domain/request_models.dart';
import '../api_client.dart';

class SupabaseJobsRepository implements JobsRepository {
  SupabaseJobsRepository(this._api);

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
