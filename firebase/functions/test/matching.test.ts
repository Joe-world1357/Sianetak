import { as, reset, makeUser, approvedTech, submission, pushes, advance, testDb } from './helpers';
import { handle } from '../src/api';

const call = (uid: string, op: string, args: Record<string, unknown> = {}) => handle(as(uid), op, args, {});
const code = async (p: Promise<unknown>) => p.then(() => 'ok', (e) => e?.details?.code ?? e.message);

beforeEach(async () => {
  await reset();
  await makeUser('cust', 'customer');
  await makeUser('admin1', 'admin');
});

test('a submitted request is saved and offered to every eligible technician', async () => {
  await approvedTech('t1'); await approvedTech('t2'); await approvedTech('t3');
  await approvedTech('far', { areas: ['area-kima'] });          // wrong area
  await approvedTech('elec', { categories: ['cat-electrical'] }); // wrong specialty
  const d: any = await call('cust', 'submitRequest', submission());
  expect(d.status).toBe('submitted');
  const offers = await testDb().collection('request_offers').where('requestId', '==', d.id).get();
  expect(offers.docs.map((o) => o.data().technicianId).sort()).toEqual(['t1', 't2', 't3']);
  expect(pushes.filter((p) => p.type === 'new_offer').map((p) => p.userId).sort()).toEqual(['t1', 't2', 't3']);
  // The offered technician sees the area but not the exact address.
  const seen: any = await call('t1', 'getRequest', { id: d.id });
  expect(seen.location.details).toBe('');
  expect((await call('t1', 'offers') as any[]).length).toBe(1);
  expect(await code(call('elec', 'getRequest', { id: d.id }))).toBe('REQUEST_NOT_FOUND');
});

test('submitting is idempotent', async () => {
  const s = submission();
  const a: any = await call('cust', 'submitRequest', s);
  const b: any = await call('cust', 'submitRequest', s);
  expect(b.id).toBe(a.id);
});

test('with nobody eligible the request goes to operations as unmatched', async () => {
  const d: any = await call('cust', 'submitRequest', submission());
  expect(d.status).toBe('unmatched');
  expect(pushes.some((p) => p.type === 'request_unmatched' && p.userId === 'admin1')).toBe(true);
});

test('exactly one of many simultaneous accepts wins', async () => {
  const techs = Array.from({ length: 8 }, (_, i) => `t${i}`);
  for (const t of techs) await approvedTech(t);
  const d: any = await call('cust', 'submitRequest', submission());
  const results = await Promise.all(techs.map((t) =>
    code(call(t, 'respondToOffer', { offerId: `${d.id}_${t}`, accept: true }))));
  expect(results.filter((r) => r === 'ok')).toHaveLength(1);
  expect(results.filter((r) => r === 'OFFER_TAKEN')).toHaveLength(techs.length - 1);
  const winner = techs[results.indexOf('ok')];
  const req = (await testDb().doc(`service_requests/${d.id}`).get()).data()!;
  expect(req.technicianId).toBe(winner);
  expect(req.status).toBe('assigned');
  expect(req.timeline.filter((e: any) => e.status === 'assigned')).toHaveLength(1);
  // Everyone else's offers closed; the customer was told once.
  const offers = await testDb().collection('request_offers').where('requestId', '==', d.id).get();
  expect(offers.docs.filter((o) => o.data().status === 'accepted')).toHaveLength(1);
  expect(offers.docs.filter((o) => o.data().status === 'pending')).toHaveLength(0);
  expect(pushes.filter((p) => p.type === 'assigned' && p.userId === 'cust')).toHaveLength(1);
  // Losers no longer see it as an offer.
  const loser = techs.find((t) => t !== winner)!;
  expect(await call(loser, 'offers')).toEqual([]);
});

test('an accepted request cannot be taken again or overwritten', async () => {
  await approvedTech('a'); await approvedTech('b');
  const d: any = await call('cust', 'submitRequest', submission());
  await call('a', 'respondToOffer', { offerId: `${d.id}_a`, accept: true });
  expect(await code(call('b', 'respondToOffer', { offerId: `${d.id}_b`, accept: true }))).toBe('OFFER_TAKEN');
  expect(await code(call('a', 'respondToOffer', { offerId: `${d.id}_a`, accept: true }))).toBe('OFFER_TAKEN');
  expect((await testDb().doc(`service_requests/${d.id}`).get()).data()!.technicianId).toBe('a');
});

test('unverified, suspended and unavailable technicians cannot accept', async () => {
  await approvedTech('ok');
  const d: any = await call('cust', 'submitRequest', submission());
  await makeUser('rookie', 'technician');
  expect(await code(call('rookie', 'respondToOffer', { offerId: `${d.id}_rookie`, accept: true }))).toBe('TECHNICIAN_NOT_APPROVED');
  await testDb().doc('technician_applications/ok').update({ status: 'suspended' });
  expect(await code(call('ok', 'respondToOffer', { offerId: `${d.id}_ok`, accept: true }))).toBe('TECHNICIAN_NOT_APPROVED');
  await testDb().doc('technician_applications/ok').update({ status: 'approved', available: false });
  expect(await code(call('ok', 'respondToOffer', { offerId: `${d.id}_ok`, accept: true }))).toBe('TECHNICIAN_UNAVAILABLE');
});

test("a technician cannot accept someone else's offer", async () => {
  await approvedTech('a'); await approvedTech('b');
  const d: any = await call('cust', 'submitRequest', submission());
  expect(await code(call('b', 'respondToOffer', { offerId: `${d.id}_a`, accept: true }))).toBe('NOT_FOUND');
});

test('offers expire after 15 minutes and the request goes to operations', async () => {
  await approvedTech('a');
  const d: any = await call('cust', 'submitRequest', submission());
  advance(14 * 60000);
  expect((await call('a', 'offers') as any[]).length).toBe(1);
  advance(2 * 60000);
  expect(await call('a', 'offers')).toEqual([]);
  expect((await call('cust', 'getRequest', { id: d.id }) as any).status).toBe('unmatched');
  expect(await code(call('a', 'respondToOffer', { offerId: `${d.id}_a`, accept: true }))).toBe('OFFER_EXPIRED');
});

test('declining the last offer hands the request to operations', async () => {
  await approvedTech('a'); await approvedTech('b');
  const d: any = await call('cust', 'submitRequest', submission());
  await call('a', 'respondToOffer', { offerId: `${d.id}_a`, accept: false });
  expect((await call('cust', 'getRequest', { id: d.id }) as any).status).toBe('submitted');
  await call('b', 'respondToOffer', { offerId: `${d.id}_b`, accept: false });
  expect((await call('cust', 'getRequest', { id: d.id }) as any).status).toBe('unmatched');
});

test('full lifecycle with role enforcement', async () => {
  await approvedTech('a'); await approvedTech('b');
  const d: any = await call('cust', 'submitRequest', submission());
  await call('a', 'respondToOffer', { offerId: `${d.id}_a`, accept: true });

  // Wrong people / wrong order are refused.
  expect(await code(call('b', 'advanceJob', { id: d.id, to: 'en_route' }))).toBe('REQUEST_NOT_FOUND');
  expect(await code(call('cust', 'advanceJob', { id: d.id, to: 'completed' }))).toBe('FORBIDDEN');
  expect(await code(call('a', 'advanceJob', { id: d.id, to: 'arrived' }))).toBe('REQUEST_STATE_CONFLICT');
  expect(await code(call('a', 'advanceJob', { id: d.id, to: 'completed' }))).toBe('REQUEST_STATE_CONFLICT');

  await call('a', 'advanceJob', { id: d.id, to: 'en_route' });
  await call('a', 'advanceJob', { id: d.id, to: 'arrived' });
  expect(await code(call('a', 'advanceJob', { id: d.id, to: 'completed' }))).toBe('REQUEST_STATE_CONFLICT');
  await call('a', 'sendQuote', { id: d.id, amountMinor: 25000, note: 'parts included' });
  expect(await code(call('b', 'decideQuote', { id: d.id, approve: true }))).toBe('FORBIDDEN');
  await call('cust', 'decideQuote', { id: d.id, approve: true });
  const done: any = await call('a', 'advanceJob', { id: d.id, to: 'completed' });
  expect(done.status).toBe('completed');
  expect(done.payment).toMatchObject({ amountMinor: 25000, commissionMinor: 2500 });
  expect(await code(call('cust', 'cancelRequest', { id: d.id, reason: 'x' }))).toBe('REQUEST_STATE_CONFLICT');
  await call('cust', 'rate', { id: d.id, stars: 5, comment: 'great' });
  expect(await code(call('cust', 'rate', { id: d.id, stars: 4 }))).toBe('REQUEST_STATE_CONFLICT');
  const earn: any = await call('a', 'earnings');
  expect(earn).toMatchObject({ jobs: 1, collectedMinor: 25000, rating: 5 });
  const types = pushes.filter((p) => p.userId === 'cust').map((p) => p.type);
  expect(types).toEqual(expect.arrayContaining(['assigned', 'en_route', 'arrived', 'quoted', 'completed']));
});

test('cancelling closes open offers and tells the technician', async () => {
  await approvedTech('a');
  const d: any = await call('cust', 'submitRequest', submission());
  await call('cust', 'cancelRequest', { id: d.id, reason: 'changed my mind' });
  expect(await call('a', 'offers')).toEqual([]);
  const d2: any = await call('cust', 'submitRequest', submission());
  await call('a', 'respondToOffer', { offerId: `${d2.id}_a`, accept: true });
  await call('cust', 'cancelRequest', { id: d2.id, reason: 'x' });
  expect(pushes.some((p) => p.type === 'request_cancelled' && p.userId === 'a')).toBe(true);
  expect(await code(call('cust', 'cancelRequest', { id: d2.id, reason: 'again' }))).toBe('REQUEST_STATE_CONFLICT');
});

test('customers see only their own requests; admins see all', async () => {
  await makeUser('other', 'customer');
  const d: any = await call('cust', 'submitRequest', submission());
  expect(await code(call('other', 'getRequest', { id: d.id }))).toBe('REQUEST_NOT_FOUND');
  expect((await call('other', 'listRequests') as any).items).toEqual([]);
  expect((await call('admin1', 'adminRequests') as any[]).length).toBe(1);
  expect(await code(call('cust', 'adminRequests'))).toBe('FORBIDDEN');
});

test('technician verification is admin only and gates work', async () => {
  await makeUser('newtech', 'technician');
  await call('newtech', 'submitApplication', { body: { fullName: 'New Tech', specialtyCategoryIds: ['cat-plumbing'], serviceAreaIds: ['area-aswan-city-centre'], documents: [] } });
  expect(await code(call('newtech', 'decideApplication', { id: 'newtech', action: 'approve' }))).toBe('FORBIDDEN');
  expect(await code(call('cust', 'decideApplication', { id: 'newtech', action: 'approve' }))).toBe('FORBIDDEN');
  expect(await code(call('admin1', 'decideApplication', { id: 'newtech', action: 'reject' }))).toBe('VALIDATION_FAILED');
  expect(await code(call('newtech', 'offers'))).toBe('TECHNICIAN_NOT_APPROVED');
  await call('admin1', 'decideApplication', { id: 'newtech', action: 'approve' });
  expect(await call('newtech', 'offers')).toEqual([]);
  expect(pushes.some((p) => p.type === 'application_approved' && p.userId === 'newtech')).toBe(true);
});

test('admin can assign an unmatched request to an eligible technician', async () => {
  const d: any = await call('cust', 'submitRequest', submission());
  expect(d.status).toBe('unmatched');
  await approvedTech('late');
  const list: any[] = await call('admin1', 'assignableTechnicians', { requestId: d.id }) as any[];
  expect(list.map((p) => p.id)).toEqual(['late']);
  const a: any = await call('admin1', 'assign', { requestId: d.id, technicianId: 'late' });
  expect(a.status).toBe('assigned');
  expect(await code(call('admin1', 'assign', { requestId: d.id, technicianId: 'late' }))).toBe('REQUEST_STATE_CONFLICT');
});

test('profile roles cannot be self-escalated and first admin needs the setup code', async () => {
  expect(await code(call('cust', 'register', { name: 'Zed', phone: '01012345678', role: 'admin' }))).toBe('FORBIDDEN');
  process.env.ADMIN_SETUP_CODE = 'letmein';
  expect(await code(call('stranger', 'setupAdmin', { name: 'Zed', phone: '01012345678', code: 'wrong' }))).toBe('FORBIDDEN');
});
