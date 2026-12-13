import { Firestore, Transaction, Timestamp, FieldValue } from 'firebase-admin/firestore';
import { fail } from './errors';

export type Row = Record<string, any>;

export interface Push {
  userId: string;
  type: string;
  requestId?: string;
  reference?: string;
  applicationId?: string;
}

/** Everything an operation needs; tests build one with a fixed clock and a recording push sender. */
export interface Ctx {
  db: Firestore;
  uid: string;
  now: () => Date;
  /** Sends push notifications; called only after the database change committed. */
  sendPush: (pushes: Push[]) => Promise<void>;
}

/** Collects what to send after a transaction commits. Created fresh per transaction attempt. */
export interface Out {
  pushes: Push[];
}

export const iso = (d: Date) => d.toISOString();

export interface Viewer {
  id: string;
  /** The role the account is acting in now. */
  role: 'customer' | 'technician' | 'admin';
  accountRole: 'customer' | 'technician' | 'admin';
  doc: Row;
}

export const SWITCHABLE = ['customer', 'technician'];

export function viewerFromDoc(id: string, u: Row | undefined): Viewer {
  if (!u) fail('UNAUTHENTICATED', 401);
  if (u.disabled === true) fail('ACCOUNT_DISABLED', 403);
  const accountRole = u.role as Viewer['accountRole'];
  const acting = u.actingAs;
  const role =
    SWITCHABLE.includes(accountRole) && SWITCHABLE.includes(acting) ? (acting as Viewer['role']) : accountRole;
  return { id, role, accountRole, doc: u };
}

/** Loads the signed-in account (inside the transaction when [tx] is given) and checks its acting role. */
export async function requireUser(ctx: Ctx, roles?: string[], tx?: Transaction): Promise<Viewer> {
  const ref = ctx.db.doc(`users/${ctx.uid}`);
  const snap = tx ? await tx.get(ref) : await ref.get();
  const v = viewerFromDoc(ctx.uid, snap.data());
  if (roles && !roles.includes(v.role)) fail('FORBIDDEN', 403);
  return v;
}

export function stamp(ctx: Ctx, creating = false): Row {
  const t = Timestamp.fromDate(ctx.now());
  return creating ? { createdAt: t, updatedAt: t } : { updatedAt: t };
}

/** Writes an in-app notification (inside a transaction) and queues its push. */
export function notify(
  tx: Transaction,
  ctx: Ctx,
  out: Out,
  userId: string,
  audience: 'customer' | 'technician' | 'admin',
  type: string,
  extra: { request?: Row; applicationId?: string } = {},
): void {
  const ref = ctx.db.collection('notifications').doc();
  const requestId = extra.request?.id as string | undefined;
  const reference = extra.request?.reference as string | undefined;
  tx.set(ref, {
    userId, audience, type,
    ...(requestId ? { requestId, reference } : {}),
    ...(extra.applicationId ? { applicationId: extra.applicationId } : {}),
    at: iso(ctx.now()), read: false, ...stamp(ctx, true),
  });
  out.pushes.push({ userId, type, requestId, reference, applicationId: extra.applicationId });
}

export async function adminIds(ctx: Ctx, tx: Transaction): Promise<string[]> {
  const snap = await tx.get(ctx.db.collection('users').where('role', '==', 'admin'));
  return snap.docs.map((d) => d.id);
}

export function notifyAdmins(
  tx: Transaction, ctx: Ctx, out: Out, admins: string[], type: string,
  extra: { request?: Row; applicationId?: string } = {},
): void {
  for (const id of admins) notify(tx, ctx, out, id, 'admin', type, extra);
}

/** Runs [body] in a transaction, then sends the pushes it queued (once, after commit). */
export async function runTx<T>(ctx: Ctx, body: (tx: Transaction, out: Out) => Promise<T>): Promise<T> {
  let outFinal: Out = { pushes: [] };
  const result = await ctx.db.runTransaction(async (tx) => {
    const out: Out = { pushes: [] };
    const r = await body(tx, out);
    outFinal = out;
    return r;
  });
  if (outFinal.pushes.length) {
    try { await ctx.sendPush(outFinal.pushes); } catch (e) { console.error('push failed', e); }
  }
  return result;
}

export { FieldValue, Timestamp };
