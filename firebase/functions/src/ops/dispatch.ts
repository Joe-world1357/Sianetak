import { Transaction } from 'firebase-admin/firestore';
import { Ctx, Out, Row, adminIds, iso, notify, notifyAdmins, runTx, stamp } from '../ctx';
import { AppRules } from '../rules';

export const offerId = (requestId: string, techId: string) => `${requestId}_${techId}`;

/** Timeline event appended in place on a plain row (the caller writes the row). */
export function event(ctx: Ctx, r: Row, status: string, note?: string): void {
  r.status = status;
  r.timeline = [...(r.timeline ?? []), { status, at: iso(ctx.now()), ...(note ? { note } : {}) }];
  r.isOpen = !['completed', 'cancelled'].includes(status);
}

/**
 * Approved, available technicians who cover the request's category and area, excluding the
 * customer. Reads inside the transaction.
 */
export async function eligibleTechnicians(ctx: Ctx, tx: Transaction, r: Row, categoryId: string): Promise<string[]> {
  const snap = await tx.get(
    ctx.db.collection('technician_applications').where('specialtyIds', 'array-contains', categoryId),
  );
  return snap.docs
    .filter((d) => {
      const a = d.data();
      return a.status === 'approved' && a.available !== false && a.userId !== r.customerId
        && (a.areaIds as string[]).includes(r.areaId);
    })
    .map((d) => d.data().userId as string);
}

/**
 * Real-time matching: every eligible technician gets an offer at once (a document they can
 * listen to); the first to accept wins, atomically (see jobs.respondToOffer). With nobody
 * eligible the request goes to operations as `unmatched`.
 */
export function dispatch(
  tx: Transaction, ctx: Ctx, out: Out, r: Row, technicians: string[], admins: string[],
): void {
  if (technicians.length === 0) {
    event(ctx, r, 'unmatched');
    notifyAdmins(tx, ctx, out, admins, 'request_unmatched', { request: r });
    return;
  }
  const now = ctx.now();
  const expires = new Date(now.getTime() + AppRules.offerMinutes * 60000);
  for (const t of technicians) {
    tx.set(ctx.db.doc(`request_offers/${offerId(r.id, t)}`), {
      requestId: r.id, technicianId: t, status: 'pending',
      createdAt: iso(now), expiresAt: iso(expires), ...stamp(ctx, true),
    });
    notify(tx, ctx, out, t, 'technician', 'new_offer', { request: r });
  }
}

/** Closes every pending offer of [requestId] with [status] (reads, then writes: call before other writes). */
export function closeOffers(tx: Transaction, ctx: Ctx, pending: FirebaseFirestore.QueryDocumentSnapshot[], status: string, except?: string) {
  for (const o of pending) if (o.id !== except) tx.update(o.ref, { status, ...stamp(ctx) });
}

export async function pendingOffersOf(ctx: Ctx, tx: Transaction, requestId: string) {
  const s = await tx.get(ctx.db.collection('request_offers').where('requestId', '==', requestId).where('status', '==', 'pending'));
  return s.docs;
}

/**
 * Expires lapsed offers; a request whose offers all lapsed falls back to operations.
 * Called by the scheduled sweep and cheaply before reads, so an idle app stays honest.
 */
export async function sweepExpired(ctx: Ctx): Promise<number> {
  const nowIso = iso(ctx.now());
  const due = await ctx.db.collection('request_offers').where('status', '==', 'pending').where('expiresAt', '<', nowIso).get();
  if (due.empty) return 0;
  const requestIds = [...new Set(due.docs.map((d) => d.data().requestId as string))];
  for (const requestId of requestIds) {
    await runTx(ctx, async (tx, out) => {
      const reqRef = ctx.db.doc(`service_requests/${requestId}`);
      const [reqSnap, pending] = await Promise.all([tx.get(reqRef), pendingOffersOf(ctx, tx, requestId)]);
      const admins = await adminIds(ctx, tx);
      const expired = pending.filter((o) => (o.data().expiresAt as string) < nowIso);
      if (!expired.length) return;
      for (const o of expired) tx.update(o.ref, { status: 'expired', ...stamp(ctx) });
      const stillPending = pending.length > expired.length;
      if (reqSnap.exists && reqSnap.data()!.status === 'submitted' && !stillPending) {
        const r: Row = { id: reqSnap.id, ...reqSnap.data() };
        event(ctx, r, 'unmatched');
        tx.update(reqRef, { status: r.status, timeline: r.timeline, isOpen: true, ...stamp(ctx) });
        notifyAdmins(tx, ctx, out, admins, 'request_unmatched', { request: r });
      }
    });
  }
  return due.size;
}
