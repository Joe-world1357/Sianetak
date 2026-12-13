import '../../features/requests/domain/request_models.dart';
import '../../features/technician/data/technician_repository.dart';
import '../../features/technician/domain/technician_models.dart';
import '../api_client.dart';

class SupabaseTechnicianRepository implements TechnicianRepository {
  SupabaseTechnicianRepository(this._api);

  final ApiClient _api;

  @override
  Future<OwnApplicationState> getOwn() async =>
      OwnApplicationState.fromJson(await _api.map('ownApplication'));

  @override
  Future<TechnicianApplication> submit(ApplicationSubmission submission) async {
    final json = await _api.map('submitApplication', {
      'body': submission.toJson(),
    });
    return TechnicianApplication.fromJson(
      json['application'] as Map<String, dynamic>,
    );
  }

  @override
  Future<List<ServiceArea>> serviceAreas() async =>
      (await _api.list('areas'))
          .map(ServiceArea.fromJson)
          .toList(growable: false);
}
