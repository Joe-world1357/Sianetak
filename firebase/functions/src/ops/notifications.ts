import { Ctx, Row, requireUser } from '../ctx';

export async function list(ctx: Ctx): Promise<Row[]> {
  const me = await requireUser(ctx);
  const snap = await ctx.db.collection('notifications').where('userId', '==', me.id).get();
  return snap.docs
    .map((d) => ({ id: d.id, ...d.data() } as Row))
    .filter((n) => !n.audience || n.audience === me.role)
    .sort((a, b) => String(b.at).localeCompare(String(a.at)))
    .slice(0, 100)
    .map((n) => ({
      id: n.id, type: n.type, at: n.at, read: n.read === true,
      requestId: n.requestId ?? null, reference: n.reference ?? null, applicationId: n.applicationId ?? null,
    }));
}

export async function markAllRead(ctx: Ctx): Promise<void> {
  const me = await requireUser(ctx);
  const snap = await ctx.db.collection('notifications')
    .where('userId', '==', me.id).where('read', '==', false).get();
  const batch = ctx.db.batch();
  for (const d of snap.docs) {
    if (!d.data().audience || d.data().audience === me.role) batch.update(d.ref, { read: true });
  }
  await batch.commit();
}
