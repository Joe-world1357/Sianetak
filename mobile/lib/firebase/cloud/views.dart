/// Builds the JSON shapes the app's models parse, from request documents.
library;

import 'package:cloud_firestore/cloud_firestore.dart';

import 'catalog_ops.dart';
import 'ctx.dart';

Row requestRow(DocumentSnapshot<Row> d) => {...?d.data(), 'id': d.id};

/// Request summary (lists).
Row summary(Ctx ctx, Catalog cat, Row r) {
  final s = cat.services[r['serviceId']];
  final c = s == null ? null : cat.categories[s['categoryId']];
  if (s == null || c == null) fail('SERVICE_NOT_AVAILABLE', 422);
  final problem = r['problem'];
  return {
    'id': r['id'],
    'reference': r['reference'],
    'status': displayStatus(ctx, r),
    'service': {
      'id': s['id'],
      'slug': s['slug'],
      'name': s['name'],
      'category': {'name': c['name']},
    },
    'area': cat.area(r['areaId'] as String),
    'schedule': r['schedule'],
    'photoCount': (r['photoIds'] as List<dynamic>? ?? const []).length,
    'submittedAt': r['submittedAt'],
    if (problem is Map && problem['status'] == 'open') 'problemOpen': true,
  };
}

Row offerJson(Row r) => {
  'id': r['id'],
  'status': 'pending',
  'expiresAt': offerExpiry(r).toIso8601String(),
};

/// Full request detail as seen by [viewer]. [priv] is the exact address (null when the viewer
/// may not read it yet: a technician looking at an open request sees the area only).
Row detail(
  Ctx ctx,
  Catalog cat,
  Row r,
  Row? priv,
  Viewer viewer, {
  double? technicianRating,
  int ratingCount = 0,
}) {
  final s = cat.services[r['serviceId']]!;
  final status = displayStatus(ctx, r);
  final timeline = timelineOf(r);
  if (status == 'unmatched') {
    timeline.add({
      'status': 'unmatched',
      'at': offerExpiry(r).toIso8601String(),
    });
  }
  final offered =
      viewer.role == 'technician' &&
      r['technicianId'] != viewer.id &&
      r['status'] == 'submitted';
  final hidden = priv == null;
  final lat = priv?['lat'];
  final lng = priv?['lng'];
  final techId = r['technicianId'] as String?;
  return {
    ...summary(ctx, cat, r),
    'description': r['description'],
    'photos': [
      for (final id in (r['photoIds'] as List<dynamic>? ?? const []))
        {'id': id},
    ],
    'location': {
      'area': cat.area(r['areaId'] as String),
      'details': hidden ? '' : priv['details'],
      'landmark': hidden ? null : priv['landmark'],
      if (!hidden && lat is num && lng is num)
        'coordinates': {'latitude': lat, 'longitude': lng},
    },
    'pricing': s['pricing'],
    'fees': {'inspectionFee': null},
    'timeline': timeline,
    if (viewer.role != 'customer' && !offered)
      'customer': {
        'id': r['customerId'],
        'name': r['customerName'] ?? '',
        'phone': priv?['customerPhone'],
        'ratingCount': 0,
      },
    if (techId != null)
      'technician': {
        'id': techId,
        'name': r['technicianName'] ?? '',
        'phone': r['technicianPhone'],
        'rating': ?technicianRating,
        'ratingCount': ratingCount,
      },
    'quote': r['quote'],
    'payment': r['payment'],
    'rating': r['rating'],
    'cancelReason': r['cancelReason'],
    'problem': r['problem'],
    if (offered && status != 'unmatched') 'offer': offerJson(r),
  };
}

/// Average star rating of a technician and how many reviews it rests on.
Future<({double? average, int count})> ratingOf(
  Ctx ctx,
  String technicianId,
) async {
  final snap = await ctx.query(
    ctx.db.collection('reviews').where('technicianId', isEqualTo: technicianId),
  );
  final stars = [for (final d in snap.docs) (d.data()['stars'] as num).toInt()];
  if (stars.isEmpty) return (average: null, count: 0);
  return (
    average: stars.reduce((a, b) => a + b) / stars.length,
    count: stars.length,
  );
}

/// Loads a request with everything [viewer] may see, as the detail JSON.
Future<Row> loadDetail(Ctx ctx, Catalog cat, Row r, Viewer viewer) async {
  final id = r['id'] as String;
  Row? priv;
  final mayReadAddress =
      viewer.role == 'admin' ||
      r['customerId'] == viewer.id ||
      r['technicianId'] == viewer.id;
  if (mayReadAddress) {
    priv = await ctx.data(ctx.doc('service_requests/$id/private/location'));
  }
  double? avg;
  var count = 0;
  final techId = r['technicianId'] as String?;
  if (techId != null) {
    final rating = await ratingOf(ctx, techId);
    avg = rating.average;
    count = rating.count;
  }
  return detail(
    ctx,
    cat,
    r,
    priv,
    viewer,
    technicianRating: avg,
    ratingCount: count,
  );
}
