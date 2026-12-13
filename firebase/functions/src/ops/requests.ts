import { Ctx, Row, Viewer, adminIds, iso, notify, notifyAdmins, requireUser, runTx, stamp } from '../ctx';
import { fail } from '../errors';
import { AppRules, CANCELLABLE, cairoInstant, cairoToday } from '../rules';
import { loadCatalog, areaJson } from '../catalog-read';
import { detail, loadRequest, summary, canSee } from '../views';
import { closeOffers, dispatch, eligibleTechnicians, event, pendingOffersOf, sweepExpired } from './dispatch';
import { areas } from './catalog';

const ALPHABET = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
function reference(now: Date): string {
  const two = (v: number) => String(v).padStart(2, '0');
  let code = '';
  for (let i = 0; i < 5; i++) code += ALPHABET[Math.floor(Math.random() * ALPHABET.length)];
  return `SN-${two(now.getUTCFullYear() % 100)}${two(now.getUTCMonth() + 1)}${two(now.getUTCDate())}-${code}`;
}

/** Bookable windows from today through scheduleDaysAhead, after the lead time, in Cairo time. */
export function slots(now: Date): Array<{ from: string; to: string }> {
  const earliest = now.getTime() + AppRules.scheduleLeadMinutes * 60000;
  const t = cairoToday(now);
  const out: Array<{ from: string; to: string }> = [];
  for (let d = 0; d <= AppRules.scheduleDaysAhead; d++) {
    for (const [from, to] of AppRules.slotWindows) {
      const start = cairoInstant(t.y, t.m, t.d + d, from);
      if (start.getTime() >= earliest) out.push({ from: iso(start), to: iso(cairoInstant(t.y, t.m, t.d + d, to)) });
    }
  }
  return out;
}

export async function requestOptions(ctx: Ctx): Promise<Row> {
  await requireUser(ctx);
  return {
    description: { minLength: 10, maxLength: 1000 },
    photos: { max: AppRules.maxPhotos, maxBytes: AppRules.maxPhotoBytes, uploadsAvailable: true },
    schedule: { asapAvailable: true, slots: slots(ctx.now()) },
    fees: { inspectionFee: null },
    areas: await areas(ctx),
  };
}

const addressJson = (cat: any, a: Row): Row => ({
  id: a.id, label: a.label ?? null, area: areaJson(cat, a.areaId), details: a.details, landmark: a.landmark ?? null,
  ...(a.lat != null ? { location: { latitude: a.lat, longitude: a.lng } } : {}),
});

export async function addresses(ctx: Ctx): Promise<Row[]> {
  await requireUser(ctx, ['customer']);
  const cat = await loadCatalog(ctx);
  const snap = await ctx.db.collection('addresses').where('userId', '==', ctx.uid).get();
  return snap.docs.filter((d) => cat.areas.has(d.data().areaId)).map((d) => addressJson(cat, { id: d.id, ...d.data() }));
}

export async function deleteAddress(ctx: Ctx, args: Row): Promise<void> {
  await requireUser(ctx, ['customer']);
  const ref = ctx.db.doc(`addresses/${args.id}`);
  const s = await ref.get();
  if (!s.exists || s.data()!.userId !== ctx.uid) fail('ADDRESS_NOT_FOUND', 404);
  await ref.delete();
}

/**
 * Creates the request in Firestore and fans out offers to every eligible technician in one
 * transaction. Idempotent per (account, key): a retry returns the original request.
 */
export async function submitRequest(ctx: Ctx, args: Row): Promise<Row> {
  const body = (args.body ?? {}) as Row;
  const key = String(args.idempotencyKey ?? '');
  if (!key || key.length > 100 || key.includes('/')) fail('VALIDATION_FAILED');
  const cat = await loadCatalog(ctx);
  const service = cat.services.get(String(body.serviceId));
  if (!service || service.active === false) fail('SERVICE_NOT_AVAILABLE', 422);
  const description = String(body.description ?? '').trim();
  if (description.length < 10 || description.length > 1000) fail('VALIDATION_FAILED');
  const photoIds: string[] = (body.photoIds ?? []) as string[];
  if (photoIds.length > AppRules.maxPhotos) fail('MEDIA_TOO_MANY', 422);
  if (new Set(photoIds).size !== photoIds.length) fail('MEDIA_INVALID', 422);

  const schedule = (body.schedule ?? {}) as Row;
  if (schedule.type === 'scheduled') {
    const from = new Date(String(schedule.from));
    if (isNaN(from.getTime()) || from < ctx.now()) fail('INVALID_SCHEDULE');
  } else if (schedule.type !== 'asap') fail('VALIDATION_FAILED');

  const me = await requireUser(ctx, ['customer']);
  const result = await runTx(ctx, async (tx, out) => {
    const idemRef = ctx.db.doc(`idempotency/${ctx.uid}_${key}`);
    const openQ = ctx.db.collection('service_requests').where('customerId', '==', ctx.uid).where('isOpen', '==', true);
    const mediaRefs = photoIds.map((id) => ctx.db.doc(`media/${id}`));
    const addrRef = body.addressId ? ctx.db.doc(`addresses/${body.addressId}`) : null;
    const [idem, open, ...rest] = await Promise.all([
      tx.get(idemRef), tx.get(openQ), ...mediaRefs.map((r) => tx.get(r)), ...(addrRef ? [tx.get(addrRef)] : []),
    ]);
    if (idem.exists) return { replay: idem.data()!.requestId as string };
    if (open.size >= AppRules.maxOpenRequests) fail('TOO_MANY_OPEN_REQUESTS', 409);
    const mediaSnaps = rest.slice(0, mediaRefs.length);
    for (const m of mediaSnaps) {
      const d = (m as any).data();
      if (!d || d.ownerId !== ctx.uid || d.attached === true || d.purpose !== 'request_photo') fail('MEDIA_INVALID', 422);
    }

    let address: Row;
    if (addrRef) {
      const a = rest[mediaRefs.length] as any;
      if (!a.exists || a.data().userId !== ctx.uid) fail('ADDRESS_NOT_FOUND', 404);
      address = a.data();
    } else if (body.address) {
      const a = body.address as Row;
      if (!cat.areas.has(String(a.areaId))) fail('AREA_NOT_AVAILABLE', 422);
      if (String(a.details ?? '').trim().length < 5) fail('VALIDATION_FAILED');
      address = {
        areaId: a.areaId, details: String(a.details).trim(), landmark: a.landmark ?? null,
        label: a.label ?? null, lat: a.latitude ?? null, lng: a.longitude ?? null,
      };
    } else fail('LOCATION_REQUIRED');
    if (!cat.areas.has(address.areaId)) fail('AREA_NOT_AVAILABLE', 422);
    if (address.lat != null && (Math.abs(address.lat) > 90 || Math.abs(address.lng) > 180)) fail('VALIDATION_FAILED');

    const reqRef = ctx.db.collection('service_requests').doc();
    const now = ctx.now();
    const r: Row = {
      id: reqRef.id, reference: reference(now), customerId: ctx.uid, serviceId: service.id,
      categoryId: service.categoryId, description, photoIds,
      areaId: address.areaId, details: address.details, landmark: address.landmark ?? null,
      lat: address.lat ?? null, lng: address.lng ?? null, schedule,
      status: 'submitted', isOpen: true, submittedAt: iso(now), technicianId: null,
      timeline: [{ status: 'submitted', at: iso(now) }],
    };
    const [technicians, admins] = await Promise.all([
      eligibleTechnicians(ctx, tx, r, service.categoryId), adminIds(ctx, tx),
    ]);

    // Writes only from here.
    if (body.saveAddress === true && body.address) {
      tx.set(ctx.db.collection('addresses').doc(), { ...address, userId: ctx.uid, ...stamp(ctx, true) });
    }
    // Everyone who may see the request may read its photos: the customer, then the offered technicians.
    for (const ref of mediaRefs) tx.update(ref, { attached: true, readers: [ctx.uid, ...technicians], ...stamp(ctx) });
    dispatch(tx, ctx, out, r, technicians, admins);
    const { id, ...data } = r;
    tx.set(reqRef, { ...data, ...stamp(ctx, true) });
    tx.set(idemRef, { requestId: reqRef.id, ...stamp(ctx, true) });
    return { row: r };
  });
  const r: Row = 'replay' in result ? (await loadRequest(ctx, result.replay as string))! : (result as { row: Row }).row;
  return detail(ctx, r, me);
}

export async function listRequests(ctx: Ctx, args: Row): Promise<Row> {
  await sweepExpired(ctx);
  await requireUser(ctx, ['customer']);
  const cat = await loadCatalog(ctx);
  const size = 20;
  let q = ctx.db.collection('service_requests').where('customerId', '==', ctx.uid).orderBy('submittedAt', 'desc');
  if (args.cursor) q = q.startAfter(String(args.cursor));
  const snap = await q.limit(size + 1).get();
  const rows: Row[] = snap.docs.slice(0, size).map((d) => ({ id: d.id, ...d.data() }));
  return {
    items: rows.map((r) => summary(cat, r)),
    nextCursor: snap.size > size ? rows[rows.length - 1].submittedAt : null,
  };
}

export async function getRequest(ctx: Ctx, args: Row): Promise<Row> {
  await sweepExpired(ctx);
  const me = await requireUser(ctx);
  const r = await loadRequest(ctx, String(args.id));
  if (!r || !(await canSee(ctx, me, r))) fail('REQUEST_NOT_FOUND', 404);
  return detail(ctx, r, me);
}

function writeBack(tx: any, ctx: Ctx, ref: any, r: Row, extra: Row = {}) {
  tx.update(ref, { status: r.status, timeline: r.timeline, isOpen: r.isOpen, ...extra, ...stamp(ctx) });
}

/** Loads a request inside a transaction and checks the actor may see it (assigned/owner/admin). */
export async function txRequest(ctx: Ctx, tx: any, me: Viewer, id: string): Promise<{ ref: any; r: Row }> {
  const ref = ctx.db.doc(`service_requests/${id}`);
  const s = await tx.get(ref);
  if (!s.exists) fail('REQUEST_NOT_FOUND', 404);
  const r: Row = { id: s.id, ...s.data() };
  const allowed = me.role === 'admin' || r.customerId === me.id || r.technicianId === me.id;
  if (!allowed) fail('REQUEST_NOT_FOUND', 404);
  return { ref, r };
}

/** The customer (or an admin) cancels before work starts. */
export async function cancelRequest(ctx: Ctx, args: Row): Promise<Row> {
  const me = await requireUser(ctx, ['customer', 'admin']);
  const reason = String(args.reason ?? '').trim();
  const r = await runTx(ctx, async (tx, out) => {
    const { ref, r } = await txRequest(ctx, tx, me, String(args.id));
    if (me.role === 'customer' && r.customerId !== me.id) fail('REQUEST_NOT_FOUND', 404);
    if (!CANCELLABLE.has(r.status)) fail('REQUEST_STATE_CONFLICT', 409);
    if (!reason) fail('VALIDATION_FAILED');
    const pending = await pendingOffersOf(ctx, tx, r.id);
    event(ctx, r, 'cancelled', me.role === 'admin' ? 'admin' : 'customer');
    closeOffers(tx, ctx, pending, 'taken');
    writeBack(tx, ctx, ref, r, { cancelReason: reason });
    if (r.technicianId) notify(tx, ctx, out, r.technicianId, 'technician', 'request_cancelled', { request: r });
    if (me.role === 'admin') notify(tx, ctx, out, r.customerId, 'customer', 'request_cancelled', { request: r });
    return { ...r, cancelReason: reason };
  });
  return detail(ctx, r, me);
}

export async function decideQuote(ctx: Ctx, args: Row): Promise<Row> {
  const me = await requireUser(ctx, ['customer']);
  const approve = args.approve === true;
  const r = await runTx(ctx, async (tx, out) => {
    const { ref, r } = await txRequest(ctx, tx, me, String(args.id));
    if (r.customerId !== me.id) fail('REQUEST_NOT_FOUND', 404);
    if (r.status !== 'quoted' || !r.quote) fail('REQUEST_STATE_CONFLICT', 409);
    const quote = { ...r.quote, status: approve ? 'approved' : 'rejected' };
    event(ctx, r, approve ? 'in_progress' : 'quote_rejected');
    writeBack(tx, ctx, ref, r, { quote });
    notify(tx, ctx, out, r.technicianId, 'technician', approve ? 'quote_approved' : 'quote_rejected', { request: r });
    return { ...r, quote };
  });
  return detail(ctx, r, me);
}

export async function rate(ctx: Ctx, args: Row): Promise<Row> {
  const me = await requireUser(ctx, ['customer']);
  const stars = Number(args.stars);
  if (!Number.isInteger(stars) || stars < 1 || stars > 5) fail('VALIDATION_FAILED');
  const comment = String(args.comment ?? '').trim();
  const r = await runTx(ctx, async (tx, out) => {
    const { ref, r } = await txRequest(ctx, tx, me, String(args.id));
    if (r.customerId !== me.id) fail('REQUEST_NOT_FOUND', 404);
    if (r.status !== 'completed' || r.rating) fail('REQUEST_STATE_CONFLICT', 409);
    const rating = { stars, ...(comment ? { comment } : {}), at: iso(ctx.now()) };
    tx.update(ref, { rating, ...stamp(ctx) });
    tx.set(ctx.db.doc(`reviews/${r.id}`), {
      requestId: r.id, technicianId: r.technicianId, customerId: me.id, stars,
      ...(comment ? { comment } : {}), ...stamp(ctx, true),
    });
    notify(tx, ctx, out, r.technicianId, 'technician', 'rated', { request: r });
    return { ...r, rating };
  });
  return detail(ctx, r, me);
}

/** A customer reports a problem with a completed job, once per request. */
export async function reportProblem(ctx: Ctx, args: Row): Promise<Row> {
  const me = await requireUser(ctx, ['customer']);
  const text = String(args.text ?? '').trim();
  if (text.length < 10 || text.length > 500) fail('VALIDATION_FAILED');
  const r = await runTx(ctx, async (tx, out) => {
    const { ref, r } = await txRequest(ctx, tx, me, String(args.id));
    if (r.customerId !== me.id) fail('REQUEST_NOT_FOUND', 404);
    if (r.status !== 'completed' || r.problem) fail('REQUEST_STATE_CONFLICT', 409);
    const admins = await adminIds(ctx, tx);
    const problem = { text, status: 'open', at: iso(ctx.now()) };
    tx.update(ref, { problem, ...stamp(ctx) });
    notifyAdmins(tx, ctx, out, admins, 'problem_reported', { request: r });
    notify(tx, ctx, out, r.technicianId, 'technician', 'problem_reported', { request: r });
    return { ...r, problem };
  });
  return detail(ctx, r, me);
}

export { writeBack };
