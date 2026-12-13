/// What the repositories talk to. [call] runs one named operation (see `cloud/`) and returns
/// plain JSON; failures arrive as `ApiException`s with a stable error code, and having no
/// connection is reported as `ApiException.network`, never as success.
abstract class ApiClient {
  Future<dynamic> call(String op, [Map<String, dynamic> args = const {}]);

  Future<Map<String, dynamic>> map(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async => (await call(op, args)) as Map<String, dynamic>;

  Future<List<Map<String, dynamic>>> list(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async =>
      ((await call(op, args)) as List<dynamic>).cast<Map<String, dynamic>>();
}
