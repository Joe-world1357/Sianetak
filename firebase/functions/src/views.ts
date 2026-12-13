import { Ctx, Row, Viewer } from './ctx';
import { Catalog, areaJson, loadCatalog } from './catalog-read';

/** Request summary in the shape the app's models parse. */
export function summary(cat: Catalog, r: Row): Row {
  const s = cat.services.get(r.serviceId)!;
  const c = cat.categories.get(s.categoryId)!;
  return {
    id: r.id, reference: r.reference, status: r.status,
    service: { id: s.id, slug: s.slug, name: s.name, category: { name: c.name } },
    area: areaJson(cat, r.areaId),
    schedule: r.schedule, photoCount: (r.photoIds ?? []).length, submittedAt: r.submittedAt,
    ...(r.problem?.status === 'open' ? { problemOpen: true } : {}),
  };
}

export async function ratingsOf(ctx: Ctx, technicianId: string): Promise<number[]> {
  const snap = await ctx.db.collection('reviews').where('technicianId', '==', technicianId).get();
  return snap.docs.map((d) => d.data().stars as number);
}

export async function person(ctx: Ctx, id: string, withRating = false): Promise<Row> {
  const [u, a] = await Promise.all([ctx.db.doc(`users/${id}`).get(), ctx.db.doc(`technician_applications/${id}`).get()]);
  const ratings = withRating ? await ratingsOf(ctx, id) : [];
  return {
    id, name: a.data()?.fullName ?? u.data()?.name ?? '', phone: u.data()?.phone,
    ...(ratings.length ? { rating: ratings.reduce((x, y) => x + y, 0) / ratings.length } : {}),
    ratingCount: ratings.length,
  };
}

export const offerJson = (o: Row): Row => ({ id: o.id, status: o.status, expiresAt: o.expiresAt });

export async function pendingOffer(ctx: Ctx, requestId: string, technicianId: string): Promise<Row | null> {
  const s = await ctx.db.doc(`request_offers/${requestId}_${technicianId}`).get();
  return s.exists && s.data()!.status === 'pending' ? { id: s.id, ...s.data() } : null;
}

/** Full request detail as seen by [viewer]; an offered technician sees the area, not the address. */
export async function detail(ctx: Ctx, r: Row, viewer: Viewer): Promise<Row> {
  const cat = await loadCatalog(ctx);
  const s = cat.services.get(r.serviceId)!;
  const offer = viewer.role === 'technician' ? await pendingOffer(ctx, r.id, viewer.id) : null;
  const addressHidden = offer != null && r.technicianId !== viewer.id;
  return {
    ...summary(cat, r),
    description: r.description,
    photos: (r.photoIds ?? []).map((id: string) => ({ id })),
    location: {
      area: areaJson(cat, r.areaId),
      details: addressHidden ? '' : r.details,
      landmark: addressHidden ? null : r.landmark ?? null,
      ...(!addressHidden && r.lat != null ? { coordinates: { latitude: r.lat, longitude: r.lng } } : {}),
    },
    pricing: s.pricing,
    fees: { inspectionFee: null },
    timeline: r.timeline,
    ...(viewer.role !== 'customer' && !addressHidden ? { customer: await person(ctx, r.customerId) } : {}),
    ...(r.technicianId ? { technician: await person(ctx, r.technicianId, true) } : {}),
    quote: r.quote ?? null, payment: r.payment ?? null, rating: r.rating ?? null,
    cancelReason: r.cancelReason ?? null, problem: r.problem ?? null,
    ...(offer ? { offer: offerJson(offer) } : {}),
  };
}

export async function loadRequest(ctx: Ctx, id: string): Promise<Row | null> {
  const s = await ctx.db.doc(`service_requests/${id}`).get();
  return s.exists ? { id: s.id, ...s.data() } : null;
}

/** Whether [me] may see request [r]: owner, assigned technician, offered technician or admin. */
export async function canSee(ctx: Ctx, me: Viewer, r: Row): Promise<boolean> {
  if (me.role === 'admin') return true;
  if (me.role === 'customer') return r.customerId === me.id;
  if (me.role === 'technician') return r.technicianId === me.id || (await pendingOffer(ctx, r.id, me.id)) != null;
  return false;
}
