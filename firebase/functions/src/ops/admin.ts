import { Ctx, Row, adminIds, iso, notify, requireUser, runTx, stamp } from '../ctx';
import { fail } from '../errors';
import { loadCatalog } from '../catalog-read';
import { detail, person, ratingsOf, summary } from '../views';
import { closeOffers, dispatch, eligibleTechnicians, event, pendingOffersOf, sweepExpired } from './dispatch';
import { applicationJson } from './technician';
import { writeBack } from './requests';

export async function listApplications(ctx: Ctx, args: Row): Promise<Row[]> {
  await requireUser(ctx, ['admin']);
  const snap = await ctx.db.collection('technician_applications').where('status', '==', String(args.status)).get();
  return snap.docs.map((d) => d.data())
    .sort((a, b) => String(b.submittedAt).localeCompare(String(a.submittedAt)))
    .map((a) => ({
      id: a.userId, status: a.status, fullName: a.fullName, specialtyCount: a.specialtyIds.length,
      areaCount: a.areaIds.length, documentCount: a.documents.length, submittedAt: a.submittedAt,
    }));
}

async function review(ctx: Ctx, a: Row): Promise<Row> {
  const cat = await loadCatalog(ctx);
  const u = (await ctx.db.doc(`users/${a.userId}`).get()).data() ?? {};
  return {
    ...(await applicationJson(ctx, cat, a)),
    applicant: { phone: u.phone, accountName: u.name, email: u.email ?? null },
    history: a.history ?? [],
  };
}

export async function getApplication(ctx: Ctx, args: Row): Promise<Row> {
  await requireUser(ctx, ['admin']);
  const s = await ctx.db.doc(`technician_applications/${String(args.id)}`).get();
  if (!s.exists) fail('APPLICATION_NOT_FOUND', 404);
  return review(ctx, { id: s.id, ...s.data() });
}

/** Verify (approve), reject or suspend a technician. Only administrators; reasons are required to reject/suspend. */
export async function decideApplication(ctx: Ctx, args: Row): Promise<Row> {
  const action = String(args.action);
  const text = String(args.reason ?? '').trim();
  const a = await runTx(ctx, async (tx, out) => {
    const me = await requireUser(ctx, ['admin'], tx);
    const ref = ctx.db.doc(`technician_applications/${String(args.id)}`);
    const s = await tx.get(ref);
    if (!s.exists) fail('APPLICATION_NOT_FOUND', 404);
    const a: Row = { id: s.id, ...s.data() };
    if (a.userId === me.id) fail('CANNOT_REVIEW_OWN_APPLICATION', 403);
    const from = a.status as string;
    const to =
      action === 'approve' && (from === 'pending_review' || from === 'suspended') ? 'approved'
      : action === 'reject' && from === 'pending_review' ? 'rejected'
      : action === 'suspend' && from === 'approved' ? 'suspended'
      : fail('APPLICATION_STATE_CONFLICT', 409);
    if (action !== 'approve' && !text) fail('VALIDATION_FAILED');
    const now = iso(ctx.now());
    const history = [...(a.history ?? []), { action: to, at: now, ...(text ? { reason: text } : {}) }];
    const upd = { status: to, reviewedAt: now, decisionReason: action === 'approve' ? null : text, history };
    tx.update(ref, { ...upd, ...stamp(ctx) });
    notify(tx, ctx, out, a.userId, 'technician', `application_${to}`, { applicationId: a.id });
    return { ...a, ...upd };
  });
  return review(ctx, a);
}

export async function adminOverview(ctx: Ctx): Promise<Row> {
  await sweepExpired(ctx);
  await requireUser(ctx, ['admin']);
  const [reqs, apps] = await Promise.all([
    ctx.db.collection('service_requests').select('status', 'payment', 'problem').get(),
    ctx.db.collection('technician_applications').select('status').get(),
  ]);
  const counts: Record<string, number> = {};
  let commission = 0, openProblems = 0;
  for (const d of reqs.docs) {
    const r = d.data();
    counts[r.status] = (counts[r.status] ?? 0) + 1;
    if (r.payment) commission += r.payment.commissionMinor;
    if (r.problem?.status === 'open') openProblems++;
  }
  const appCount = (s: string) => apps.docs.filter((d) => d.data().status === s).length;
  return {
    statusCounts: counts, pendingApplications: appCount('pending_review'),
    approvedTechnicians: appCount('approved'), commissionMinor: commission, openProblems,
  };
}

export async function adminRequests(ctx: Ctx, args: Row): Promise<Row[]> {
  await sweepExpired(ctx);
  await requireUser(ctx, ['admin']);
  const statuses = new Set((args.statuses ?? []) as string[]);
  const cat = await loadCatalog(ctx);
  const snap = await ctx.db.collection('service_requests').orderBy('submittedAt', 'desc').limit(500).get();
  return snap.docs.map((d) => ({ id: d.id, ...d.data() } as Row))
    .filter((r) => !statuses.size || statuses.has(r.status))
    .filter((r) => args.openProblems !== true || r.problem?.status === 'open')
    .map((r) => summary(cat, r));
}

export async function resolveProblem(ctx: Ctx, args: Row): Promise<Row> {
  const resolution = String(args.resolution ?? '').trim();
  if (resolution.length < 5 || resolution.length > 500) fail('VALIDATION_FAILED');
  const me = await requireUser(ctx, ['admin']);
  const r = await runTx(ctx, async (tx, out) => {
    const ref = ctx.db.doc(`service_requests/${String(args.requestId)}`);
    const s = await tx.get(ref);
    if (!s.exists) fail('REQUEST_NOT_FOUND', 404);
    const r: Row = { id: s.id, ...s.data() };
    if (r.problem?.status !== 'open') fail('REQUEST_STATE_CONFLICT', 409);
    const problem = { ...r.problem, status: 'resolved', resolution, resolvedAt: iso(ctx.now()) };
    tx.update(ref, { problem, ...stamp(ctx) });
    notify(tx, ctx, out, r.customerId, 'customer', 'problem_resolved', { request: r });
    if (r.technicianId) notify(tx, ctx, out, r.technicianId, 'technician', 'problem_resolved', { request: r });
    return { ...r, problem };
  });
  return detail(ctx, r, me);
}

export async function assignableTechnicians(ctx: Ctx, args: Row): Promise<Row[]> {
  await requireUser(ctx, ['admin']);
  const s = await ctx.db.doc(`service_requests/${String(args.requestId)}`).get();
  if (!s.exists) fail('REQUEST_NOT_FOUND', 404);
  const r: Row = { id: s.id, ...s.data() };
  const ids = await ctx.db.runTransaction((tx) => eligibleTechnicians(ctx, tx, r, r.categoryId));
  return Promise.all(ids.map((id) => person(ctx, id, true)));
}

/** Operations fallback: assign a request nobody accepted to an eligible technician. */
export async function assign(ctx: Ctx, args: Row): Promise<Row> {
  const me = await requireUser(ctx, ['admin']);
  const technicianId = String(args.technicianId);
  const r = await runTx(ctx, async (tx, out) => {
    const ref = ctx.db.doc(`service_requests/${String(args.requestId)}`);
    const s = await tx.get(ref);
    if (!s.exists) fail('REQUEST_NOT_FOUND', 404);
    const r: Row = { id: s.id, ...s.data() };
    if (!['submitted', 'unmatched'].includes(r.status) || r.technicianId) fail('REQUEST_STATE_CONFLICT', 409);
    const [eligible, pending] = await Promise.all([eligibleTechnicians(ctx, tx, r, r.categoryId), pendingOffersOf(ctx, tx, r.id)]);
    if (!eligible.includes(technicianId)) fail('TECHNICIAN_NOT_ELIGIBLE', 422);
    closeOffers(tx, ctx, pending, 'taken');
    r.technicianId = technicianId;
    event(ctx, r, 'assigned', 'admin');
    writeBack(tx, ctx, ref, r, { technicianId, assignedAt: iso(ctx.now()) });
    for (const id of (r.photoIds ?? []) as string[]) {
      tx.update(ctx.db.doc(`media/${id}`), { readers: [r.customerId, technicianId], ...stamp(ctx) });
    }
    notify(tx, ctx, out, technicianId, 'technician', 'assigned_by_admin', { request: r });
    notify(tx, ctx, out, r.customerId, 'customer', 'assigned', { request: r });
    return r;
  });
  return detail(ctx, r, me);
}

export { adminIds, dispatch, ratingsOf };
