import { getAuth } from 'firebase-admin/auth';
import { Ctx, Row, Viewer, requireUser, runTx, stamp, iso, SWITCHABLE, viewerFromDoc } from '../ctx';
import { fail } from '../errors';
import { isStrongPassword, normalizeEgyptMobile } from '../rules';

export function userJson(v: Viewer, technicianStatus?: string): Row {
  return {
    id: v.id,
    phone: v.doc.phone,
    email: v.doc.email,
    name: v.doc.name,
    role: v.role,
    accountRole: v.accountRole,
    roles: SWITCHABLE.includes(v.accountRole) ? [...SWITCHABLE] : [v.accountRole],
    ...(v.role === 'technician' ? { technicianStatus: technicianStatus ?? 'not_submitted' } : {}),
  };
}

async function technicianStatus(ctx: Ctx, uid: string): Promise<string> {
  const a = await ctx.db.doc(`technician_applications/${uid}`).get();
  return (a.data()?.status as string) ?? 'not_submitted';
}

function validName(name: unknown): string {
  const n = String(name ?? '').trim();
  if (n.length < 2 || n.length > 80) fail('VALIDATION_FAILED');
  return n;
}

/** The signed-in account's profile; UNAUTHENTICATED when no profile exists yet. */
export async function me(ctx: Ctx): Promise<Row> {
  const v = await requireUser(ctx);
  return userJson(v, await technicianStatus(ctx, v.id));
}

/**
 * Creates the profile for a Firebase Auth account the app just created (email + password).
 * Self-service sign-up offers customer and technician only. Phone numbers are unique.
 */
export async function register(ctx: Ctx, args: Row, email: string | undefined): Promise<Row> {
  const role = String(args.role);
  if (!['customer', 'technician'].includes(role)) fail('FORBIDDEN', 403);
  const name = validName(args.name);
  const phone = normalizeEgyptMobile(String(args.phone ?? '')) ?? fail('INVALID_PHONE', 422);
  if (!email) fail('VALIDATION_FAILED');
  const v = await runTx(ctx, async (tx) => {
    const userRef = ctx.db.doc(`users/${ctx.uid}`);
    const phoneRef = ctx.db.doc(`phones/${phone.replace('+', '')}`);
    const [u, p] = await Promise.all([tx.get(userRef), tx.get(phoneRef)]);
    if (u.exists) fail('ACCOUNT_EXISTS', 409);
    if (p.exists) fail('PHONE_TAKEN', 409);
    const doc = { name, phone, email: email.toLowerCase(), role, locale: 'ar', ...stamp(ctx, true) };
    tx.set(userRef, doc);
    tx.set(phoneRef, { uid: ctx.uid });
    return viewerFromDoc(ctx.uid, doc);
  });
  return userJson(v, v.role === 'technician' ? 'not_submitted' : undefined);
}

export async function hasAdmin(ctx: Ctx): Promise<boolean> {
  return (await ctx.db.doc('meta/app').get()).data()?.hasAdmin === true;
}

/**
 * First-run only: the signed-in account becomes the first administrator. Requires the setup
 * code configured on the server (ADMIN_SETUP_CODE), so a stranger cannot claim a fresh project.
 */
export async function setupAdmin(ctx: Ctx, args: Row, email: string | undefined): Promise<Row> {
  const code = process.env.ADMIN_SETUP_CODE;
  if (!code || String(args.code ?? '') !== code) fail('FORBIDDEN', 403);
  const name = validName(args.name);
  const phone = normalizeEgyptMobile(String(args.phone ?? '')) ?? fail('INVALID_PHONE', 422);
  if (!email) fail('VALIDATION_FAILED');
  const v = await runTx(ctx, async (tx) => {
    const meta = ctx.db.doc('meta/app');
    const userRef = ctx.db.doc(`users/${ctx.uid}`);
    const phoneRef = ctx.db.doc(`phones/${phone.replace('+', '')}`);
    const [m, u, p] = await Promise.all([tx.get(meta), tx.get(userRef), tx.get(phoneRef)]);
    if (m.data()?.hasAdmin === true) fail('ADMIN_EXISTS', 409);
    if (u.exists || p.exists) fail('PHONE_TAKEN', 409);
    const doc = { name, phone, email: email.toLowerCase(), role: 'admin', locale: 'ar', ...stamp(ctx, true) };
    tx.set(userRef, doc);
    tx.set(phoneRef, { uid: ctx.uid });
    tx.set(meta, { hasAdmin: true }, { merge: true });
    return viewerFromDoc(ctx.uid, doc);
  });
  return userJson(v);
}

/** An administrator adds another administrator (creates their Auth account and profile). */
export async function createAdmin(ctx: Ctx, args: Row): Promise<Row> {
  await requireUser(ctx, ['admin']);
  const name = validName(args.name);
  const email = String(args.email ?? '').trim().toLowerCase();
  const phone = normalizeEgyptMobile(String(args.phone ?? '')) ?? fail('INVALID_PHONE', 422);
  const password = String(args.password ?? '');
  if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) fail('INVALID_EMAIL', 422);
  if (!isStrongPassword(password)) fail('WEAK_PASSWORD', 422);
  const phoneRef = ctx.db.doc(`phones/${phone.replace('+', '')}`);
  if ((await phoneRef.get()).exists) fail('PHONE_TAKEN', 409);
  let uid: string;
  try {
    uid = (await getAuth().createUser({ email, password, displayName: name })).uid;
  } catch (e: any) {
    if (e?.code === 'auth/email-already-exists') fail('EMAIL_TAKEN', 409);
    throw e;
  }
  const doc = { name, phone, email, role: 'admin', locale: 'ar', createdBy: ctx.uid, ...stamp(ctx, true) };
  await ctx.db.runTransaction(async (tx) => {
    tx.set(ctx.db.doc(`users/${uid}`), doc);
    tx.set(phoneRef, { uid });
  });
  return userJson(viewerFromDoc(uid, doc));
}

export async function updateName(ctx: Ctx, args: Row): Promise<Row> {
  const name = validName(args.name);
  const v = await requireUser(ctx);
  await ctx.db.doc(`users/${v.id}`).update({ name, ...stamp(ctx) });
  return userJson(viewerFromDoc(v.id, { ...v.doc, name }), await technicianStatus(ctx, v.id));
}

/** Multi-role accounts: a customer or technician account switches the role it acts in. */
export async function switchRole(ctx: Ctx, args: Row): Promise<Row> {
  const role = String(args.role);
  const v = await requireUser(ctx);
  if (!SWITCHABLE.includes(v.accountRole) || !SWITCHABLE.includes(role)) fail('FORBIDDEN', 403);
  const actingAs = role === v.accountRole ? null : role;
  await ctx.db.doc(`users/${v.id}`).update({ actingAs, ...stamp(ctx) });
  const doc = { ...v.doc, actingAs };
  const nv = viewerFromDoc(v.id, doc);
  return userJson(nv, await technicianStatus(ctx, v.id));
}

/** Stores the device's push token (and language) so this account can receive notifications. */
export async function registerDevice(ctx: Ctx, args: Row): Promise<void> {
  const v = await requireUser(ctx);
  const token = String(args.token ?? '');
  const locale = args.locale === 'en' ? 'en' : 'ar';
  const { FieldValue } = await import('firebase-admin/firestore');
  await ctx.db.doc(`users/${v.id}`).update({
    ...(token ? { fcmTokens: FieldValue.arrayUnion(token) } : {}), locale, ...stamp(ctx),
  });
}

export async function unregisterDevice(ctx: Ctx, args: Row): Promise<void> {
  const token = String(args.token ?? '');
  if (!token) return;
  const { FieldValue } = await import('firebase-admin/firestore');
  const ref = ctx.db.doc(`users/${ctx.uid}`);
  if ((await ref.get()).exists) await ref.update({ fcmTokens: FieldValue.arrayRemove(token) });
}

/** Admin: every account of a role (customers, technicians, admins), newest first. */
export async function listUsers(ctx: Ctx, args: Row): Promise<Row[]> {
  await requireUser(ctx, ['admin']);
  const role = String(args.role ?? 'customer');
  const snap = await ctx.db.collection('users').where('role', '==', role).get();
  return snap.docs
    .map((d) => ({
      id: d.id, name: d.data().name, phone: d.data().phone, email: d.data().email,
      role: d.data().role, disabled: d.data().disabled === true,
      createdAt: d.data().createdAt?.toDate?.().toISOString() ?? null,
    }))
    .sort((a, b) => String(b.createdAt).localeCompare(String(a.createdAt)));
}

/** Admin: disables or re-enables an account (also blocks Firebase sign-in). */
export async function setUserDisabled(ctx: Ctx, args: Row): Promise<Row> {
  const admin = await requireUser(ctx, ['admin']);
  const id = String(args.userId);
  if (id === admin.id) fail('FORBIDDEN', 403);
  const ref = ctx.db.doc(`users/${id}`);
  const u = await ref.get();
  if (!u.exists) fail('NOT_FOUND', 404);
  if (u.data()!.role === 'admin') fail('FORBIDDEN', 403);
  const disabled = args.disabled === true;
  await ref.update({ disabled, ...stamp(ctx) });
  await getAuth().updateUser(id, { disabled });
  if (disabled) await getAuth().revokeRefreshTokens(id);
  return { id, disabled };
}

export { iso };
