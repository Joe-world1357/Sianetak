/// Customer requests, chat and notifications.
library;

import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';

import 'catalog_ops.dart';
import 'ctx.dart';
import 'views.dart';

const _alphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
final _rng = Random.secure();

String newReference(DateTime now) {
  String two(int v) => v.toString().padLeft(2, '0');
  final code = List.generate(
    5,
    (_) => _alphabet[_rng.nextInt(_alphabet.length)],
  ).join();
  return 'SN-${two(now.year % 100)}${two(now.month)}${two(now.day)}-$code';
}

class RequestOps {
  RequestOps(this.ctx, this.cache, this.catalog);
  final Ctx ctx;
  final CatalogCache cache;
  final CatalogOps catalog;

  /// Bookable local windows from today through [AppRules.scheduleDaysAhead], after the lead.
  List<Row> slots() {
    final now = DateTime.now();
    final earliest = now.add(
      const Duration(minutes: AppRules.scheduleLeadMinutes),
    );
    return [
      for (var d = 0; d <= AppRules.scheduleDaysAhead; d++)
        for (final (from, to) in AppRules.slotWindows)
          if (DateTime(now.year, now.month, now.day + d, 0, from)
              case final start when !start.isBefore(earliest))
            {
              'from': start.toUtc().toIso8601String(),
              'to': DateTime(
                now.year,
                now.month,
                now.day + d,
                0,
                to,
              ).toUtc().toIso8601String(),
            },
    ];
  }

  Future<Row> requestOptions() async {
    await ctx.requireUser();
    return {
      'description': {'minLength': 10, 'maxLength': 1000},
      'photos': {
        'max': AppRules.maxPhotos,
        'maxBytes': AppRules.maxPhotoBytes,
        'uploadsAvailable': true,
      },
      'schedule': {'asapAvailable': true, 'slots': slots()},
      'fees': {'inspectionFee': null},
      'areas': await catalog.areas(),
    };
  }

  Row _addressJson(Catalog cat, String id, Row a) => {
    'id': id,
    'label': a['label'],
    'area': cat.area(a['areaId'] as String),
    'details': a['details'],
    'landmark': a['landmark'],
    if (a['lat'] is num)
      'location': {'latitude': a['lat'], 'longitude': a['lng']},
  };

  Future<List<Row>> addresses() async {
    await ctx.requireUser(['customer']);
    final cat = await cache.load();
    final snap = await ctx.query(
      ctx.db.collection('addresses').where('userId', isEqualTo: ctx.uid),
    );
    return [
      for (final d in snap.docs)
        if (cat.areas.containsKey(d.data()['areaId']))
          _addressJson(cat, d.id, d.data()),
    ];
  }

  Future<void> deleteAddress(Row args) async {
    await ctx.requireUser(['customer']);
    final ref = ctx.doc('addresses/${args['id']}');
    final s = await ctx.get(ref);
    if (!s.exists || s.data()!['userId'] != ctx.uid) {
      fail('ADDRESS_NOT_FOUND', 404);
    }
    await ref.delete();
  }

  /// Creates the request, its private address and the photo links in one transaction. The
  /// idempotency key is the request id, so retrying the same submission returns the original.
  Future<Row> submitRequest(Row args) async {
    final body = Map<String, dynamic>.from(args['body'] as Map? ?? {});
    final key = '${args['idempotencyKey'] ?? ''}';
    if (key.isEmpty || key.length > 100 || key.contains('/')) {
      fail('VALIDATION_FAILED');
    }
    final cat = await cache.load();
    final service = cat.services['${body['serviceId']}'];
    if (service == null || service['active'] == false) {
      fail('SERVICE_NOT_AVAILABLE', 422);
    }
    final description = '${body['description'] ?? ''}'.trim();
    if (description.length < 10 || description.length > 1000) {
      fail('VALIDATION_FAILED');
    }
    final photoIds = [
      for (final p in (body['photoIds'] as List<dynamic>? ?? const [])) '$p',
    ];
    if (photoIds.length > AppRules.maxPhotos) fail('MEDIA_TOO_MANY', 422);
    if (photoIds.toSet().length != photoIds.length) fail('MEDIA_INVALID', 422);
    final schedule = Map<String, dynamic>.from(body['schedule'] as Map? ?? {});
    if (schedule['type'] == 'scheduled') {
      final from = DateTime.tryParse('${schedule['from']}');
      if (from == null || from.isBefore(ctx.now())) fail('INVALID_SCHEDULE');
    } else if (schedule['type'] != 'asap') {
      fail('VALIDATION_FAILED');
    }

    final me = await ctx.requireUser(['customer']);
    final reqRef = ctx.doc('service_requests/$key');
    final existing = await ctx.get(reqRef);
    if (existing.exists) {
      // A retry of a submission that already went through.
      final r = requestRow(existing);
      if (r['customerId'] != me.id) fail('VALIDATION_FAILED');
      return loadDetail(ctx, cat, r, me);
    }
    final open = await ctx.query(
      ctx.db
          .collection('service_requests')
          .where('customerId', isEqualTo: me.id)
          .where('isOpen', isEqualTo: true),
    );
    if (open.size >= AppRules.maxOpenRequests) {
      fail('TOO_MANY_OPEN_REQUESTS', 409);
    }

    Row address;
    final addressId = body['addressId'] as String?;
    if (addressId != null) {
      final a = await ctx.data(ctx.doc('addresses/$addressId'));
      if (a == null || a['userId'] != me.id) fail('ADDRESS_NOT_FOUND', 404);
      address = a;
    } else if (body['address'] is Map) {
      final a = Map<String, dynamic>.from(body['address'] as Map);
      if (!cat.areas.containsKey('${a['areaId']}')) {
        fail('AREA_NOT_AVAILABLE', 422);
      }
      if ('${a['details'] ?? ''}'.trim().length < 5) fail('VALIDATION_FAILED');
      address = {
        'areaId': a['areaId'],
        'details': '${a['details']}'.trim(),
        'landmark': a['landmark'],
        'label': a['label'],
        'lat': a['latitude'],
        'lng': a['longitude'],
      };
    } else {
      fail('LOCATION_REQUIRED');
    }
    if (!cat.areas.containsKey(address['areaId'])) {
      fail('AREA_NOT_AVAILABLE', 422);
    }
    final lat = address['lat'];
    final lng = address['lng'];
    if (lat is num && lng is num && (lat.abs() > 90 || lng.abs() > 180)) {
      fail('VALIDATION_FAILED');
    }
    for (final id in photoIds) {
      final m = await ctx.get(ctx.doc('media/$id'));
      final d = m.data();
      if (d == null ||
          d['ownerId'] != me.id ||
          d['purpose'] != 'request_photo' ||
          d['requestId'] != null) {
        fail('MEDIA_INVALID', 422);
      }
    }

    final now = ctx.now();
    final row = <String, dynamic>{
      'reference': newReference(now),
      'customerId': me.id,
      'customerName': me.name,
      'serviceId': service['id'],
      'categoryId': service['categoryId'],
      'description': description,
      'photoIds': photoIds,
      'areaId': address['areaId'],
      'schedule': schedule,
      'status': 'submitted',
      'isOpen': true,
      'submittedAt': ctx.iso(now),
      'submittedTs': FieldValue.serverTimestamp(),
      'technicianId': null,
      'timeline': [
        {'status': 'submitted', 'at': ctx.iso(now)},
      ],
      ...ctx.stamp(creating: true),
    };
    final priv = <String, dynamic>{
      'details': address['details'],
      'landmark': address['landmark'],
      'lat': address['lat'],
      'lng': address['lng'],
      'customerPhone': me.phone,
      'createdAt': FieldValue.serverTimestamp(),
    };
    final batch = ctx.db.batch()
      ..set(reqRef, row)
      ..set(ctx.doc('service_requests/$key/private/location'), priv);
    if (body['saveAddress'] == true && addressId == null) {
      batch.set(ctx.db.collection('addresses').doc(), {
        'userId': me.id,
        'areaId': address['areaId'],
        'details': address['details'],
        'landmark': address['landmark'],
        'label': address['label'],
        'lat': address['lat'],
        'lng': address['lng'],
        'createdAt': FieldValue.serverTimestamp(),
      });
    }
    for (final id in photoIds) {
      batch.update(ctx.doc('media/$id'), {'requestId': key});
    }
    await batch.commit();
    final stored = await ctx.get(reqRef);
    return loadDetail(ctx, cat, requestRow(stored), me);
  }

  Future<Row> listRequests(Row args) async {
    await ctx.requireUser(['customer']);
    final cat = await cache.load();
    final snap = await ctx.query(
      ctx.db
          .collection('service_requests')
          .where('customerId', isEqualTo: ctx.uid),
    );
    final rows = [for (final d in snap.docs) requestRow(d)]
      ..sort((a, b) => '${b['submittedAt']}'.compareTo('${a['submittedAt']}'));
    return {
      'items': [for (final r in rows) summary(ctx, cat, r)],
      'nextCursor': null,
    };
  }

  /// Loads request [id] if [me] may see it: owner, assigned technician, admin, or an approved
  /// technician looking at a still-open request.
  Future<Row> visibleRequest(String id, Viewer me) async {
    Doc snap;
    try {
      snap = await ctx.get(ctx.doc('service_requests/$id'));
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied') fail('REQUEST_NOT_FOUND', 404);
      rethrow;
    }
    if (!snap.exists) fail('REQUEST_NOT_FOUND', 404);
    final r = requestRow(snap);
    final open =
        r['status'] == 'submitted' && offerExpiry(r).isAfter(ctx.now());
    final ok =
        me.role == 'admin' ||
        (me.role == 'customer' && r['customerId'] == me.id) ||
        (me.role == 'technician' && (r['technicianId'] == me.id || open));
    if (!ok) fail('REQUEST_NOT_FOUND', 404);
    return r;
  }

  Future<Row> getRequest(Row args) async {
    final me = await ctx.requireUser();
    final r = await visibleRequest('${args['id']}', me);
    return loadDetail(ctx, await cache.load(), r, me);
  }

  /// Reads request [id] inside [tx] and checks the actor may touch it.
  Future<(DocRef, Row)> txRequest(Transaction tx, Viewer me, String id) async {
    final ref = ctx.doc('service_requests/$id');
    final s = await tx.get(ref);
    if (!s.exists) fail('REQUEST_NOT_FOUND', 404);
    final r = requestRow(s);
    final allowed =
        me.role == 'admin' ||
        r['customerId'] == me.id ||
        r['technicianId'] == me.id;
    if (!allowed) fail('REQUEST_NOT_FOUND', 404);
    return (ref, r);
  }

  Future<Row> _finish(String id, Viewer me) async => loadDetail(
    ctx,
    await cache.load(),
    requestRow(await ctx.get(ctx.doc('service_requests/$id'))),
    me,
  );

  /// The customer (or an admin) cancels before work starts.
  Future<Row> cancelRequest(Row args) async {
    final me = await ctx.requireUser(['customer', 'admin']);
    final reason = '${args['reason'] ?? ''}'.trim();
    final id = '${args['id']}';
    await ctx.transact((tx) async {
      final (ref, r) = await txRequest(tx, me, id);
      if (me.role == 'customer' && r['customerId'] != me.id) {
        fail('REQUEST_NOT_FOUND', 404);
      }
      if (!cancellable.contains(r['status'])) {
        fail('REQUEST_STATE_CONFLICT', 409);
      }
      if (reason.isEmpty) fail('VALIDATION_FAILED');
      final timeline = [
        ...timelineOf(r),
        timelineEntry(
          ctx,
          'cancelled',
          me.role == 'admin' ? 'admin' : 'customer',
        ),
      ];
      tx.update(ref, {
        'status': 'cancelled',
        'isOpen': false,
        'cancelReason': reason,
        'timeline': timeline,
        ...ctx.stamp(),
      });
      final tech = r['technicianId'] as String?;
      if (tech != null) {
        ctx.notify(
          tx,
          tech,
          'technician',
          'request_cancelled',
          requestId: id,
          reference: r['reference'] as String?,
        );
      }
      if (me.role == 'admin') {
        ctx.notify(
          tx,
          r['customerId'] as String,
          'customer',
          'request_cancelled',
          requestId: id,
          reference: r['reference'] as String?,
        );
      }
    });
    return _finish(id, me);
  }

  Future<Row> decideQuote(Row args) async {
    final me = await ctx.requireUser(['customer']);
    final approve = args['approve'] == true;
    final id = '${args['id']}';
    await ctx.transact((tx) async {
      final (ref, r) = await txRequest(tx, me, id);
      if (r['customerId'] != me.id) fail('REQUEST_NOT_FOUND', 404);
      if (r['status'] != 'quoted' || r['quote'] == null) {
        fail('REQUEST_STATE_CONFLICT', 409);
      }
      final to = approve ? 'in_progress' : 'quote_rejected';
      final quote = {
        ...Map<String, dynamic>.from(r['quote'] as Map),
        'status': approve ? 'approved' : 'rejected',
      };
      tx.update(ref, {
        'status': to,
        'quote': quote,
        'timeline': [...timelineOf(r), timelineEntry(ctx, to)],
        ...ctx.stamp(),
      });
      ctx.notify(
        tx,
        r['technicianId'] as String,
        'technician',
        approve ? 'quote_approved' : 'quote_rejected',
        requestId: id,
        reference: r['reference'] as String?,
      );
    });
    return _finish(id, me);
  }

  Future<Row> rate(Row args) async {
    final me = await ctx.requireUser(['customer']);
    final stars = (args['stars'] as num?)?.toInt() ?? 0;
    if (stars < 1 || stars > 5) fail('VALIDATION_FAILED');
    final comment = '${args['comment'] ?? ''}'.trim();
    final id = '${args['id']}';
    await ctx.transact((tx) async {
      final (ref, r) = await txRequest(tx, me, id);
      if (r['customerId'] != me.id) fail('REQUEST_NOT_FOUND', 404);
      if (r['status'] != 'completed' || r['rating'] != null) {
        fail('REQUEST_STATE_CONFLICT', 409);
      }
      tx.update(ref, {
        'rating': {
          'stars': stars,
          if (comment.isNotEmpty) 'comment': comment,
          'at': ctx.iso(),
        },
        'updatedAt': FieldValue.serverTimestamp(),
      });
      tx.set(ctx.doc('reviews/$id'), {
        'requestId': id,
        'technicianId': r['technicianId'],
        'customerId': me.id,
        'stars': stars,
        'createdAt': FieldValue.serverTimestamp(),
      });
      ctx.notify(
        tx,
        r['technicianId'] as String,
        'technician',
        'rated',
        requestId: id,
        reference: r['reference'] as String?,
      );
    });
    return _finish(id, me);
  }

  /// A customer reports a problem with a completed job, once per request.
  Future<Row> reportProblem(Row args) async {
    final me = await ctx.requireUser(['customer']);
    final text = '${args['text'] ?? ''}'.trim();
    if (text.length < 10 || text.length > 500) fail('VALIDATION_FAILED');
    final id = '${args['id']}';
    await ctx.transact((tx) async {
      final (ref, r) = await txRequest(tx, me, id);
      if (r['customerId'] != me.id) fail('REQUEST_NOT_FOUND', 404);
      if (r['status'] != 'completed' || r['problem'] != null) {
        fail('REQUEST_STATE_CONFLICT', 409);
      }
      tx.update(ref, {
        'problem': {'text': text, 'status': 'open', 'at': ctx.iso()},
        'updatedAt': FieldValue.serverTimestamp(),
      });
      ctx.notify(
        tx,
        r['technicianId'] as String,
        'technician',
        'problem_reported',
        requestId: id,
        reference: r['reference'] as String?,
      );
    });
    return _finish(id, me);
  }

  // ---- Chat -----------------------------------------------------------------------------

  bool _chatVisible(Viewer me, Row r) =>
      me.role == 'admin' ||
      (r['technicianId'] != null &&
          (r['customerId'] == me.id || r['technicianId'] == me.id));

  Future<List<Row>> messages(Row args) async {
    final me = await ctx.requireUser();
    final r = await visibleRequest('${args['id']}', me);
    if (!_chatVisible(me, r)) fail('FORBIDDEN', 403);
    final snap = await ctx.query(
      ctx.db.collection('service_requests/${r['id']}/messages').orderBy('at'),
    );
    return [
      for (final d in snap.docs)
        {
          'id': d.id,
          'text': d.data()['text'],
          'at': d.data()['at'],
          'senderId': d.data()['senderId'],
          'senderRole': d.data()['senderId'] == r['customerId']
              ? 'customer'
              : d.data()['senderId'] == r['technicianId']
              ? 'technician'
              : 'admin',
          'mine': d.data()['senderId'] == me.id,
        },
    ];
  }

  Future<void> sendMessage(Row args) async {
    final me = await ctx.requireUser(['customer', 'technician']);
    final text = '${args['text'] ?? ''}'.trim();
    if (text.isEmpty || text.length > 1000) fail('VALIDATION_FAILED');
    final id = '${args['id']}';
    final snap = await ctx.get(ctx.doc('service_requests/$id'));
    if (!snap.exists) fail('REQUEST_NOT_FOUND', 404);
    final r = requestRow(snap);
    if (r['customerId'] != me.id && r['technicianId'] != me.id) {
      fail('REQUEST_NOT_FOUND', 404);
    }
    if (!_chatVisible(me, r) || finalStatuses.contains(r['status'])) {
      fail('FORBIDDEN', 403);
    }
    final fromCustomer = me.id == r['customerId'];
    final other =
        (fromCustomer ? r['technicianId'] : r['customerId']) as String;
    final batch = ctx.db.batch()
      ..set(ctx.db.collection('service_requests/$id/messages').doc(), {
        'senderId': me.id,
        'text': text,
        'at': ctx.iso(),
      })
      // Touching the request wakes the other side's live listener.
      ..update(ctx.doc('service_requests/$id'), {
        'lastMessageAt': ctx.iso(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    ctx.notify(
      batch,
      other,
      fromCustomer ? 'technician' : 'customer',
      'message',
      requestId: id,
      reference: r['reference'] as String?,
    );
    await batch.commit();
  }

  // ---- Notifications --------------------------------------------------------------------

  Future<List<Row>> notifications() async {
    final me = await ctx.requireUser();
    final snap = await ctx.query(
      ctx.db.collection('notifications').where('userId', isEqualTo: me.id),
    );
    final rows =
        [
              for (final d in snap.docs) {...d.data(), 'id': d.id},
            ]
            .where((n) => n['audience'] == null || n['audience'] == me.role)
            .toList()
          ..sort((a, b) => '${b['at']}'.compareTo('${a['at']}'));
    return [
      for (final n in rows.take(100))
        {
          'id': n['id'],
          'type': n['type'],
          'at': n['at'],
          'read': n['read'] == true,
          'requestId': n['requestId'],
          'reference': n['reference'],
          'applicationId': n['applicationId'],
        },
    ];
  }

  Future<void> markAllRead() async {
    final me = await ctx.requireUser();
    final snap = await ctx.query(
      ctx.db
          .collection('notifications')
          .where('userId', isEqualTo: me.id)
          .where('read', isEqualTo: false),
    );
    if (snap.docs.isEmpty) return;
    final batch = ctx.db.batch();
    for (final d in snap.docs) {
      batch.update(d.reference, {'read': true});
    }
    await batch.commit();
  }
}
