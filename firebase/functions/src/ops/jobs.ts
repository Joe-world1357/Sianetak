import { Ctx, Row, Viewer, adminIds, iso, notify, requireUser, runTx, stamp } from '../ctx';
import { fail } from '../errors';
import { AppRules, FINAL, TECHNICIAN_STEPS } from '../rules';
import { loadCatalog } from '../catalog-read';
import { detail, offerJson, ratingsOf, summary } from '../views';
import { closeOffers, event, offerId, pendingOffersOf, sweepExpired } from './dispatch';
import { txRequest, writeBack } from './requests';

/** A technician whose application an administrator approved (and has not suspended). */
export async function requireApprovedTechnician(ctx: Ctx, tx?: FirebaseFirestore.Transaction): Promise<Viewer> {
  const me = await requireUser(ctx, ['technician'], tx);
  const ref = ctx.db.doc(`technician_applications/${me.id}`);
  const a = tx ? await tx.get(ref) : await ref.get();
  if (a.data()?.status !== 'approved') fail('TECHNICIAN_NOT_APPROVED', 403);
  return me;
}

export async function offers(ctx: Ctx): Promise<Row[]> {
  await sweepExpired(ctx);
  const me = await requireApprovedTechnician(ctx);
  const cat = await loadCatalog(ctx);
  const snap = await ctx.db.collection('request_offers')
    .where('technicianId', '==', me.id).where('status', '==', 'pending').get();
  const rows = snap.docs.map((d) => ({ id: d.id, ...d.data() } as Row))
    .sort((a, b) => String(a.expiresAt).localeCompare(String(b.expiresAt)));
  const out: Row[] = [];
  for (const o of rows) {
    const r = await ctx.db.doc(`service_requests/${o.requestId}`).get();
    if (r.exists) out.push({ ...summary(cat, { id: r.id, ...r.data() }), offer: offerJson(o) });
  }
  return out;
}

/**
 * Accepting is atomic. The transaction reads the request, this technician's offer and every
 * other pending offer, then either assigns the request to this technician or fails. Firestore
 * retries the transaction if another technician committed first, and the retry then sees the
 * request already assigned and fails with OFFER_TAKEN. Nobody can overwrite an assignment.
 */
export async function respondToOffer(ctx: Ctx, args: Row): Promise<Row> {
  await sweepExpired(ctx);
  const accept = args.accept === true;
  const offerRef = ctx.db.doc(`request_offers/${String(args.offerId)}`);
  const result = await runTx(ctx, async (tx, out) => {
    const me = await requireApprovedTechnician(ctx, tx);
    const offerSnap = await tx.get(offerRef);
    if (!offerSnap.exists || offerSnap.data()!.technicianId !== me.id) fail('NOT_FOUND', 404);
    const o = offerSnap.data()!;
    const reqRef = ctx.db.doc(`service_requests/${o.requestId}`);
    const appRef = ctx.db.doc(`technician_applications/${me.id}`);
    const [reqSnap, pending, admins, appSnap] = await Promise.all([
      tx.get(reqRef), pendingOffersOf(ctx, tx, o.requestId), adminIds(ctx, tx), tx.get(appRef),
    ]);
    const r: Row = { id: reqSnap.id, ...reqSnap.data() };
    if (o.status !== 'pending') fail(o.status === 'expired' ? 'OFFER_EXPIRED' : 'OFFER_TAKEN', 409);
    if (o.expiresAt < iso(ctx.now())) fail('OFFER_EXPIRED', 409);

    if (!accept) {
      tx.update(offerRef, { status: 'declined', ...stamp(ctx) });
      const stillPending = pending.some((p) => p.id !== offerRef.id);
      if (!stillPending && r.status === 'submitted') {
        event(ctx, r, 'unmatched');
        writeBack(tx, ctx, reqRef, r);
        for (const a of admins) notify(tx, ctx, out, a, 'admin', 'request_unmatched', { request: r });
      }
      return { declined: true as const, r };
    }
    if (appSnap.data()?.available === false) fail('TECHNICIAN_UNAVAILABLE', 409);
    // The decisive check: only an unassigned, still-open request can be taken.
    if (r.status !== 'submitted' || r.technicianId) fail('OFFER_TAKEN', 409);
    tx.update(offerRef, { status: 'accepted', ...stamp(ctx) });
    closeOffers(tx, ctx, pending, 'taken', offerRef.id);
    r.technicianId = me.id;
    event(ctx, r, 'assigned');
    writeBack(tx, ctx, reqRef, r, { technicianId: me.id, assignedAt: iso(ctx.now()) });
    // Only the customer and the winner may read the photos from now on.
    for (const id of (r.photoIds ?? []) as string[]) {
      tx.update(ctx.db.doc(`media/${id}`), { readers: [r.customerId, me.id], ...stamp(ctx) });
    }
    notify(tx, ctx, out, r.customerId, 'customer', 'assigned', { request: r });
    return { declined: false as const, r, me };
  });
  const cat = await loadCatalog(ctx);
  if (result.declined) return summary(cat, result.r);
  return detail(ctx, result.r, result.me);
}

export async function availability(ctx: Ctx): Promise<boolean> {
  const me = await requireApprovedTechnician(ctx);
  return (await ctx.db.doc(`technician_applications/${me.id}`).get()).data()!.available !== false;
}

export async function setAvailability(ctx: Ctx, args: Row): Promise<boolean> {
  const available = args.available === true;
  await runTx(ctx, async (tx, out) => {
    const me = await requireApprovedTechnician(ctx, tx);
    const mine = await tx.get(ctx.db.collection('request_offers')
      .where('technicianId', '==', me.id).where('status', '==', 'pending'));
    const admins = available ? [] : await adminIds(ctx, tx);
    const perRequest = new Map<string, any>();
    if (!available) {
      for (const o of mine.docs) {
        const requestId = o.data().requestId as string;
        const [rs, ps] = await Promise.all([tx.get(ctx.db.doc(`service_requests/${requestId}`)), pendingOffersOf(ctx, tx, requestId)]);
        perRequest.set(requestId, { rs, ps });
      }
    }
    tx.update(ctx.db.doc(`technician_applications/${me.id}`), { available, ...stamp(ctx) });
    if (!available) {
      for (const o of mine.docs) {
        tx.update(o.ref, { status: 'declined', ...stamp(ctx) });
        const { rs, ps } = perRequest.get(o.data().requestId);
        // Hand the request back to operations when this was the last pending offer.
        if (rs.exists && rs.data().status === 'submitted' && ps.every((p: any) => p.id === o.id)) {
          const r: Row = { id: rs.id, ...rs.data() };
          event(ctx, r, 'unmatched');
          writeBack(tx, ctx, rs.ref, r);
          for (const a of admins) notify(tx, ctx, out, a, 'admin', 'request_unmatched', { request: r });
        }
      }
    }
  });
  return available;
}

export async function jobs(ctx: Ctx, args: Row): Promise<Row> {
  const me = await requireApprovedTechnician(ctx);
  const active = args.active === true;
  const cat = await loadCatalog(ctx);
  const snap = await ctx.db.collection('service_requests')
    .where('technicianId', '==', me.id).orderBy('submittedAt', 'desc').limit(200).get();
  const rows = snap.docs.map((d) => ({ id: d.id, ...d.data() } as Row)).filter((r) => FINAL.has(r.status) !== active);
  return { items: rows.map((r) => summary(cat, r)), nextCursor: null };
}

/** Moves an assigned job forward: on the way, arrived, (quote), completed. Only the assigned technician. */
export async function advanceJob(ctx: Ctx, args: Row): Promise<Row> {
  const to = String(args.to);
  const from = TECHNICIAN_STEPS[to];
  const r = await runTx(ctx, async (tx, out) => {
    const me = await requireApprovedTechnician(ctx, tx);
    const { ref, r } = await txRequest(ctx, tx, me, String(args.id));
    if (r.technicianId !== me.id || !from || !from.includes(r.status)) fail('REQUEST_STATE_CONFLICT', 409);
    let extra: Row = {};
    if (to === 'completed') {
      const amount = r.quote.amountMinor as number;
      extra = {
        payment: {
          amountMinor: amount, commissionMinor: Math.round((amount * AppRules.commissionPercent) / 100),
          at: iso(ctx.now()),
        },
        completedAt: iso(ctx.now()),
      };
    }
    event(ctx, r, to);
    writeBack(tx, ctx, ref, r, extra);
    notify(tx, ctx, out, r.customerId, 'customer', to, { request: r });
    return { ...r, ...extra, me };
  });
  return detail(ctx, r, r.me);
}

export async function sendQuote(ctx: Ctx, args: Row): Promise<Row> {
  const amount = Number(args.amountMinor);
  if (!Number.isInteger(amount) || amount <= 0 || amount > 10000000) fail('VALIDATION_FAILED');
  const note = String(args.note ?? '').trim();
  const r = await runTx(ctx, async (tx, out) => {
    const me = await requireApprovedTechnician(ctx, tx);
    const { ref, r } = await txRequest(ctx, tx, me, String(args.id));
    if (r.technicianId !== me.id || !['arrived', 'quote_rejected'].includes(r.status)) fail('REQUEST_STATE_CONFLICT', 409);
    const quote = { amountMinor: amount, ...(note ? { note } : {}), status: 'pending', at: iso(ctx.now()) };
    event(ctx, r, 'quoted');
    writeBack(tx, ctx, ref, r, { quote });
    notify(tx, ctx, out, r.customerId, 'customer', 'quoted', { request: r });
    return { ...r, quote, me };
  });
  return detail(ctx, r, r.me);
}

/** Collected cash and commission owed, from completed jobs. */
export async function earnings(ctx: Ctx): Promise<Row> {
  const me = await requireApprovedTechnician(ctx);
  const snap = await ctx.db.collection('service_requests').where('technicianId', '==', me.id).get();
  let collected = 0, commission = 0, count = 0;
  for (const d of snap.docs) {
    const p = d.data().payment;
    if (p) { collected += p.amountMinor; commission += p.commissionMinor; count++; }
  }
  const ratings = await ratingsOf(ctx, me.id);
  return {
    jobs: count, collectedMinor: collected, commissionMinor: commission,
    rating: ratings.length ? ratings.reduce((a, b) => a + b, 0) / ratings.length : null,
    ratingCount: ratings.length,
  };
}

export { offerId };
