import '../../features/catalog/data/catalog_repository.dart';
import '../../features/catalog/domain/catalog_models.dart';
import '../api_client.dart';

class SupabaseCatalogRepository implements CatalogRepository {
  SupabaseCatalogRepository(this._api);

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
