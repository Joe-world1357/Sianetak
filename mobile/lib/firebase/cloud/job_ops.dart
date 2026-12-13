/// The technician's side: the live feed of open requests, atomic acceptance, job progress.
library;

import 'package:cloud_firestore/cloud_firestore.dart';

import 'catalog_ops.dart';
import 'ctx.dart';
import 'request_ops.dart';
import 'views.dart';

class JobOps {
  JobOps(this.ctx, this.cache, this.requests);
  final Ctx ctx;
  final CatalogCache cache;
  final RequestOps requests;

  /// A technician whose application an administrator approved (and has not suspended).
  Future<(Viewer, Row)> requireApproved([Transaction? tx]) async {
    final me = await ctx.requireUser(['technician'], tx);
    final ref = ctx.doc('technician_applications/${me.id}');
    final snap = tx != null ? await tx.get(ref) : await ctx.get(ref);
    final a = snap.data();
    if (a == null || a['status'] != 'approved') {
      fail('TECHNICIAN_NOT_APPROVED', 403);
    }
    return (me, a);
  }

  /// Open requests this technician can take: their specialties and areas, not dismissed,
  /// still inside the acceptance window.
  Future<List<Row>> offers() async {
    final (me, app) = await requireApproved();
    if (app['available'] == false) return const [];
    final cat = await cache.load();
    final results = await Future.wait([
      ctx.query(
        ctx.db
            .collection('service_requests')
            .where('status', isEqualTo: 'submitted'),
      ),
      ctx.query(ctx.db.collection('users/${me.id}/dismissed')),
    ]);
    final dismissed = {for (final d in results[1].docs) d.id};
    final specialties = {...(app['specialtyIds'] as List<dynamic>)};
    final areas = {...(app['areaIds'] as List<dynamic>)};
    final now = ctx.now();
    final rows =
        [
              for (final d in results[0].docs)
                if (!dismissed.contains(d.id)) requestRow(d),
            ]
            .where(
              (r) =>
                  r['customerId'] != me.id &&
                  r['technicianId'] == null &&
                  offerExpiry(r).isAfter(now) &&
                  specialties.contains(r['categoryId']) &&
                  areas.contains(r['areaId']) &&
                  cat.services.containsKey(r['serviceId']) &&
                  cat.areas.containsKey(r['areaId']),
            )
            .toList()
          ..sort((a, b) => offerExpiry(a).compareTo(offerExpiry(b)));
    return [
      for (final r in rows) {...summary(ctx, cat, r), 'offer': offerJson(r)},
    ];
  }

  /// Accepting is a transaction that reads the request and then writes the assignment. If
  /// two technicians race, Firestore commits one and re-runs the other, which then sees the
  /// request already assigned and fails with OFFER_TAKEN. The security rules repeat the check
  /// (the stored request must still be unassigned), so a modified app cannot overwrite it.
  Future<Row?> respondToOffer(Row args) async {
    final id = '${args['offerId']}';
    final accept = args['accept'] == true;
    if (!accept) {
      final me = await ctx.requireUser(['technician']);
      await ctx.doc('users/${me.id}/dismissed/$id').set({'at': ctx.iso()});
      return null;
    }
    late Viewer me;
    try {
      await ctx.transact((tx) async {
        final (viewer, app) = await requireApproved(tx);
        me = viewer;
        Doc snap;
        try {
          snap = await tx.get(ctx.doc('service_requests/$id'));
        } on FirebaseException catch (e) {
          // Once someone else holds the job, it is no longer readable by this technician.
          if (e.code == 'permission-denied') fail('OFFER_TAKEN', 409);
          rethrow;
        }
        if (!snap.exists) fail('NOT_FOUND', 404);
        final r = requestRow(snap);
        if (app['available'] == false) fail('TECHNICIAN_UNAVAILABLE', 409);
        if (r['customerId'] == viewer.id) fail('FORBIDDEN', 403);
        // The decisive check: only an unassigned, still-open request can be taken.
        if (r['status'] != 'submitted' || r['technicianId'] != null) {
          fail('OFFER_TAKEN', 409);
        }
        if (offerExpiry(r).isBefore(ctx.now())) fail('OFFER_EXPIRED', 409);
        tx.update(snap.reference, {
          'status': 'assigned',
          'technicianId': viewer.id,
          'technicianName': viewer.name,
          'technicianPhone': viewer.phone,
          'timeline': [...timelineOf(r), timelineEntry(ctx, 'assigned')],
          'assignedAt': ctx.iso(),
          ...ctx.stamp(),
        });
        ctx.notify(
          tx,
          r['customerId'] as String,
          'customer',
          'assigned',
          requestId: id,
          reference: r['reference'] as String?,
        );
      });
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied') {
        // Lost the race at the rules, or the request is no longer readable by this
        // technician because somebody else holds it.
        try {
          final now = await ctx.get(ctx.doc('service_requests/$id'));
          final taken = now.data()?['technicianId'];
          if (taken != null && taken != ctx.uid) fail('OFFER_TAKEN', 409);
        } on FirebaseException catch (e2) {
          if (e2.code == 'permission-denied') fail('OFFER_TAKEN', 409);
          rethrow;
        }
      }
      rethrow;
    }
    final snap = await ctx.get(ctx.doc('service_requests/$id'));
    return loadDetail(ctx, await cache.load(), requestRow(snap), me);
  }

  Future<bool> availability() async {
    final (_, app) = await requireApproved();
    return app['available'] != false;
  }

  Future<bool> setAvailability(Row args) async {
    final available = args['available'] == true;
    final (me, _) = await requireApproved();
    await ctx.doc('technician_applications/${me.id}').update({
      'available': available,
      ...ctx.stamp(),
    });
    return available;
  }

  Future<Row> jobs(Row args) async {
    final (me, _) = await requireApproved();
    final active = args['active'] == true;
    final cat = await cache.load();
    final snap = await ctx.query(
      ctx.db
          .collection('service_requests')
          .where('technicianId', isEqualTo: me.id),
    );
    final rows =
        [for (final d in snap.docs) requestRow(d)]
            .where((r) => finalStatuses.contains(r['status']) != active)
            .toList()
          ..sort(
            (a, b) => '${b['submittedAt']}'.compareTo('${a['submittedAt']}'),
          );
    return {
      'items': [for (final r in rows) summary(ctx, cat, r)],
      'nextCursor': null,
    };
  }

  Future<Row> _finish(String id, Viewer me) async => loadDetail(
    ctx,
    await cache.load(),
    requestRow(await ctx.get(ctx.doc('service_requests/$id'))),
    me,
  );

  /// Moves an assigned job forward: on the way, arrived, completed. Only the assigned technician.
  Future<Row> advanceJob(Row args) async {
    final to = '${args['to']}';
    final from = technicianSteps[to];
    final id = '${args['id']}';
    late Viewer me;
    await ctx.transact((tx) async {
      final (viewer, _) = await requireApproved(tx);
      me = viewer;
      final (ref, r) = await requests.txRequest(tx, viewer, id);
      if (r['technicianId'] != viewer.id ||
          from == null ||
          !from.contains(r['status'])) {
        fail('REQUEST_STATE_CONFLICT', 409);
      }
      final update = <String, dynamic>{
        'status': to,
        'timeline': [...timelineOf(r), timelineEntry(ctx, to)],
        ...ctx.stamp(),
      };
      if (to == 'completed') {
        final amount = ((r['quote'] as Map)['amountMinor'] as num).toInt();
        update
          ..['isOpen'] = false
          ..['payment'] = {
            'amountMinor': amount,
            'commissionMinor':
                (amount * AppRules.commissionPercent + 50) ~/ 100,
            'at': ctx.iso(),
          }
          ..['completedAt'] = ctx.iso();
      }
      tx.update(ref, update);
      ctx.notify(
        tx,
        r['customerId'] as String,
        'customer',
        to,
        requestId: id,
        reference: r['reference'] as String?,
      );
    });
    return _finish(id, me);
  }

  Future<Row> sendQuote(Row args) async {
    final amount = (args['amountMinor'] as num?)?.toInt() ?? 0;
    if (amount <= 0 || amount > 10000000) fail('VALIDATION_FAILED');
    final note = '${args['note'] ?? ''}'.trim();
    final id = '${args['id']}';
    late Viewer me;
    await ctx.transact((tx) async {
      final (viewer, _) = await requireApproved(tx);
      me = viewer;
      final (ref, r) = await requests.txRequest(tx, viewer, id);
      if (r['technicianId'] != viewer.id ||
          !const ['arrived', 'quote_rejected'].contains(r['status'])) {
        fail('REQUEST_STATE_CONFLICT', 409);
      }
      tx.update(ref, {
        'status': 'quoted',
        'quote': {
          'amountMinor': amount,
          if (note.isNotEmpty) 'note': note,
          'status': 'pending',
          'at': ctx.iso(),
        },
        'timeline': [...timelineOf(r), timelineEntry(ctx, 'quoted')],
        ...ctx.stamp(),
      });
      ctx.notify(
        tx,
        r['customerId'] as String,
        'customer',
        'quoted',
        requestId: id,
        reference: r['reference'] as String?,
      );
    });
    return _finish(id, me);
  }

  /// Collected cash and commission owed, from completed jobs.
  Future<Row> earnings() async {
    final (me, _) = await requireApproved();
    final snap = await ctx.query(
      ctx.db
          .collection('service_requests')
          .where('technicianId', isEqualTo: me.id),
    );
    var collected = 0;
    var commission = 0;
    var count = 0;
    for (final d in snap.docs) {
      final p = d.data()['payment'];
      if (p is Map) {
        collected += (p['amountMinor'] as num).toInt();
        commission += (p['commissionMinor'] as num).toInt();
        count++;
      }
    }
    final rating = await ratingOf(ctx, me.id);
    return {
      'jobs': count,
      'collectedMinor': collected,
      'commissionMinor': commission,
      'rating': rating.average,
      'ratingCount': rating.count,
    };
  }
}
