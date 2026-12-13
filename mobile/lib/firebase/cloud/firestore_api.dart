import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart' as fb;

import '../../core/network/api_exception.dart';
import '../api_client.dart';
import 'admin_ops.dart';
import 'catalog_ops.dart';
import 'ctx.dart';
import 'job_ops.dart';
import 'request_ops.dart';

/// Runs every operation of the app straight against Cloud Firestore (free Spark plan: no
/// server code). The security rules in `firebase/firestore.rules` are the server: they decide
/// who may write what and which status changes are legal, so this code only has to be
/// convenient, not trusted. Reads use the server (never a stale local copy) and writes are
/// transactions or batches that fail as a whole, so nothing pretends to have succeeded.
class FirestoreApi extends ApiClient {
  FirestoreApi(FirebaseFirestore db, this._auth, {DateTime Function()? clock}) {
    final ctx = Ctx(db, () => _auth.currentUser?.uid, clock: clock);
    final cache = CatalogCache(ctx);
    final catalog = CatalogOps(ctx, cache);
    final requests = RequestOps(ctx, cache, catalog);
    final jobs = JobOps(ctx, cache, requests);
    final techs = TechnicianOps(ctx, cache);
    final accounts = AccountOps(ctx, _auth, cache, requests);
    final admin = AdminOps(ctx, cache, techs, requests);
    _ops = {
      'me': (_) => accounts.me(),
      'register': accounts.register,
      'updateName': accounts.updateName,
      'switchRole': accounts.switchRole,
      'listUsers': accounts.listUsers,
      'setUserDisabled': accounts.setUserDisabled,
      'promoteAdmin': accounts.promoteAdmin,
      'categories': (_) => catalog.categories(),
      'category': catalog.category,
      'service': catalog.service,
      'seedCatalog': (_) => catalog.seedCatalog(),
      'adminCatalog': (_) => catalog.adminCatalog(),
      'saveCategory': catalog.saveCategory,
      'saveService': catalog.saveService,
      'requestOptions': (_) => requests.requestOptions(),
      'addresses': (_) => requests.addresses(),
      'deleteAddress': requests.deleteAddress,
      'submitRequest': requests.submitRequest,
      'listRequests': requests.listRequests,
      'getRequest': requests.getRequest,
      'cancelRequest': requests.cancelRequest,
      'decideQuote': requests.decideQuote,
      'rate': requests.rate,
      'reportProblem': requests.reportProblem,
      'ownApplication': (_) => techs.ownApplication(),
      'submitApplication': techs.submitApplication,
      'areas': (_) => techs.serviceAreas(),
      'offers': (_) => jobs.offers(),
      'respondToOffer': jobs.respondToOffer,
      'availability': (_) => jobs.availability(),
      'setAvailability': jobs.setAvailability,
      'jobs': jobs.jobs,
      'advanceJob': jobs.advanceJob,
      'sendQuote': jobs.sendQuote,
      'earnings': (_) => jobs.earnings(),
      'messages': requests.messages,
      'sendMessage': requests.sendMessage,
      'notifications': (_) => requests.notifications(),
      'markNotificationsRead': (_) => requests.markAllRead(),
      'listApplications': admin.listApplications,
      'getApplication': admin.getApplication,
      'decideApplication': admin.decideApplication,
      'adminOverview': (_) => admin.overview(),
      'adminRequests': admin.requestsList,
      'resolveProblem': admin.resolveProblem,
      'assignableTechnicians': admin.assignableTechnicians,
      'assign': admin.assign,
    };
  }

  final fb.FirebaseAuth _auth;
  late final Map<String, Future<Object?> Function(Row)> _ops;

  @override
  Future<dynamic> call(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    final fn =
        _ops[op] ??
        (throw ApiException(
          code: 'UNKNOWN_OPERATION',
          statusCode: 404,
          message: op,
        ));
    return await guarded(() => fn(args));
  }
}
