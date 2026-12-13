/// Service catalog, areas and the admin catalog editor.
library;

import 'package:cloud_firestore/cloud_firestore.dart';

import 'catalog_seed.dart';
import 'ctx.dart';

class Catalog {
  Catalog(this.categories, this.services, this.areas);
  final Map<String, Row> categories;
  final Map<String, Row> services;
  final Map<String, Row> areas;

  Row area(String id) {
    final a = areas[id] ?? fail('AREA_NOT_AVAILABLE', 422);
    return {'id': a['id'], 'slug': a['slug'], 'name': a['name']};
  }

  Row categoryJson(Row c, {bool withCount = true}) => {
    'id': c['id'],
    'slug': c['slug'],
    'name': c['name'],
    'description': c['description'],
    'iconKey': c['iconKey'],
    if (withCount)
      'serviceCount': services.values
          .where((s) => s['categoryId'] == c['id'] && s['active'] != false)
          .length,
  };

  static Row summary(Row s) => {
    'id': s['id'],
    'slug': s['slug'],
    'name': s['name'],
    'pricing': s['pricing'],
  };
}

Row _withId(DocumentSnapshot<Row> d) => {...?d.data(), 'id': d.id};

/// The whole catalog is tiny (tens of rows) and read on most calls, so keep it for a few seconds.
class CatalogCache {
  CatalogCache(this._ctx);
  final Ctx _ctx;
  Catalog? _value;
  DateTime _at = DateTime.fromMillisecondsSinceEpoch(0);

  void clear() => _value = null;

  Future<Catalog> load({Duration ttl = const Duration(seconds: 10)}) async {
    final hit = _value;
    if (hit != null && DateTime.now().difference(_at) < ttl) return hit;
    final snaps = await Future.wait([
      _ctx.query(_ctx.db.collection('service_categories')),
      _ctx.query(_ctx.db.collection('services')),
      _ctx.query(_ctx.db.collection('areas')),
    ]);
    Map<String, Row> map(QuerySnapshot<Row> s) => {
      for (final d in s.docs) d.id: _withId(d),
    };
    _at = DateTime.now();
    return _value = Catalog(map(snaps[0]), map(snaps[1]), map(snaps[2]));
  }
}

class CatalogOps {
  CatalogOps(this.ctx, this.cache);
  final Ctx ctx;
  final CatalogCache cache;

  Future<List<Row>> categories() async {
    await ctx.requireUser();
    final cat = await cache.load();
    final rows =
        cat.categories.values.where((c) => c['active'] != false).toList()..sort(
          (a, b) => _num(a['sortOrder']).compareTo(_num(b['sortOrder'])),
        );
    return [for (final c in rows) cat.categoryJson(c)];
  }

  Future<Row> category(Row args) async {
    await ctx.requireUser();
    final cat = await cache.load();
    final c = cat.categories.values.where(
      (x) => x['slug'] == args['slug'] && x['active'] != false,
    );
    if (c.isEmpty) fail('CATEGORY_NOT_FOUND', 404);
    final one = c.first;
    return {
      ...cat.categoryJson(one),
      'services': [
        for (final s in cat.services.values)
          if (s['categoryId'] == one['id'] && s['active'] != false)
            Catalog.summary(s),
      ],
    };
  }

  Future<Row> service(Row args) async {
    await ctx.requireUser();
    final cat = await cache.load();
    final found = cat.services.values.where(
      (x) => x['slug'] == args['slug'] && x['active'] != false,
    );
    if (found.isEmpty) fail('SERVICE_NOT_FOUND', 404);
    final s = found.first;
    final c = cat.categories[s['categoryId']]!;
    return {
      ...Catalog.summary(s),
      'description': s['description'],
      'category': {'slug': c['slug'], 'name': c['name']},
    };
  }

  Future<List<Row>> areas() async {
    final cat = await cache.load();
    return [
      for (final a in cat.areas.values)
        if (a['active'] != false) cat.area(a['id'] as String),
    ];
  }

  /// Admin: writes the starting catalog and Aswan areas (never overwrites edits).
  Future<Row> seedCatalog() async {
    await ctx.requireUser(['admin']);
    final cat = await cache.load(ttl: Duration.zero);
    final seed = catalogSeed();
    final batch = ctx.db.batch();
    var created = 0;
    void add(String col, List<Row> rows, Map<String, Row> existing) {
      for (final row in rows) {
        final id = row['id'] as String;
        if (existing.containsKey(id)) continue;
        final data = {...row}..remove('id');
        batch.set(ctx.db.collection(col).doc(id), {
          ...data,
          ...ctx.stamp(creating: true),
        });
        created++;
      }
    }

    add('service_categories', seed.categories, cat.categories);
    add('services', seed.services, cat.services);
    add('areas', seed.areas, cat.areas);
    if (created > 0) await batch.commit();
    cache.clear();
    return {'created': created};
  }

  Map<String, String> _text(Object? v) {
    final m = v is Map ? v : const {};
    final ar = '${m['ar'] ?? ''}'.trim();
    final en = '${m['en'] ?? ''}'.trim();
    if (ar.isEmpty || en.isEmpty || ar.length > 120 || en.length > 120) {
      fail('VALIDATION_FAILED');
    }
    return {'ar': ar, 'en': en};
  }

  String _slug(Object? s) {
    final v = '${s ?? ''}'.trim();
    if (!RegExp(r'^[a-z0-9]+(-[a-z0-9]+)*$').hasMatch(v) || v.length > 60) {
      fail('VALIDATION_FAILED');
    }
    return v;
  }

  Future<Row> saveCategory(Row args) async {
    await ctx.requireUser(['admin']);
    final id = args['id'] as String?;
    final slug = _slug(args['slug']);
    final data = {
      'slug': slug,
      'name': _text(args['name']),
      'description': _text(args['description']),
      'iconKey': '${args['iconKey'] ?? slug}',
      'sortOrder': (args['sortOrder'] as num?)?.toInt() ?? 99,
      'active': args['active'] != false,
    };
    final cat = await cache.load(ttl: Duration.zero);
    if (cat.categories.values.any((c) => c['slug'] == slug && c['id'] != id)) {
      fail('SLUG_TAKEN', 409);
    }
    if (id != null && !cat.categories.containsKey(id)) {
      fail('CATEGORY_NOT_FOUND', 404);
    }
    final ref = ctx.db.collection('service_categories').doc(id ?? 'cat-$slug');
    await ref.set({
      ...data,
      ...ctx.stamp(creating: id == null),
    }, SetOptions(merge: true));
    cache.clear();
    return {'id': ref.id};
  }

  Future<Row> saveService(Row args) async {
    await ctx.requireUser(['admin']);
    final id = args['id'] as String?;
    final categoryId = '${args['categoryId']}';
    final cat = await cache.load(ttl: Duration.zero);
    if (!cat.categories.containsKey(categoryId)) {
      fail('CATEGORY_NOT_FOUND', 404);
    }
    final min = (args['minEgp'] as num?)?.toInt();
    final max = (args['maxEgp'] as num?)?.toInt();
    if ((min == null) != (max == null) ||
        (min != null && (min <= 0 || max! < min))) {
      fail('VALIDATION_FAILED');
    }
    final pricing = min == null
        ? {'type': 'inspection_required', 'currency': 'EGP'}
        : {
            'type': 'indicative',
            'minMinor': min * 100,
            'maxMinor': max! * 100,
            'currency': 'EGP',
          };
    final slug = _slug(args['slug']);
    if (cat.services.values.any((s) => s['slug'] == slug && s['id'] != id)) {
      fail('SLUG_TAKEN', 409);
    }
    if (id != null && !cat.services.containsKey(id)) {
      fail('SERVICE_NOT_FOUND', 404);
    }
    final ref = ctx.db.collection('services').doc(id ?? 'svc-$slug');
    await ref.set({
      'slug': slug,
      'categoryId': categoryId,
      'name': _text(args['name']),
      'description': _text(args['description']),
      'pricing': pricing,
      'active': args['active'] != false,
      ...ctx.stamp(creating: id == null),
    }, SetOptions(merge: true));
    cache.clear();
    return {'id': ref.id};
  }

  /// Admin: every category and service including inactive ones, for the catalog editor.
  Future<Row> adminCatalog() async {
    await ctx.requireUser(['admin']);
    final cat = await cache.load(ttl: Duration.zero);
    final cats = cat.categories.values.toList()
      ..sort((a, b) => _num(a['sortOrder']).compareTo(_num(b['sortOrder'])));
    return {
      'categories': [for (final c in cats) _plain(c)],
      'services': [for (final s in cat.services.values) _plain(s)],
    };
  }
}

num _num(Object? v) => v is num ? v : 99;

/// Drops Firestore-only values (timestamps) so the row is plain JSON.
Row _plain(Row r) => {
  for (final e in r.entries)
    if (e.value is! Timestamp) e.key: e.value,
};
