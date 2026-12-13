import { Ctx, Row } from './ctx';
import { fail } from './errors';

export interface Catalog {
  categories: Map<string, Row>;
  services: Map<string, Row>;
  areas: Map<string, Row>;
}

const cache = new WeakMap<object, { at: number; value: Catalog }>();
export function clearCatalogCache(ctx?: Ctx) {
  if (ctx) cache.delete(ctx.db);
}

/** The whole catalog is tiny (tens of rows) and read on most calls, so keep it for a few seconds. */
export async function loadCatalog(ctx: Ctx, ttlMs = 15000): Promise<Catalog> {
  const hit = cache.get(ctx.db);
  if (hit && Date.now() - hit.at < ttlMs) return hit.value;
  const [c, s, a] = await Promise.all([
    ctx.db.collection('service_categories').get(),
    ctx.db.collection('services').get(),
    ctx.db.collection('areas').get(),
  ]);
  const map = (snap: FirebaseFirestore.QuerySnapshot) =>
    new Map(snap.docs.map((d) => [d.id, { id: d.id, ...d.data() } as Row]));
  const value = { categories: map(c), services: map(s), areas: map(a) };
  cache.set(ctx.db, { at: Date.now(), value });
  return value;
}

export function areaJson(cat: Catalog, id: string): Row {
  const a = cat.areas.get(id) ?? fail('AREA_NOT_AVAILABLE', 422);
  return { id: a.id, slug: a.slug, name: a.name };
}

export function categoryJson(cat: Catalog, c: Row, withCount = true): Row {
  return {
    id: c.id, slug: c.slug, name: c.name, description: c.description, iconKey: c.iconKey,
    ...(withCount
      ? { serviceCount: [...cat.services.values()].filter((s) => s.categoryId === c.id && s.active !== false).length }
      : {}),
  };
}

export const serviceSummary = (s: Row): Row => ({ id: s.id, slug: s.slug, name: s.name, pricing: s.pricing });
