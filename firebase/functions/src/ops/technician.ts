import { Ctx, Row, adminIds, iso, notify, notifyAdmins, requireUser, runTx, stamp } from '../ctx';
import { fail } from '../errors';
import { Catalog, areaJson, loadCatalog } from '../catalog-read';

const REQUIREMENTS = { minDocuments: 0, maxDocuments: 5, uploadsAvailable: true };

export async function applicationJson(ctx: Ctx, cat: Catalog, a: Row): Promise<Row> {
  const docs: Row[] = [];
  for (const d of (a.documents ?? []) as Row[]) {
    const m = await ctx.db.doc(`media/${d.mediaId}`).get();
    if (m.exists) docs.push({ id: m.id, kind: d.kind, contentType: m.data()!.contentType, byteSize: m.data()!.byteSize });
  }
  return {
    id: a.id, status: a.status, fullName: a.fullName, yearsOfExperience: a.yearsOfExperience ?? null,
    bio: a.bio ?? null,
    specialties: (a.specialtyIds as string[]).filter((id) => cat.categories.has(id))
      .map((id) => { const c = cat.categories.get(id)!; return { id: c.id, slug: c.slug, name: c.name }; }),
    serviceAreas: (a.areaIds as string[]).filter((id) => cat.areas.has(id)).map((id) => areaJson(cat, id)),
    documents: docs,
    submittedAt: a.submittedAt, reviewedAt: a.reviewedAt ?? null, decisionReason: a.decisionReason ?? null,
    canResubmit: a.status === 'rejected', eligibleForWork: a.status === 'approved',
  };
}

export async function ownApplication(ctx: Ctx): Promise<Row> {
  await requireUser(ctx, ['technician']);
  const s = await ctx.db.doc(`technician_applications/${ctx.uid}`).get();
  const cat = await loadCatalog(ctx);
  return {
    application: s.exists ? await applicationJson(ctx, cat, { id: s.id, ...s.data() }) : null,
    requirements: REQUIREMENTS,
  };
}

export async function submitApplication(ctx: Ctx, args: Row): Promise<Row> {
  const body = (args.body ?? args) as Row;
  const cat = await loadCatalog(ctx);
  const fullName = String(body.fullName ?? '').trim();
  const specialties = ((body.specialtyCategoryIds ?? []) as string[]);
  const areaIds = ((body.serviceAreaIds ?? []) as string[]);
  if (fullName.length < 3 || fullName.length > 80 || !specialties.length || !areaIds.length) fail('VALIDATION_FAILED');
  if (specialties.some((id) => !cat.categories.has(id))) fail('CATEGORY_NOT_AVAILABLE', 422);
  if (areaIds.some((id) => !cat.areas.has(id))) fail('AREA_NOT_AVAILABLE', 422);
  const documents = ((body.documents ?? []) as Row[]).map((d) => ({ mediaId: String(d.mediaId), kind: String(d.kind ?? 'other') }));
  if (documents.length > REQUIREMENTS.maxDocuments) fail('MEDIA_TOO_MANY', 422);
  const years = body.yearsOfExperience == null ? null : Number(body.yearsOfExperience);
  if (years != null && (!Number.isInteger(years) || years < 0 || years > 60)) fail('VALIDATION_FAILED');
  const bio = body.bio == null ? null : String(body.bio).trim().slice(0, 500);

  const result = await runTx(ctx, async (tx, out) => {
    const me = await requireUser(ctx, ['technician'], tx);
    const ref = ctx.db.doc(`technician_applications/${me.id}`);
    const mediaRefs = documents.map((d) => ctx.db.doc(`media/${d.mediaId}`));
    const [existing, admins, ...media] = await Promise.all([tx.get(ref), adminIds(ctx, tx), ...mediaRefs.map((r) => tx.get(r))]);
    if (existing.exists && existing.data()!.status !== 'rejected') fail('APPLICATION_ALREADY_SUBMITTED', 409);
    for (const m of media) {
      const d = m.data();
      if (!d || d.ownerId !== me.id || d.purpose !== 'technician_document') fail('MEDIA_INVALID', 422);
    }
    const now = iso(ctx.now());
    const history = [...(existing.data()?.history ?? []), { action: existing.exists ? 'resubmitted' : 'submitted', at: now }];
    const row = {
      userId: me.id, status: 'pending_review', fullName, yearsOfExperience: years, bio,
      specialtyIds: specialties, areaIds, documents, submittedAt: now, reviewedAt: null, decisionReason: null,
      history, available: existing.data()?.available ?? true,
    };
    tx.set(ref, { ...row, ...stamp(ctx, !existing.exists) }, { merge: true });
    for (const r of mediaRefs) tx.update(r, { attached: true, readers: [me.id], ...stamp(ctx) });
    notifyAdmins(tx, ctx, out, admins, 'application_submitted', { applicationId: me.id });
    return { id: me.id, ...row };
  });
  return { application: await applicationJson(ctx, cat, result) };
}

export async function serviceAreas(ctx: Ctx): Promise<Row[]> {
  const cat = await loadCatalog(ctx);
  return [...cat.areas.values()].filter((a) => a.active !== false).map((a) => areaJson(cat, a.id));
}

export { notify };
