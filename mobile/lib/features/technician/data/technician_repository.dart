import '../../../supabase/api_client.dart';
import '../../requests/domain/request_models.dart';
import '../domain/technician_models.dart';

abstract class TechnicianRepository {
  Future<OwnApplicationState> getOwn();
  Future<TechnicianApplication> submit(ApplicationSubmission submission);
  Future<List<ServiceArea>> serviceAreas();
}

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
