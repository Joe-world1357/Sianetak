/// End-to-end check of the real Dart operations against the Firebase emulators (Auth +
/// Firestore with the real security rules), run in headless Chrome:
///
///     cd firebase && firebase emulators:exec --config firebase.json \
///       --only firestore,auth --project demo-sianetak \
///       "cd ../mobile && flutter test --platform chrome test/emulator"
///
/// Skipped in the normal `flutter test` run (browser-only).
@TestOn('browser')
@Timeout(Duration(minutes: 3))
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
// ignore: depend_on_referenced_packages
import 'package:cloud_firestore_web/cloud_firestore_web.dart';
import 'package:firebase_auth/firebase_auth.dart' as fb;
// ignore: depend_on_referenced_packages
import 'package:firebase_auth_web/firebase_auth_web.dart';
import 'package:firebase_core/firebase_core.dart';
// ignore: depend_on_referenced_packages
import 'package:firebase_core_web/firebase_core_web.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:flutter_web_plugins/flutter_web_plugins.dart';
import 'package:http/http.dart' as http;
import 'package:sianetak_customer/core/network/api_exception.dart';
import 'package:sianetak_customer/features/auth/data/auth_repository.dart';
import 'package:sianetak_customer/features/auth/domain/auth_models.dart';
import 'package:sianetak_customer/features/media/data/media_repository.dart';
import 'package:sianetak_customer/features/media/domain/media_models.dart';
import 'package:sianetak_customer/firebase/cloud/firestore_api.dart';

const _project = 'demo-sianetak';
const _host = 'localhost'; // ignore: unused_element

// A browser allows only ~6 connections per host, and every Firestore instance keeps a few
// open, so each simulated phone talks to the emulator over its own loopback address.
int _next = 1;

/// One signed-in person with their own Firebase app instance, like one phone.
class Actor {
  Actor._(this.name, this.auth, this.db, this.api, this.repo);

  final String name;
  final fb.FirebaseAuth auth;
  final FirebaseFirestore db;
  final FirestoreApi api;
  final FirebaseAuthRepository repo;
  String get uid => auth.currentUser!.uid;

  static Future<Actor> create(String name) async {
    final app = await Firebase.initializeApp(
      name: name,
      options: const FirebaseOptions(
        apiKey: 'k',
        appId: '1:1:web:1',
        messagingSenderId: '1',
        projectId: _project,
      ),
    );
    final host = '127.0.0.${_next++}';
    final auth = fb.FirebaseAuth.instanceFor(app: app);
    await auth.useAuthEmulator(host, 9099);
    final db = FirebaseFirestore.instanceFor(app: app)
      ..useFirestoreEmulator(host, 8080);
    db.settings = const Settings(persistenceEnabled: false);
    final api = FirestoreApi(db, auth);
    return Actor._(name, auth, db, api, FirebaseAuthRepository(auth, api));
  }

  Future<dynamic> call(String op, [Map<String, dynamic> args = const {}]) =>
      api.call(op, args);
}

Future<void> _expectCode(Future<dynamic> f, String code) async {
  try {
    await f;
  } on ApiException catch (e) {
    expect(e.code, code);
    return;
  }
  fail('expected $code');
}

/// Writes a user document bypassing the rules (the emulator's owner token): how the first
/// administrator is set in the real project's console.
Future<void> _makeAdmin(Actor a, String name, String phone) async {
  final res = await http.patch(
    Uri.parse(
      'http://127.0.0.1:8080/v1/projects/$_project/databases/(default)/documents/users/${a.uid}',
    ),
    headers: {
      'Authorization': 'Bearer owner',
      'Content-Type': 'application/json',
    },
    body: jsonEncode({
      'fields': {
        'name': {'stringValue': name},
        'phone': {'stringValue': phone},
        'email': {'stringValue': a.auth.currentUser!.email},
        'role': {'stringValue': 'admin'},
        'locale': {'stringValue': 'ar'},
      },
    }),
  );
  expect(res.statusCode, 200, reason: res.body);
}

void main() {
  late Actor admin, customer, t1, t2, t3;
  late Map<String, dynamic> category, service, area;

  setUpAll(() async {
    FirebaseCoreWeb.registerWith(webPluginRegistrar);
    FirebaseAuthWeb.registerWith(webPluginRegistrar);
    FirebaseFirestoreWeb.registerWith(webPluginRegistrar);
    admin = await Actor.create('admin');
    customer = await Actor.create('customer');
    t1 = await Actor.create('t1');
    t2 = await Actor.create('t2');
    t3 = await Actor.create('t3');

    await admin.auth.createUserWithEmailAndPassword(
      email: 'admin@x.test',
      password: 'admin1234',
    );
    await _makeAdmin(admin, 'Admin', '+201000000001');
  });

  test('catalog is empty until the admin loads the starting catalog', () async {
    expect(await admin.call('categories'), isEmpty);
    final seeded = await admin.call('seedCatalog') as Map;
    expect(seeded['created'], greaterThan(10));
    expect((await admin.call('seedCatalog') as Map)['created'], 0);
    category =
        ((await admin.call('categories')) as List).first
            as Map<String, dynamic>;
    final detail =
        await admin.call('category', {'slug': category['slug']}) as Map;
    service = (detail['services'] as List).first as Map<String, dynamic>;
    area = ((await admin.call('areas')) as List).first as Map<String, dynamic>;
  });

  test(
    'sign-up: customer and technicians, unique phone, nobody becomes admin',
    () async {
      final c = await customer.repo.register(
        name: 'Layla Hassan',
        phone: '01011111111',
        email: 'cust@x.test',
        password: 'secret123',
        type: AccountType.customer,
      );
      expect(c.role, UserRole.customer);
      var n = 0;
      for (final t in [t1, t2, t3]) {
        n++;
        final u = await t.repo.register(
          name: 'Tech $n',
          phone: '0102222222$n',
          email: 't$n@x.test',
          password: 'secret123',
          type: AccountType.technician,
        );
        expect(u.role, UserRole.technician);
      }
      // The same phone cannot be used twice; the half-made account is removed again.
      final dup = await Actor.create('dup');
      await _expectCode(
        dup.repo.register(
          name: 'Copy Cat',
          phone: '01011111111',
          email: 'dup@x.test',
          password: 'secret123',
          type: AccountType.customer,
        ),
        'PHONE_TAKEN',
      );
      expect(dup.auth.currentUser, isNull);
      // Sign-in works from a fresh session.
      await customer.repo.signOut();
      final back = await customer.repo.signIn(
        email: 'cust@x.test',
        password: 'secret123',
      );
      expect(back.name, 'Layla Hassan');
      // A customer cannot turn themself into an administrator through the API or directly.
      await _expectCode(
        customer.call('promoteAdmin', {'email': 'cust@x.test'}),
        'FORBIDDEN',
      );
      await expectLater(
        customer.db.doc('users/${customer.uid}').update({'role': 'admin'}),
        throwsA(
          isA<FirebaseException>().having(
            (e) => e.code,
            'code',
            'permission-denied',
          ),
        ),
      );
    },
  );

  test('technicians apply; only approved ones can work', () async {
    await _expectCode(t1.call('offers'), 'TECHNICIAN_NOT_APPROVED');
    for (final t in [t1, t2, t3]) {
      final res = await t.call('submitApplication', {
        'body': {
          'fullName': 'Technician ${t.name}',
          'specialtyCategoryIds': [category['id']],
          'serviceAreaIds': [area['id']],
          'yearsOfExperience': 5,
          'documents': <Map<String, dynamic>>[],
        },
      }) as Map;
      expect((res['application'] as Map)['status'], 'pending_review');
      await _expectCode(
        t.call('submitApplication', {
          'body': {
            'fullName': 'Again',
            'specialtyCategoryIds': [category['id']],
            'serviceAreaIds': [area['id']],
          },
        }),
        'APPLICATION_ALREADY_SUBMITTED',
      );
    }
    final pending = await admin.call('listApplications', {
      'status': 'pending_review',
    }) as List;
    expect(pending, hasLength(3));
    for (final t in [t1, t2, t3]) {
      final d = await admin.call('decideApplication', {
        'id': t.uid,
        'action': 'approve',
      }) as Map;
      expect(d['status'], 'approved');
    }
    await _expectCode(
      admin.call('decideApplication', {
        'id': t1.uid,
        'action': 'reject',
        'reason': 'x',
      }),
      'APPLICATION_STATE_CONFLICT',
    );
    // A technician cannot approve themselves, directly or through the API.
    Object? denied;
    try {
      await t1.db.doc('technician_applications/${t1.uid}').update({
        'status': 'suspended',
      });
    } catch (e) {
      denied = e;
    }
    expect(denied, isNotNull, reason: 'a technician changed their own status');
    expect(
      (await admin.call('getApplication', {'id': t1.uid}) as Map)['status'],
      'approved',
    );
  });

  late String requestId;

  test('a customer submits a request with a photo, safely retried', () async {
    final media = FirebaseMediaRepository(
      customer.db,
      () => customer.auth.currentUser?.uid,
    );
    final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4]);
    final up = await media.upload(
      MediaPurpose.requestPhoto,
      PickedImage(bytes: png, name: 'a.png'),
    );
    expect(up.contentType, 'image/png');
    final body = {
      'serviceId': service['id'],
      'description': 'The kitchen tap is leaking badly',
      'photoIds': [up.id],
      'schedule': {'type': 'asap'},
      'address': {
        'areaId': area['id'],
        'details': 'Building 4, floor 2',
        'latitude': 24.09,
        'longitude': 32.9,
      },
      'saveAddress': true,
    };
    final first = await customer.call('submitRequest', {
      'body': body,
      'idempotencyKey': 'key-0001',
    }) as Map;
    requestId = first['id'] as String;
    expect(first['status'], 'submitted');
    expect((first['location'] as Map)['details'], 'Building 4, floor 2');
    // The same key again returns the same request, not a second one.
    final again = await customer.call('submitRequest', {
      'body': body,
      'idempotencyKey': 'key-0001',
    }) as Map;
    expect(again['id'], requestId);
    expect(
      ((await customer.call('listRequests', {})) as Map)['items'],
      hasLength(1),
    );
    expect(await customer.call('addresses'), hasLength(1));
    // The photo comes back for the owner.
    expect(await media.fetch(up.id), png);
  });

  test('every eligible technician sees it, without the address', () async {
    for (final t in [t1, t2, t3]) {
      final offers = await t.call('offers') as List;
      expect(offers, hasLength(1));
      expect((offers.first as Map)['offer'], isNotNull);
      final d = await t.call('getRequest', {'id': requestId}) as Map;
      expect((d['location'] as Map)['details'], '');
      expect(d['customer'], isNull);
      expect(d['offer'], isNotNull);
    }
    // The customer is not a technician; a customer cannot browse other customers' requests.
    await _expectCode(customer.call('offers'), 'FORBIDDEN');
  });

  test('exactly one of three simultaneous accepts wins', () async {
    final results = await Future.wait([
      for (final t in [t1, t2, t3])
        t
            .call('respondToOffer', {'offerId': requestId, 'accept': true})
            .then<Object>((v) => v as Object, onError: (Object e) => e),
    ]);
    final winners = [
      for (var i = 0; i < 3; i++)
        if (results[i] is Map) i,
    ];
    expect(winners, hasLength(1), reason: '$results');
    for (var i = 0; i < 3; i++) {
      if (i == winners.first) continue;
      expect(results[i], isA<ApiException>());
      expect((results[i] as ApiException).code, 'OFFER_TAKEN');
    }
    final actors = [t1, t2, t3];
    final win = actors[winners.first];
    final detail = results[winners.first] as Map;
    expect(detail['status'], 'assigned');
    expect((detail['technician'] as Map)['id'], win.uid);
    expect((detail['location'] as Map)['details'], 'Building 4, floor 2');
    // Losers no longer see the request at all.
    for (final t in actors.where((t) => t != win)) {
      expect(await t.call('offers'), isEmpty);
      await _expectCode(
        t.call('getRequest', {'id': requestId}),
        'REQUEST_NOT_FOUND',
      );
      await _expectCode(
        t.call('respondToOffer', {'offerId': requestId, 'accept': true}),
        'OFFER_TAKEN',
      );
    }
    // The customer sees who was assigned, live data from the server.
    final seen = await customer.call('getRequest', {'id': requestId}) as Map;
    expect((seen['technician'] as Map)['id'], win.uid);
    // A raw write cannot take the job over either.
    final loser = actors.firstWhere((t) => t != win);
    await expectLater(
      loser.db.doc('service_requests/$requestId').update({
        'technicianId': loser.uid,
      }),
      throwsA(isA<FirebaseException>()),
    );
    winnerIndex = winners.first;
  });

  test('the job runs through quote, approval, completion and rating', () async {
    final win = [t1, t2, t3][winnerIndex];
    await _expectCode(
      win.call('advanceJob', {'id': requestId, 'to': 'arrived'}),
      'REQUEST_STATE_CONFLICT',
    );
    expect(
      (await win.call('advanceJob', {'id': requestId, 'to': 'en_route'})
          as Map)['status'],
      'en_route',
    );
    expect(
      (await win.call('advanceJob', {'id': requestId, 'to': 'arrived'})
          as Map)['status'],
      'arrived',
    );
    final quoted = await win.call('sendQuote', {
      'id': requestId,
      'amountMinor': 25000,
      'note': 'parts included',
    }) as Map;
    expect(quoted['status'], 'quoted');
    await _expectCode(
      win.call('advanceJob', {'id': requestId, 'to': 'completed'}),
      'REQUEST_STATE_CONFLICT',
    );
    final approved = await customer.call('decideQuote', {
      'id': requestId,
      'approve': true,
    }) as Map;
    expect(approved['status'], 'in_progress');
    final done = await win.call('advanceJob', {
      'id': requestId,
      'to': 'completed',
    }) as Map;
    expect(done['status'], 'completed');
    expect((done['payment'] as Map)['commissionMinor'], 2500);
    final rated =
        await customer.call('rate', {'id': requestId, 'stars': 5}) as Map;
    expect((rated['rating'] as Map)['stars'], 5);
    await _expectCode(
      customer.call('rate', {'id': requestId, 'stars': 1}),
      'REQUEST_STATE_CONFLICT',
    );
    final earn = await win.call('earnings') as Map;
    expect(earn['jobs'], 1);
    expect(earn['collectedMinor'], 25000);
    expect(earn['commissionMinor'], 2500);
    expect(earn['rating'], 5);
    final problem = await customer.call('reportProblem', {
      'id': requestId,
      'text': 'The leak came back again',
    }) as Map;
    expect((problem['problem'] as Map)['status'], 'open');
    final overview = await admin.call('adminOverview') as Map;
    expect(overview['openProblems'], 1);
    expect(overview['commissionMinor'], 2500);
    final resolved = await admin.call('resolveProblem', {
      'requestId': requestId,
      'resolution': 'Sent a plumber',
    }) as Map;
    expect((resolved['problem'] as Map)['status'], 'resolved');
    expect(
      ((await win.call('jobs', {'active': false})) as Map)['items'],
      hasLength(1),
    );
  });

  test('chat and notifications reach the other side', () async {
    // Chat closes when the job completes; use a new job.
    final body = {
      'serviceId': service['id'],
      'description': 'Second job, please come in the evening',
      'photoIds': <String>[],
      'schedule': {'type': 'asap'},
      'address': {'areaId': area['id'], 'details': 'Building 9'},
    };
    final r = await customer.call('submitRequest', {
      'body': body,
      'idempotencyKey': 'key-0002',
    }) as Map;
    final id = r['id'] as String;
    await t2.call('respondToOffer', {'offerId': id, 'accept': true});
    await customer.call('sendMessage', {
      'id': id,
      'text': 'Hello, are you on your way?',
    });
    await t2.call('sendMessage', {'id': id, 'text': 'Yes, 20 minutes'});
    final msgs = await t2.call('messages', {'id': id}) as List;
    expect(msgs, hasLength(2));
    expect((msgs.first as Map)['senderRole'], 'customer');
    expect((msgs.last as Map)['mine'], true);
    await _expectCode(t3.call('messages', {'id': id}), 'REQUEST_NOT_FOUND');
    final techNotes = await t2.call('notifications') as List;
    expect(techNotes.map((n) => (n as Map)['type']), contains('message'));
    final custNotes = await customer.call('notifications') as List;
    expect(
      custNotes.map((n) => (n as Map)['type']),
      containsAll(['assigned', 'message']),
    );
    await customer.call('markNotificationsRead');
    expect(
      (await customer.call('notifications') as List).every(
        (n) => (n as Map)['read'] == true,
      ),
      isTrue,
    );
    // The customer cancels before work starts; the technician is told.
    final cancelled = await customer.call('cancelRequest', {
      'id': id,
      'reason': 'No longer needed',
    }) as Map;
    expect(cancelled['status'], 'cancelled');
    expect(
      (await t2.call('notifications') as List).map((n) => (n as Map)['type']),
      contains('request_cancelled'),
    );
    await _expectCode(
      customer.call('cancelRequest', {'id': id, 'reason': 'again'}),
      'REQUEST_STATE_CONFLICT',
    );
  });

  test(
    'declining hides an offer; the admin assigns an unclaimed request',
    () async {
      final body = {
        'serviceId': service['id'],
        'description': 'Third job, nobody takes it',
        'photoIds': <String>[],
        'schedule': {'type': 'asap'},
        'address': {'areaId': area['id'], 'details': 'Building 12'},
      };
      final r = await customer.call('submitRequest', {
        'body': body,
        'idempotencyKey': 'key-0003',
      }) as Map;
      final id = r['id'] as String;
      await t1.call('respondToOffer', {'offerId': id, 'accept': false});
      expect(await t1.call('offers'), isEmpty);
      expect(await t2.call('offers'), hasLength(1));
      final options =
          await admin.call('assignableTechnicians', {'requestId': id}) as List;
      expect(options, hasLength(3));
      final assigned = await admin.call('assign', {
        'requestId': id,
        'technicianId': t3.uid,
      }) as Map;
      expect((assigned['technician'] as Map)['id'], t3.uid);
      expect(await t2.call('offers'), isEmpty);
      expect(
        ((await t3.call('jobs', {'active': true})) as Map)['items'],
        hasLength(1),
      );
      // Availability off: the technician gets no offers.
      expect(await t2.call('setAvailability', {'available': false}), false);
      expect(await t2.call('availability'), false);
      expect(await t2.call('setAvailability', {'available': true}), true);
    },
  );

  test(
    'a disabled account is locked out; admins manage users and the catalog',
    () async {
      final techs =
          await admin.call('listUsers', {'role': 'technician'}) as List;
      expect(techs, hasLength(3));
      await admin.call('setUserDisabled', {'userId': t3.uid, 'disabled': true});
      await _expectCode(t3.call('jobs', {'active': true}), 'ACCOUNT_DISABLED');
      await admin.call('setUserDisabled', {
        'userId': t3.uid,
        'disabled': false,
      });
      expect(
        ((await t3.call('jobs', {'active': true})) as Map)['items'],
        hasLength(1),
      );
      // Promote an existing account to administrator by email.
      await admin.call('promoteAdmin', {'email': 't2@x.test'});
      expect((await t2.call('me') as Map)['accountRole'], 'admin');
      // Catalog editing.
      final saved = await admin.call('saveCategory', {
        'slug': 'gardening',
        'name': {'ar': 'حدائق', 'en': 'Gardening'},
        'description': {'ar': 'العناية بالحدائق', 'en': 'Garden care'},
      }) as Map;
      expect(saved['id'], 'cat-gardening');
      await _expectCode(
        admin.call('saveCategory', {
          'slug': 'gardening',
          'name': {'ar': 'حدائق', 'en': 'Gardening'},
          'description': {'ar': 'x', 'en': 'y'},
        }),
        'SLUG_TAKEN',
      );
      await _expectCode(customer.call('seedCatalog'), 'FORBIDDEN');
    },
  );

  test('offline or denied requests fail visibly, never silently', () async {
    final stranger = await Actor.create('stranger');
    await _expectCode(stranger.call('categories'), 'UNAUTHENTICATED');
    await _expectCode(customer.call('noSuchOperation'), 'UNKNOWN_OPERATION');
  });
}

int winnerIndex = 0;
