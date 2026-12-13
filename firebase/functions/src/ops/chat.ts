import { Ctx, Row, notify, requireUser, runTx, stamp, iso } from '../ctx';
import { fail } from '../errors';
import { FINAL } from '../rules';
import { loadRequest, canSee } from '../views';

const chatVisible = (me: Row, r: Row) =>
  me.role === 'admin' || (r.technicianId && (r.customerId === me.id || r.technicianId === me.id));

export async function messages(ctx: Ctx, args: Row): Promise<Row[]> {
  const me = await requireUser(ctx);
  const r = await loadRequest(ctx, String(args.id));
  if (!r || !(await canSee(ctx, me, r))) fail('REQUEST_NOT_FOUND', 404);
  if (!chatVisible(me, r)) fail('FORBIDDEN', 403);
  const snap = await ctx.db.collection(`service_requests/${r.id}/messages`).orderBy('at').get();
  const roles = new Map<string, string>();
  const roleOf = async (id: string) => {
    if (id === r.customerId) return 'customer';
    if (id === r.technicianId) return 'technician';
    if (!roles.has(id)) roles.set(id, (await ctx.db.doc(`users/${id}`).get()).data()?.role ?? 'admin');
    return roles.get(id)!;
  };
  const out: Row[] = [];
  for (const d of snap.docs) {
    const m = d.data();
    out.push({ id: d.id, text: m.text, at: m.at, senderId: m.senderId, senderRole: await roleOf(m.senderId), mine: m.senderId === me.id });
  }
  return out;
}

export async function sendMessage(ctx: Ctx, args: Row): Promise<void> {
  const me = await requireUser(ctx, ['customer', 'technician']);
  const text = String(args.text ?? '').trim();
  if (!text || text.length > 1000) fail('VALIDATION_FAILED');
  await runTx(ctx, async (tx, out) => {
    const reqRef = ctx.db.doc(`service_requests/${String(args.id)}`);
    const s = await tx.get(reqRef);
    if (!s.exists) fail('REQUEST_NOT_FOUND', 404);
    const r: Row = { id: s.id, ...s.data() };
    if (r.customerId !== me.id && r.technicianId !== me.id) fail('REQUEST_NOT_FOUND', 404);
    if (!chatVisible(me, r) || FINAL.has(r.status)) fail('FORBIDDEN', 403);
    const other = me.id === r.customerId ? r.technicianId : r.customerId;
    const otherAudience = me.id === r.customerId ? 'technician' : 'customer';
    const unread = await tx.get(ctx.db.collection('notifications')
      .where('userId', '==', other).where('type', '==', 'message').where('read', '==', false));
    const hasUnread = unread.docs.some((d) => d.data().requestId === r.id);
    tx.set(ctx.db.collection(`service_requests/${r.id}/messages`).doc(), {
      senderId: me.id, text, at: iso(ctx.now()), ...stamp(ctx, true),
    });
    // Touching the request wakes the other side's live listener.
    tx.update(reqRef, { lastMessageAt: iso(ctx.now()), ...stamp(ctx) });
    if (!hasUnread) notify(tx, ctx, out, other, otherAudience, 'message', { request: r });
  });
}
