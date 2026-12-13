import '../../../firebase/api_client.dart';
import '../domain/catalog_models.dart';

abstract class CatalogRepository {
  Future<List<ServiceCategory>> listCategories();
  Future<CategoryDetail> getCategory(String slug);
  Future<ServiceDetail> getService(String slug);
}

/// The service catalog, read from Cloud Firestore through the API.
class FirebaseCatalogRepository implements CatalogRepository {
  FirebaseCatalogRepository(this._api);

  final ApiClient _api;

  @override
  Future<List<ServiceCategory>> listCategories() async =>
      (await _api.list('categories'))
          .map(ServiceCategory.fromJson)
          .toList(growable: false);

  @override
  Future<CategoryDetail> getCategory(String slug) async =>
      CategoryDetail.fromJson(await _api.map('category', {'slug': slug}));

  @override
  Future<ServiceDetail> getService(String slug) async =>
      ServiceDetail.fromJson(await _api.map('service', {'slug': slug}));
}
