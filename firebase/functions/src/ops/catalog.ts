import { Ctx, Row, requireUser, stamp } from '../ctx';
import { fail } from '../errors';
import { loadCatalog, clearCatalogCache, categoryJson, serviceSummary, areaJson } from '../catalog-read';
import { buildCatalogDocs } from '../catalog-data';

export async function categories(ctx: Ctx): Promise<Row[]> {
  await requireUser(ctx);
  const cat = await loadCatalog(ctx);
  return [...cat.categories.values()]
    .filter((c) => c.active !== false)
    .sort((a, b) => a.sortOrder - b.sortOrder)
    .map((c) => categoryJson(cat, c));
}

export async function category(ctx: Ctx, args: Row): Promise<Row> {
  await requireUser(ctx);
  const cat = await loadCatalog(ctx);
  const c = [...cat.categories.values()].find((x) => x.slug === args.slug && x.active !== false)
    ?? fail('CATEGORY_NOT_FOUND', 404);
  return {
    ...categoryJson(cat, c),
    services: [...cat.services.values()].filter((s) => s.categoryId === c.id && s.active !== false).map(serviceSummary),
  };
}

export async function service(ctx: Ctx, args: Row): Promise<Row> {
  await requireUser(ctx);
  const cat = await loadCatalog(ctx);
  const s = [...cat.services.values()].find((x) => x.slug === args.slug && x.active !== false)
    ?? fail('SERVICE_NOT_FOUND', 404);
  const c = cat.categories.get(s.categoryId)!;
  return { ...serviceSummary(s), description: s.description, category: { slug: c.slug, name: c.name } };
}

export async function areas(ctx: Ctx): Promise<Row[]> {
  const cat = await loadCatalog(ctx);
  return [...cat.areas.values()].filter((a) => a.active !== false).map((a) => areaJson(cat, a.id));
}

/** Admin: writes the starting catalog and Aswan areas (idempotent; never overwrites edits). */
export async function seedCatalog(ctx: Ctx): Promise<Row> {
  await requireUser(ctx, ['admin']);
  return seedCatalogDocs(ctx);
}

export async function seedCatalogDocs(ctx: Ctx): Promise<Row> {
  const { categories, services, areas } = buildCatalogDocs();
  let created = 0;
  const batch = ctx.db.batch();
  for (const [col, rows] of [['service_categories', categories], ['services', services], ['areas', areas]] as const) {
    for (const row of rows) {
      const { id, ...data } = row as Row;
      const ref = ctx.db.collection(col).doc(id);
      if (!(await ref.get()).exists) {
        batch.set(ref, { ...data, ...stamp(ctx, true) });
        created++;
      }
    }
  }
  await batch.commit();
  clearCatalogCache(ctx);
  return { created };
}

const text = (v: any): { ar: string; en: string } => {
  const ar = String(v?.ar ?? '').trim();
  const en = String(v?.en ?? '').trim();
  if (!ar || !en || ar.length > 120 || en.length > 120) fail('VALIDATION_FAILED');
  return { ar, en };
};
const slugOf = (s: unknown) => {
  const v = String(s ?? '').trim();
  if (!/^[a-z0-9]+(-[a-z0-9]+)*$/.test(v) || v.length > 60) fail('VALIDATION_FAILED');
  return v;
};

/** Admin: create or update a service category (`id` present = update). */
export async function saveCategory(ctx: Ctx, args: Row): Promise<Row> {
  await requireUser(ctx, ['admin']);
  const data = {
    slug: slugOf(args.slug), name: text(args.name), description: text(args.description),
    iconKey: String(args.iconKey ?? args.slug), sortOrder: Number(args.sortOrder ?? 99),
    active: args.active !== false,
  };
  const dup = await ctx.db.collection('service_categories').where('slug', '==', data.slug).get();
  if (dup.docs.some((d) => d.id !== args.id)) fail('SLUG_TAKEN', 409);
  const ref = args.id ? ctx.db.doc(`service_categories/${args.id}`) : ctx.db.doc(`service_categories/cat-${data.slug}`);
  if (args.id && !(await ref.get()).exists) fail('CATEGORY_NOT_FOUND', 404);
  await ref.set({ ...data, ...stamp(ctx, !args.id) }, { merge: true });
  clearCatalogCache(ctx);
  return { id: ref.id };
}

/** Admin: create or update a service inside a category. */
export async function saveService(ctx: Ctx, args: Row): Promise<Row> {
  await requireUser(ctx, ['admin']);
  const categoryId = String(args.categoryId);
  if (!(await ctx.db.doc(`service_categories/${categoryId}`).get()).exists) fail('CATEGORY_NOT_FOUND', 404);
  const min = args.minEgp == null ? null : Number(args.minEgp);
  const max = args.maxEgp == null ? null : Number(args.maxEgp);
  if ((min == null) !== (max == null) || (min != null && (!(min > 0) || max! < min))) fail('VALIDATION_FAILED');
  const pricing = min == null
    ? { type: 'inspection_required', currency: 'EGP' }
    : { type: 'indicative', minMinor: min * 100, maxMinor: max! * 100, currency: 'EGP' };
  const slug = slugOf(args.slug);
  const dup = await ctx.db.collection('services').where('slug', '==', slug).get();
  if (dup.docs.some((d) => d.id !== args.id)) fail('SLUG_TAKEN', 409);
  const ref = args.id ? ctx.db.doc(`services/${args.id}`) : ctx.db.doc(`services/svc-${slug}`);
  if (args.id && !(await ref.get()).exists) fail('SERVICE_NOT_FOUND', 404);
  await ref.set({
    slug, categoryId, name: text(args.name), description: text(args.description), pricing,
    active: args.active !== false, ...stamp(ctx, !args.id),
  }, { merge: true });
  clearCatalogCache(ctx);
  return { id: ref.id };
}

/** Admin: every category/service including inactive ones, for the catalog editor. */
export async function adminCatalog(ctx: Ctx): Promise<Row> {
  await requireUser(ctx, ['admin']);
  const cat = await loadCatalog(ctx, 0);
  return {
    categories: [...cat.categories.values()].sort((a, b) => a.sortOrder - b.sortOrder),
    services: [...cat.services.values()],
  };
}
