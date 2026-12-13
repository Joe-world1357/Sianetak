/// Accounts, technician applications and the administrator's tools.
library;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart' as fb;

import '../../features/auth/domain/egypt_phone.dart';
import 'catalog_ops.dart';
import 'ctx.dart';
import 'request_ops.dart';
import 'views.dart';

const _requirements = {
  'minDocuments': 0,
  'maxDocuments': 5,
  'uploadsAvailable': true,
};

Row userJson(Viewer v, [String? technicianStatus]) => {
  'id': v.id,
  'phone': v.doc['phone'],
  'email': v.doc['email'],
  'name': v.doc['name'],
  'role': v.role,
  'accountRole': v.accountRole,
  'roles': switchable.contains(v.accountRole)
      ? [...switchable]
      : [v.accountRole],
  if (v.role == 'technician')
    'technicianStatus': technicianStatus ?? 'not_submitted',
};

class AccountOps {
  AccountOps(this.ctx, this.auth, this.cache, this.requests);
  final Ctx ctx;
  final fb.FirebaseAuth auth;
  final CatalogCache cache;
  final RequestOps requests;

  Future<String> _technicianStatus(String uid) async {
    final a = await ctx.data(ctx.doc('technician_applications/$uid'));
    return (a?['status'] as String?) ?? 'not_submitted';
  }

  String _validName(Object? name) {
    final n = '${name ?? ''}'.trim();
    if (n.length < 2 || n.length > 80) fail('VALIDATION_FAILED');
    return n;
  }

  /// The signed-in account's profile; UNAUTHENTICATED when no profile exists yet.
  Future<Row> me() async {
    final v = await ctx.requireUser();
    return userJson(v, await _technicianStatus(v.id));
  }

  /// Creates the profile for the Firebase Auth account the app just created. Phone numbers
  /// are unique: the phone document is created in the same batch and refused by the rules
  /// if the number is already taken.
  Future<Row> register(Row args) async {
    final role = '${args['role']}';
    if (!switchable.contains(role)) fail('FORBIDDEN', 403);
    final name = _validName(args['name']);
    final phone =
        normalizeEgyptMobile('${args['phone'] ?? ''}') ??
        fail('INVALID_PHONE', 422);
    final email = auth.currentUser?.email?.toLowerCase();
    if (email == null) fail('VALIDATION_FAILED');
    final uid = ctx.uid;
    final doc = {
      'name': name,
      'phone': phone,
      'email': email,
      'role': role,
      'locale': 'ar',
    };
    try {
      await (ctx.db.batch()
            ..set(ctx.doc('users/$uid'), {...doc, ...ctx.stamp(creating: true)})
            ..set(ctx.doc('phones/${phone.replaceFirst('+', '')}'), {
              'uid': uid,
            }))
          .commit();
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied') fail('PHONE_TAKEN', 409);
      rethrow;
    }
    final v = viewerFromDoc(uid, doc);
    return userJson(v, role == 'technician' ? 'not_submitted' : null);
  }

  Future<Row> updateName(Row args) async {
    final name = _validName(args['name']);
    final v = await ctx.requireUser();
    await ctx.doc('users/${v.id}').update({'name': name, ...ctx.stamp()});
    return userJson(
      viewerFromDoc(v.id, {...v.doc, 'name': name}),
      await _technicianStatus(v.id),
    );
  }

  /// Multi-role accounts: a customer or technician account switches the role it acts in.
  Future<Row> switchRole(Row args) async {
    final role = '${args['role']}';
    final v = await ctx.requireUser();
    if (!switchable.contains(v.accountRole) || !switchable.contains(role)) {
      fail('FORBIDDEN', 403);
    }
    final actingAs = role == v.accountRole ? null : role;
    await ctx.doc('users/${v.id}').update({
      'actingAs': actingAs,
      ...ctx.stamp(),
    });
    final nv = viewerFromDoc(v.id, {...v.doc, 'actingAs': actingAs});
    return userJson(nv, await _technicianStatus(v.id));
  }

  /// Admin: every account of a role, newest first.
  Future<List<Row>> listUsers(Row args) async {
    await ctx.requireUser(['admin']);
    final role = '${args['role'] ?? 'customer'}';
    final snap = await ctx.query(
      ctx.db.collection('users').where('role', isEqualTo: role),
    );
    final rows = [
      for (final d in snap.docs)
        {
          'id': d.id,
          'name': d.data()['name'],
          'phone': d.data()['phone'],
          'email': d.data()['email'],
          'role': d.data()['role'],
          'disabled': d.data()['disabled'] == true,
          'createdAt': parseTime(d.data()['createdAt'])?.toIso8601String(),
        },
    ]..sort((a, b) => '${b['createdAt']}'.compareTo('${a['createdAt']}'));
    return rows;
  }

  /// Admin: disables or re-enables an account. A disabled account is refused by every rule.
  Future<Row> setUserDisabled(Row args) async {
    final admin = await ctx.requireUser(['admin']);
    final id = '${args['userId']}';
    if (id == admin.id) fail('FORBIDDEN', 403);
    final ref = ctx.doc('users/$id');
    final u = await ctx.data(ref);
    if (u == null) fail('NOT_FOUND', 404);
    if (u['role'] == 'admin') fail('FORBIDDEN', 403);
    final disabled = args['disabled'] == true;
    await ref.update({'disabled': disabled, ...ctx.stamp()});
    return {'id': id, 'disabled': disabled};
  }

  /// Admin: gives an existing account (found by email) the administrator role.
  Future<Row> promoteAdmin(Row args) async {
    await ctx.requireUser(['admin']);
    final email = '${args['email'] ?? ''}'.trim().toLowerCase();
    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
      fail('INVALID_EMAIL', 422);
    }
    final snap = await ctx.query(
      ctx.db.collection('users').where('email', isEqualTo: email).limit(1),
    );
    if (snap.docs.isEmpty) fail('USER_NOT_FOUND', 404);
    final d = snap.docs.first;
    if (d.data()['role'] == 'admin') fail('ALREADY_ADMIN', 409);
    await d.reference.update({'role': 'admin', ...ctx.stamp()});
    return {'id': d.id, 'email': email};
  }
}

class TechnicianOps {
  TechnicianOps(this.ctx, this.cache);
  final Ctx ctx;
  final CatalogCache cache;

  Row applicationJson(Catalog cat, Row a) => {
    'id': a['id'],
    'status': a['status'],
    'fullName': a['fullName'],
    'yearsOfExperience': a['yearsOfExperience'],
    'bio': a['bio'],
    'specialties': [
      for (final id in (a['specialtyIds'] as List<dynamic>))
        if (cat.categories[id] case final c?)
          {'id': c['id'], 'slug': c['slug'], 'name': c['name']},
    ],
    'serviceAreas': [
      for (final id in (a['areaIds'] as List<dynamic>))
        if (cat.areas.containsKey(id)) cat.area(id as String),
    ],
    'documents': [
      for (final d in (a['documents'] as List<dynamic>? ?? const []))
        {
          'id': (d as Map)['mediaId'],
          'kind': d['kind'],
          'contentType': d['contentType'],
          'byteSize': d['byteSize'],
        },
    ],
    'submittedAt': a['submittedAt'],
    'reviewedAt': a['reviewedAt'],
    'decisionReason': a['decisionReason'],
    'canResubmit': a['status'] == 'rejected',
    'eligibleForWork': a['status'] == 'approved',
  };

  Future<Row> ownApplication() async {
    await ctx.requireUser(['technician']);
    final s = await ctx.get(ctx.doc('technician_applications/${ctx.uid}'));
    final cat = await cache.load();
    return {
      'application': s.exists
          ? applicationJson(cat, {...s.data()!, 'id': s.id})
          : null,
      'requirements': _requirements,
    };
  }

  Future<Row> submitApplication(Row args) async {
    final body = Map<String, dynamic>.from((args['body'] ?? args) as Map);
    final cat = await cache.load();
    final fullName = '${body['fullName'] ?? ''}'.trim();
    final specialties = [
      for (final s
          in (body['specialtyCategoryIds'] as List<dynamic>? ?? const []))
        '$s',
    ];
    final areaIds = [
      for (final s in (body['serviceAreaIds'] as List<dynamic>? ?? const []))
        '$s',
    ];
    if (fullName.length < 3 ||
        fullName.length > 80 ||
        specialties.isEmpty ||
        areaIds.isEmpty) {
      fail('VALIDATION_FAILED');
    }
    if (specialties.any((id) => !cat.categories.containsKey(id))) {
      fail('CATEGORY_NOT_AVAILABLE', 422);
    }
    if (areaIds.any((id) => !cat.areas.containsKey(id))) {
      fail('AREA_NOT_AVAILABLE', 422);
    }
    final documents = <Row>[];
    for (final d in (body['documents'] as List<dynamic>? ?? const [])) {
      final m = Map<String, dynamic>.from(d as Map);
      final media = await ctx.get(ctx.doc('media/${m['mediaId']}'));
      final md = media.data();
      if (md == null ||
          md['ownerId'] != ctx.uid ||
          md['purpose'] != 'technician_document') {
        fail('MEDIA_INVALID', 422);
      }
      documents.add({
        'mediaId': '${m['mediaId']}',
        'kind': '${m['kind'] ?? 'other'}',
        'contentType': md['contentType'],
        'byteSize': md['byteSize'],
      });
    }
    if (documents.length > 5) fail('MEDIA_TOO_MANY', 422);
    final years = (body['yearsOfExperience'] as num?)?.toInt();
    if (years != null && (years < 0 || years > 60)) fail('VALIDATION_FAILED');
    final bioRaw = body['bio'];
    final bio = bioRaw == null
        ? null
        : '$bioRaw'.trim().substring(0, '$bioRaw'.trim().length.clamp(0, 500));

    final me = await ctx.requireUser(['technician']);
    final ref = ctx.doc('technician_applications/${me.id}');
    final existing = await ctx.get(ref);
    final prev = existing.data();
    if (prev != null && prev['status'] != 'rejected') {
      fail('APPLICATION_ALREADY_SUBMITTED', 409);
    }
    final now = ctx.iso();
    final history = [
      ...((prev?['history'] as List<dynamic>?) ?? const []),
      {'action': prev != null ? 'resubmitted' : 'submitted', 'at': now},
    ];
    final fields = <String, dynamic>{
      'status': 'pending_review',
      'fullName': fullName,
      'yearsOfExperience': years,
      'bio': bio,
      'specialtyIds': specialties,
      'areaIds': areaIds,
      'documents': documents,
      'submittedAt': now,
      'reviewedAt': null,
      'decisionReason': null,
      'history': history,
      ...ctx.stamp(creating: prev == null),
    };
    if (prev == null) {
      await ref.set({'userId': me.id, 'available': true, ...fields});
    } else {
      await ref.update(fields);
    }
    final stored = (await ctx.get(ref)).data()!;
    return {
      'application': applicationJson(cat, {...stored, 'id': me.id}),
    };
  }

  Future<List<Row>> serviceAreas() async {
    final cat = await cache.load();
    return [
      for (final a in cat.areas.values)
        if (a['active'] != false) cat.area(a['id'] as String),
    ];
  }
}

class AdminOps {
  AdminOps(this.ctx, this.cache, this.techs, this.requests);
  final Ctx ctx;
  final CatalogCache cache;
  final TechnicianOps techs;
  final RequestOps requests;

  Future<List<Row>> listApplications(Row args) async {
    await ctx.requireUser(['admin']);
    final snap = await ctx.query(
      ctx.db
          .collection('technician_applications')
          .where('status', isEqualTo: '${args['status']}'),
    );
    final rows = [for (final d in snap.docs) d.data()]
      ..sort((a, b) => '${b['submittedAt']}'.compareTo('${a['submittedAt']}'));
    return [
      for (final a in rows)
        {
          'id': a['userId'],
          'status': a['status'],
          'fullName': a['fullName'],
          'specialtyCount': (a['specialtyIds'] as List).length,
          'areaCount': (a['areaIds'] as List).length,
          'documentCount': (a['documents'] as List).length,
          'submittedAt': a['submittedAt'],
        },
    ];
  }

  Future<Row> _review(Row a) async {
    final cat = await cache.load();
    final u = await ctx.data(ctx.doc('users/${a['userId']}')) ?? {};
    return {
      ...techs.applicationJson(cat, a),
      'applicant': {
        'phone': u['phone'],
        'accountName': u['name'],
        'email': u['email'],
      },
      'history': a['history'] ?? const [],
    };
  }

  Future<Row> getApplication(Row args) async {
    await ctx.requireUser(['admin']);
    final s = await ctx.get(ctx.doc('technician_applications/${args['id']}'));
    if (!s.exists) fail('APPLICATION_NOT_FOUND', 404);
    return _review({...s.data()!, 'id': s.id});
  }

  /// Verify (approve), reject or suspend a technician; reasons are required to reject/suspend.
  Future<Row> decideApplication(Row args) async {
    final action = '${args['action']}';
    final text = '${args['reason'] ?? ''}'.trim();
    final id = '${args['id']}';
    late Row updated;
    await ctx.transact((tx) async {
      final me = await ctx.requireUser(['admin'], tx);
      final ref = ctx.doc('technician_applications/$id');
      final s = await tx.get(ref);
      if (!s.exists) fail('APPLICATION_NOT_FOUND', 404);
      final a = {...s.data()!, 'id': s.id};
      if (a['userId'] == me.id) fail('CANNOT_REVIEW_OWN_APPLICATION', 403);
      final from = a['status'];
      final to = switch (action) {
        'approve' when from == 'pending_review' || from == 'suspended' =>
          'approved',
        'reject' when from == 'pending_review' => 'rejected',
        'suspend' when from == 'approved' => 'suspended',
        _ => fail('APPLICATION_STATE_CONFLICT', 409),
      };
      if (action != 'approve' && text.isEmpty) fail('VALIDATION_FAILED');
      final now = ctx.iso();
      final history = [
        ...((a['history'] as List<dynamic>?) ?? const []),
        {'action': to, 'at': now, if (text.isNotEmpty) 'reason': text},
      ];
      final upd = {
        'status': to,
        'reviewedAt': now,
        'decisionReason': action == 'approve' ? null : text,
        'history': history,
      };
      tx.update(ref, {...upd, ...ctx.stamp()});
      ctx.notify(
        tx,
        a['userId'] as String,
        'technician',
        'application_$to',
        applicationId: id,
      );
      updated = {...a, ...upd};
    });
    return _review(updated);
  }

  Future<Row> overview() async {
    await ctx.requireUser(['admin']);
    final results = await Future.wait([
      ctx.query(ctx.db.collection('service_requests')),
      ctx.query(ctx.db.collection('technician_applications')),
    ]);
    final counts = <String, int>{};
    var commission = 0;
    var openProblems = 0;
    for (final d in results[0].docs) {
      final r = requestRow(d);
      final s = displayStatus(ctx, r);
      counts[s] = (counts[s] ?? 0) + 1;
      final p = r['payment'];
      if (p is Map) commission += (p['commissionMinor'] as num).toInt();
      final pr = r['problem'];
      if (pr is Map && pr['status'] == 'open') openProblems++;
    }
    int apps(String s) =>
        results[1].docs.where((d) => d.data()['status'] == s).length;
    return {
      'statusCounts': counts,
      'pendingApplications': apps('pending_review'),
      'approvedTechnicians': apps('approved'),
      'commissionMinor': commission,
      'openProblems': openProblems,
    };
  }

  Future<List<Row>> requestsList(Row args) async {
    await ctx.requireUser(['admin']);
    final statuses = {
      for (final s in (args['statuses'] as List<dynamic>? ?? const [])) '$s',
    };
    final cat = await cache.load();
    final snap = await ctx.query(ctx.db.collection('service_requests'));
    final rows = [for (final d in snap.docs) requestRow(d)]
      ..sort((a, b) => '${b['submittedAt']}'.compareTo('${a['submittedAt']}'));
    return [
      for (final r in rows.take(500))
        if ((statuses.isEmpty || statuses.contains(displayStatus(ctx, r))) &&
            (args['openProblems'] != true ||
                (r['problem'] is Map &&
                    (r['problem'] as Map)['status'] == 'open')) &&
            cat.services.containsKey(r['serviceId']))
          summary(ctx, cat, r),
    ];
  }

  Future<Row> resolveProblem(Row args) async {
    final resolution = '${args['resolution'] ?? ''}'.trim();
    if (resolution.length < 5 || resolution.length > 500) {
      fail('VALIDATION_FAILED');
    }
    final me = await ctx.requireUser(['admin']);
    final id = '${args['requestId']}';
    await ctx.transact((tx) async {
      final ref = ctx.doc('service_requests/$id');
      final s = await tx.get(ref);
      if (!s.exists) fail('REQUEST_NOT_FOUND', 404);
      final r = requestRow(s);
      final p = r['problem'];
      if (p is! Map || p['status'] != 'open') {
        fail('REQUEST_STATE_CONFLICT', 409);
      }
      tx.update(ref, {
        'problem': {
          ...Map<String, dynamic>.from(p),
          'status': 'resolved',
          'resolution': resolution,
          'resolvedAt': ctx.iso(),
        },
        'updatedAt': FieldValue.serverTimestamp(),
      });
      ctx.notify(
        tx,
        r['customerId'] as String,
        'customer',
        'problem_resolved',
        requestId: id,
        reference: r['reference'] as String?,
      );
      if (r['technicianId'] != null) {
        ctx.notify(
          tx,
          r['technicianId'] as String,
          'technician',
          'problem_resolved',
          requestId: id,
          reference: r['reference'] as String?,
        );
      }
    });
    final snap = await ctx.get(ctx.doc('service_requests/$id'));
    return loadDetail(ctx, await cache.load(), requestRow(snap), me);
  }

  /// Approved, available technicians covering the request's category and area.
  Future<List<Row>> _eligible(Row r) async {
    final snap = await ctx.query(
      ctx.db
          .collection('technician_applications')
          .where('specialtyIds', arrayContains: r['categoryId']),
    );
    return [
      for (final d in snap.docs)
        if (d.data()['status'] == 'approved' &&
            d.data()['available'] != false &&
            d.data()['userId'] != r['customerId'] &&
            (d.data()['areaIds'] as List).contains(r['areaId']))
          d.data(),
    ];
  }

  Future<List<Row>> assignableTechnicians(Row args) async {
    await ctx.requireUser(['admin']);
    final s = await ctx.get(ctx.doc('service_requests/${args['requestId']}'));
    if (!s.exists) fail('REQUEST_NOT_FOUND', 404);
    final eligible = await _eligible(requestRow(s));
    final out = <Row>[];
    for (final a in eligible) {
      final id = a['userId'] as String;
      final u = await ctx.data(ctx.doc('users/$id')) ?? {};
      final rating = await ratingOf(ctx, id);
      out.add({
        'id': id,
        'name': a['fullName'] ?? u['name'] ?? '',
        'phone': u['phone'],
        'rating': ?rating.average,
        'ratingCount': rating.count,
      });
    }
    return out;
  }

  /// Operations fallback: assign a request nobody accepted to an eligible technician.
  Future<Row> assign(Row args) async {
    final me = await ctx.requireUser(['admin']);
    final techId = '${args['technicianId']}';
    final id = '${args['requestId']}';
    final eligible = await _eligible(
      requestRow(await ctx.get(ctx.doc('service_requests/$id'))),
    );
    if (!eligible.any((a) => a['userId'] == techId)) {
      fail('TECHNICIAN_NOT_ELIGIBLE', 422);
    }
    final tech = await ctx.data(ctx.doc('users/$techId')) ?? {};
    await ctx.transact((tx) async {
      final ref = ctx.doc('service_requests/$id');
      final s = await tx.get(ref);
      if (!s.exists) fail('REQUEST_NOT_FOUND', 404);
      final r = requestRow(s);
      if (r['status'] != 'submitted' || r['technicianId'] != null) {
        fail('REQUEST_STATE_CONFLICT', 409);
      }
      tx.update(ref, {
        'status': 'assigned',
        'technicianId': techId,
        'technicianName': tech['name'] ?? '',
        'technicianPhone': tech['phone'] ?? '',
        'timeline': [...timelineOf(r), timelineEntry(ctx, 'assigned', 'admin')],
        'assignedAt': ctx.iso(),
        ...ctx.stamp(),
      });
      ctx.notify(
        tx,
        techId,
        'technician',
        'assigned_by_admin',
        requestId: id,
        reference: r['reference'] as String?,
      );
      ctx.notify(
        tx,
        r['customerId'] as String,
        'customer',
        'assigned',
        requestId: id,
        reference: r['reference'] as String?,
      );
    });
    final snap = await ctx.get(ctx.doc('service_requests/$id'));
    return loadDetail(ctx, await cache.load(), requestRow(snap), me);
  }
}
