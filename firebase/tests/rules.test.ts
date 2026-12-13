import { RulesTestEnvironment, assertFails, assertSucceeds } from '@firebase/rules-unit-testing';
import {
  doc, getDoc, setDoc, updateDoc, deleteDoc, getDocs, collection, query, where, writeBatch, runTransaction,
  serverTimestamp, arrayUnion, Timestamp, Firestore, Bytes,
} from 'firebase/firestore';
import { makeEnv, seed, seedBasics, seedTech, requestData, iso, adminRead } from './helpers';

let env: RulesTestEnvironment;
beforeAll(async () => { env = await makeEnv(); });
afterAll(() => env.cleanup());
beforeEach(async () => { await env.clearFirestore(); await seedBasics(env); });

const as = (uid?: string): Firestore =>
  (uid ? env.authenticatedContext(uid, { email: `${uid}@x.test` }) : env.unauthenticatedContext()).firestore() as unknown as Firestore;
const entry = (status: string) => ({ status, at: iso() });

/** A request in a given state, written as a console edit would. */
async function seedRequest(id: string, extra: Record<string, unknown> = {}, ageMinutes = 0) {
  await seed(env, async (db) => {
    await setDoc(doc(db, `service_requests/${id}`), {
      ...requestData(), submittedTs: Timestamp.fromDate(new Date(Date.now() - ageMinutes * 60000)), ...extra,
    });
    await setDoc(doc(db, `service_requests/${id}/private/location`), { details: 'Building 4, floor 2', landmark: null, lat: 24.1, lng: 32.9, createdAt: iso() });
  });
}

/** The exact write the app makes when a technician accepts. */
const acceptTx = (uid: string, id: string) => (db: Firestore) =>
  runTransaction(db, async (tx) => {
    const ref = doc(db, `service_requests/${id}`);
    const snap = await tx.get(ref);
    if (!snap.exists() || snap.data().status !== 'submitted' || snap.data().technicianId) throw new Error('TAKEN');
    tx.update(ref, {
      status: 'assigned', technicianId: uid, technicianName: `T ${uid}`, technicianPhone: '+201055555555',
      timeline: [...snap.data().timeline, entry('assigned')], assignedAt: iso(), updatedAt: serverTimestamp(),
    });
  });

describe('accounts', () => {
  const newUser = (uid: string, role: string, phone = '+201055555555') => ({
    name: 'New Person', phone, email: `${uid}@x.test`, role, locale: 'ar', createdAt: serverTimestamp(), updatedAt: serverTimestamp(),
  });
  const signUp = (uid: string, role: string, phone = '+201055555555') => {
    const db = as(uid);
    const b = writeBatch(db);
    b.set(doc(db, `users/${uid}`), newUser(uid, role, phone));
    b.set(doc(db, `phones/${phone.replace('+', '')}`), { uid });
    return b.commit();
  };

  test('anyone signs up as customer or technician, with a unique phone', async () => {
    await assertSucceeds(signUp('new1', 'customer'));
    await assertSucceeds(signUp('new2', 'technician', '+201066666666'));
    await assertFails(signUp('new3', 'customer')); // phone already registered
  });

  test('nobody can sign up as admin or set another role', async () => {
    await assertFails(signUp('evil', 'admin'));
    await assertFails(setDoc(doc(as('evil'), 'users/evil'), newUser('evil', 'customer')));
    const db = as('evil');
    const b = writeBatch(db);
    b.set(doc(db, 'users/evil'), { ...newUser('evil', 'customer', '+201077777777'), disabled: false });
    b.set(doc(db, 'phones/201077777777'), { uid: 'evil' });
    await assertFails(b.commit());
  });

  test('a person cannot take over someone else\'s phone or profile', async () => {
    await assertFails(setDoc(doc(as('evil'), 'users/cust'), newUser('cust', 'customer')));
    await assertFails(updateDoc(doc(as('cust2'), 'users/cust'), { name: 'Hacked' }));
  });

  test('profile edits: name yes, role never; admins can promote and disable', async () => {
    await assertSucceeds(updateDoc(doc(as('cust'), 'users/cust'), { name: 'Better Name', updatedAt: serverTimestamp() }));
    await assertFails(updateDoc(doc(as('cust'), 'users/cust'), { role: 'admin' }));
    await assertFails(updateDoc(doc(as('cust'), 'users/cust'), { disabled: false }));
    await assertSucceeds(updateDoc(doc(as('boss'), 'users/cust'), { disabled: true, updatedAt: serverTimestamp() }));
    await assertFails(getDoc(doc(as('cust'), 'service_categories/cat-plumbing'))); // disabled accounts lose access
    await assertSucceeds(updateDoc(doc(as('boss'), 'users/cust2'), { role: 'admin', updatedAt: serverTimestamp() }));
    await assertFails(updateDoc(doc(as('boss'), 'users/cust'), { role: 'technician' }));
    await assertFails(updateDoc(doc(as('boss'), 'users/boss2'), { disabled: true })); // not other admins
    await assertFails(updateDoc(doc(as('cust'), 'users/cust2'), { disabled: true }));
  });

  test('profiles are private', async () => {
    await assertSucceeds(getDoc(doc(as('cust'), 'users/cust')));
    await assertFails(getDoc(doc(as('cust'), 'users/cust2')));
    await assertSucceeds(getDoc(doc(as('boss'), 'users/cust')));
    await assertFails(getDoc(doc(as(), 'users/cust')));
  });
});

describe('catalog', () => {
  test('signed-in read, admin-only write', async () => {
    await assertSucceeds(getDoc(doc(as('cust'), 'services/svc-leak')));
    await assertFails(getDoc(doc(as(), 'services/svc-leak')));
    await assertFails(setDoc(doc(as('cust'), 'services/x'), { slug: 'x' }));
    await assertSucceeds(setDoc(doc(as('boss'), 'services/x'), { slug: 'x' }));
  });
});

describe('submitting a request', () => {
  const submit = (uid: string, data: Record<string, unknown>, id = 'r1') => {
    const db = as(uid);
    const b = writeBatch(db);
    b.set(doc(db, `service_requests/${id}`), data);
    b.set(doc(db, `service_requests/${id}/private/location`), { details: 'Building 4, floor 2', landmark: null, lat: null, lng: null, customerPhone: '+201011111111', createdAt: iso() });
    return b.commit();
  };

  test('a customer submits; the request starts pending and unassigned', async () => {
    await assertSucceeds(submit('cust', requestData()));
  });

  test('forged requests are refused', async () => {
    await assertFails(submit('cust2', requestData('cust'))); // for someone else
    await assertFails(submit('cust', requestData('cust', { status: 'assigned' })));
    await assertFails(submit('cust', requestData('cust', { technicianId: 'tech1' })));
    await assertFails(submit('cust', requestData('cust', { submittedTs: Timestamp.fromDate(new Date(2020, 1, 1)) })));
    await assertFails(submit('cust', requestData('cust', { customerName: 'Somebody Else' })));
    await assertFails(submit('cust', requestData('cust', { description: 'short' })));
    await assertFails(submit('cust', requestData('cust', { serviceId: 'svc-nope' })));
    await assertFails(submit('boss', requestData('boss', { customerName: 'Boss' })));
  });

  test('a technician-role account cannot submit as a customer', async () => {
    await seedTech(env, 'tech1');
    await assertFails(submit('tech1', requestData('tech1', { customerName: 'T tech1' })));
  });
});

describe('batches the app really makes', () => {
  test('accept also writes the customer notice in the same transaction', async () => {
    await seedRequest('r1'); await seedTech(env, 'tech1');
    const db = as('tech1');
    await assertSucceeds(runTransaction(db, async (tx) => {
      const ref = doc(db, 'service_requests/r1');
      const snap = await tx.get(ref);
      tx.update(ref, { status: 'assigned', technicianId: 'tech1', technicianName: 'T tech1', technicianPhone: '+201055555555',
        timeline: [...snap.data()!.timeline, entry('assigned')], assignedAt: iso(), updatedAt: serverTimestamp() });
      tx.set(doc(collection(db, 'notifications')), { userId: 'cust', audience: 'customer', type: 'assigned', requestId: 'r1', reference: 'SN-1', at: iso(), read: false, fromId: 'tech1' });
    }));
  });
  test('a customer cannot notify an unrelated person', async () => {
    await seedRequest('r1');
    await assertFails(setDoc(doc(as('cust'), 'notifications/n1'), { userId: 'cust2', audience: 'customer', type: 'assigned', requestId: 'r1', at: iso(), read: false, fromId: 'cust' }));
  });
  test('submit with a photo attached in one batch', async () => {
    await seed(env, async (db) => { await setDoc(doc(db, 'media/m1'), { ownerId: 'cust', purpose: 'request_photo', contentType: 'image/jpeg', byteSize: 3, data: Bytes.fromUint8Array(new Uint8Array([1, 2, 3])), createdAt: iso() }); });
    const db = as('cust');
    const b = writeBatch(db);
    b.set(doc(db, 'service_requests/r9'), requestData('cust', { photoIds: ['m1'] }));
    b.set(doc(db, 'service_requests/r9/private/location'), { details: 'Building 4, floor 2', landmark: null, lat: null, lng: null, customerPhone: '+201011111111', createdAt: iso() });
    b.update(doc(db, 'media/m1'), { requestId: 'r9' });
    await assertSucceeds(b.commit());
  });
});

describe('who can read a request', () => {
  beforeEach(async () => { await seedRequest('r1'); await seedTech(env, 'tech1'); await seedTech(env, 'tech2'); await seedTech(env, 'pending', 'pending_review'); });

  test('open requests feed approved technicians only, without the exact address', async () => {
    await assertSucceeds(getDoc(doc(as('tech1'), 'service_requests/r1')));
    await assertSucceeds(getDocs(query(collection(as('tech1'), 'service_requests'), where('status', '==', 'submitted'))));
    await assertFails(getDoc(doc(as('tech1'), 'service_requests/r1/private/location')));
    await assertFails(getDoc(doc(as('pending'), 'service_requests/r1')));
    await assertFails(getDoc(doc(as('cust2'), 'service_requests/r1')));
    await assertFails(getDocs(collection(as('tech1'), 'service_requests'))); // only the open ones
  });

  test('owner, assigned technician and admins see the address', async () => {
    await assertSucceeds(getDoc(doc(as('cust'), 'service_requests/r1/private/location')));
    await assertSucceeds(getDoc(doc(as('boss'), 'service_requests/r1/private/location')));
    await acceptTx('tech1', 'r1')(as('tech1'));
    await assertSucceeds(getDoc(doc(as('tech1'), 'service_requests/r1/private/location')));
    await assertFails(getDoc(doc(as('tech2'), 'service_requests/r1/private/location')));
    await assertFails(getDoc(doc(as('tech2'), 'service_requests/r1'))); // no longer open to others
  });

  test('customers list only their own', async () => {
    await assertSucceeds(getDocs(query(collection(as('cust'), 'service_requests'), where('customerId', '==', 'cust'))));
    await assertFails(getDocs(collection(as('cust'), 'service_requests')));
    await assertSucceeds(getDocs(collection(as('boss'), 'service_requests')));
  });
});

describe('atomic acceptance', () => {
  beforeEach(async () => { await seedRequest('r1'); });

  test('eight technicians accept at the same time: exactly one wins', async () => {
    const techs = Array.from({ length: 8 }, (_, i) => `t${i}`);
    for (const t of techs) await seedTech(env, t);
    const results = await Promise.allSettled(techs.map((t) => acceptTx(t, 'r1')(as(t))));
    expect(results.filter((r) => r.status === 'fulfilled')).toHaveLength(1);
    const winner = techs[results.findIndex((r) => r.status === 'fulfilled')];
    const final = await adminRead(env, async (db) => (await getDoc(doc(db, 'service_requests/r1'))).data() as any);
    expect(final!.technicianId).toBe(winner);
    expect(final!.status).toBe('assigned');
    expect(final!.timeline.filter((e: any) => e.status === 'assigned')).toHaveLength(1);
  }, 60000);

  test('a raw client cannot steal an assigned request even without the transaction check', async () => {
    await seedTech(env, 'a'); await seedTech(env, 'b');
    await acceptTx('a', 'r1')(as('a'));
    await assertFails(updateDoc(doc(as('b'), 'service_requests/r1'), {
      status: 'assigned', technicianId: 'b', technicianName: 'T b', technicianPhone: '+201055555555',
      timeline: arrayUnion(entry('assigned')), updatedAt: serverTimestamp(),
    }));
    const final = await adminRead(env, async (db) => (await getDoc(doc(db, 'service_requests/r1'))).data() as any);
    expect(final!.technicianId).toBe('a');
  });

  test('pending, suspended and unavailable technicians cannot accept', async () => {
    await seedTech(env, 'p', 'pending_review'); await seedTech(env, 's', 'suspended'); await seedTech(env, 'u', 'approved', { available: false });
    for (const t of ['p', 's', 'u']) await assertFails(acceptTx(t, 'r1')(as(t)));
    await assertFails(acceptTx('cust2', 'r1')(as('cust2')));
    await assertFails(acceptTx('boss', 'r1')(as('boss')));
  });

  test('an offer lapses after 15 minutes', async () => {
    await seedRequest('old', {}, 16);
    await seedTech(env, 'a');
    await assertFails(acceptTx('a', 'old')(as('a')));
    await assertSucceeds(acceptTx('a', 'r1')(as('a')));
  });

  test('cannot claim to be someone else when accepting', async () => {
    await seedTech(env, 'a'); await seedTech(env, 'b');
    await assertFails(updateDoc(doc(as('a'), 'service_requests/r1'), {
      status: 'assigned', technicianId: 'b', technicianName: 'T b', technicianPhone: '+201055555555',
      timeline: arrayUnion(entry('assigned')), updatedAt: serverTimestamp(),
    }));
  });
});

describe('job progress', () => {
  beforeEach(async () => { await seedRequest('r1'); await seedTech(env, 'a'); await seedTech(env, 'b'); await acceptTx('a', 'r1')(as('a')); });
  const step = (uid: string, status: string, extra: Record<string, unknown> = {}) =>
    (async () => { const db = as(uid); return runTransaction(db, async (tx) => {
      const ref = doc(db, 'service_requests/r1');
      const s = await tx.get(ref);
      tx.update(ref, { status, timeline: [...s.data()!.timeline, entry(status)], updatedAt: serverTimestamp(), ...extra });
    }); })();

  test('the full lifecycle, each step by the right person', async () => {
    await assertSucceeds(step('a', 'en_route'));
    await assertSucceeds(step('a', 'arrived'));
    await assertSucceeds(step('a', 'quoted', { quote: { amountMinor: 25000, status: 'pending', at: iso() } }));
    await assertSucceeds(step('cust', 'in_progress', { quote: { amountMinor: 25000, status: 'approved', at: iso() } }));
    await assertSucceeds(step('a', 'completed', { isOpen: false, payment: { amountMinor: 25000, commissionMinor: 2500, at: iso() }, completedAt: iso() }));
    await assertSucceeds(updateDoc(doc(as('cust'), 'service_requests/r1'), { rating: { stars: 5, at: iso() }, updatedAt: serverTimestamp() }));
    await assertFails(updateDoc(doc(as('cust'), 'service_requests/r1'), { rating: { stars: 1, at: iso() }, updatedAt: serverTimestamp() })); // once
    await assertSucceeds(updateDoc(doc(as('cust'), 'service_requests/r1'), { problem: { text: 'The leak came back again', status: 'open', at: iso() }, updatedAt: serverTimestamp() }));
    await assertSucceeds(updateDoc(doc(as('boss'), 'service_requests/r1'), { problem: { text: 'The leak came back again', status: 'resolved', resolution: 'Sent a plumber', at: iso() }, updatedAt: serverTimestamp() }));
  });

  test('steps cannot be skipped, repeated or taken by the wrong person', async () => {
    await assertFails(step('a', 'arrived'));
    await assertFails(step('a', 'completed', { isOpen: false }));
    await assertFails(step('b', 'en_route'));
    await assertFails(step('cust', 'en_route'));
    await assertFails(step('cust', 'completed', { isOpen: false }));
    await assertFails(step('cust', 'in_progress'));
    await assertSucceeds(step('a', 'en_route'));
    await assertFails(step('a', 'en_route'));
  });

  test('a technician cannot approve their own quote or inflate the payment', async () => {
    await step('a', 'en_route'); await step('a', 'arrived');
    await assertFails(step('a', 'quoted', { quote: { amountMinor: 25000, status: 'approved', at: iso() } }));
    await assertFails(step('a', 'quoted', { quote: { amountMinor: -5, status: 'pending', at: iso() } }));
    await step('a', 'quoted', { quote: { amountMinor: 25000, status: 'pending', at: iso() } });
    await assertFails(step('a', 'in_progress'));
    await assertFails(step('cust', 'in_progress', { quote: { amountMinor: 1, status: 'approved', at: iso() } })); // can't change the price
    await step('cust', 'in_progress', { quote: { amountMinor: 25000, status: 'approved', at: iso() } });
    await assertFails(step('a', 'completed', { isOpen: false, payment: { amountMinor: 99999, commissionMinor: 0, at: iso() } }));
    await assertFails(step('a', 'completed', { isOpen: false, payment: { amountMinor: 25000, commissionMinor: 0, at: iso() } }));
  });

  test('history cannot be rewritten', async () => {
    await assertFails(updateDoc(doc(as('a'), 'service_requests/r1'), { status: 'en_route', timeline: [entry('en_route')], updatedAt: serverTimestamp() }));
    await assertFails(updateDoc(doc(as('a'), 'service_requests/r1'), { status: 'en_route', timeline: arrayUnion(entry('en_route')), customerId: 'a', updatedAt: serverTimestamp() }));
  });

  test('the customer cancels until work starts, never after', async () => {
    await assertSucceeds(step('cust', 'cancelled', { isOpen: false, cancelReason: 'changed my mind' }));
    await seedRequest('r2', { status: 'in_progress', technicianId: 'a', quote: { amountMinor: 100, status: 'approved' } });
    const cdb = as('cust');
    await assertFails(runTransaction(cdb, async (tx) => {
      const ref = doc(cdb, 'service_requests/r2'); const s = await tx.get(ref);
      tx.update(ref, { status: 'cancelled', isOpen: false, cancelReason: 'x', timeline: [...s.data()!.timeline, entry('cancelled')], updatedAt: serverTimestamp() });
    }));
    await assertFails(step('cust2', 'cancelled', { isOpen: false, cancelReason: 'not mine' }));
  });

  test('admins can cancel; admins cannot complete a job', async () => {
    await assertFails(step('boss', 'completed', { isOpen: false }));
    await assertSucceeds(step('boss', 'cancelled', { isOpen: false, cancelReason: 'ops' }));
  });
});

describe('admin assignment', () => {
  test('admin assigns an unclaimed request; a technician cannot assign others', async () => {
    await seedRequest('r1'); await seedTech(env, 'a');
    const assign = (uid: string, tech: string) => updateDoc(doc(as(uid), 'service_requests/r1'), {
      status: 'assigned', technicianId: tech, technicianName: 'T a', technicianPhone: '+2010155555555', isOpen: true,
      timeline: arrayUnion(entry('assigned')), assignedAt: iso(), updatedAt: serverTimestamp(),
    });
    await assertFails(assign('cust', 'a'));
    await assertFails(assign('a', 'a2'));
    await assertSucceeds(assign('boss', 'a'));
    await assertFails(assign('boss', 'a')); // already assigned
  });
});

describe('chat and notifications', () => {
  beforeEach(async () => { await seedRequest('r1'); await seedTech(env, 'a'); await seedTech(env, 'b'); await acceptTx('a', 'r1')(as('a')); });

  test('only the two parties chat, as themselves', async () => {
    const msg = (uid: string, sender = uid) => addMessage(as(uid), sender);
    const addMessage = (db: Firestore, sender: string) => setDoc(doc(collection(db, 'service_requests/r1/messages')), { senderId: sender, text: 'hello', at: iso() });
    await assertSucceeds(msg('cust'));
    await assertSucceeds(msg('a'));
    await assertFails(msg('b'));
    await assertFails(msg('cust2'));
    await assertFails(msg('a', 'cust'));
    await assertSucceeds(getDocs(collection(as('cust'), 'service_requests/r1/messages')));
    await assertFails(getDocs(collection(as('b'), 'service_requests/r1/messages')));
    await assertSucceeds(getDocs(collection(as('boss'), 'service_requests/r1/messages')));
  });

  const notice = (fromUid: string, to: string, extra: Record<string, unknown> = {}) =>
    setDoc(doc(collection(as(fromUid), 'notifications')), { userId: to, audience: 'customer', type: 'en_route', requestId: 'r1', reference: 'SN-1', at: iso(), read: false, fromId: fromUid, ...extra });

  test('a notice goes only to the other party of a request you belong to', async () => {
    await assertSucceeds(notice('a', 'cust'));
    await assertSucceeds(notice('cust', 'a', { audience: 'technician' }));
    await assertFails(notice('b', 'cust'));                // not on the request
    await assertFails(notice('a', 'cust2'));               // wrong recipient
    await assertFails(notice('a', 'cust', { fromId: 'cust' })); // forged sender
    await assertFails(notice('a', 'a'));                   // to yourself
    await assertFails(notice('a', 'cust', { read: true }));
    await assertFails(notice('a', 'cust', { extra: 1 }));
  });

  test('application notices come from admins only; recipients can only mark read', async () => {
    const appNotice = (from: string) => setDoc(doc(collection(as(from), 'notifications')), { userId: 'a', audience: 'technician', type: 'application_approved', applicationId: 'a', at: iso(), read: false, fromId: from });
    await assertSucceeds(appNotice('boss'));
    await assertFails(appNotice('cust'));
    await notice('a', 'cust');
    const list = await adminRead(env, async (db) => (await getDocs(collection(db, 'notifications'))).docs.map((d) => d.id));
    const mine = list[0];
    const snap = await adminRead(env, async (db) => (await getDoc(doc(db, `notifications/${mine}`))).data() as any);
    const owner = snap!.userId as string;
    await assertSucceeds(updateDoc(doc(as(owner), `notifications/${mine}`), { read: true }));
    await assertFails(updateDoc(doc(as(owner), `notifications/${mine}`), { type: 'x' }));
    await assertFails(getDoc(doc(as(owner === 'a' ? 'cust' : 'a'), `notifications/${mine}`)));
  });
});

describe('technician applications', () => {
  const app = (uid: string, extra: Record<string, unknown> = {}) => ({
    userId: uid, status: 'pending_review', fullName: 'New Tech', yearsOfExperience: 3, bio: null,
    specialtyIds: ['cat-plumbing'], areaIds: ['area-a'], documents: [], submittedAt: iso(), reviewedAt: null,
    decisionReason: null, history: [{ action: 'submitted', at: iso() }], available: true, createdAt: serverTimestamp(), updatedAt: serverTimestamp(), ...extra,
  });
  beforeEach(async () => { await seed(env, async (db) => { await setDoc(doc(db, 'users/nt'), { name: 'NT', phone: '+201088888888', email: 'nt@x.test', role: 'technician' }); }); });

  test('a technician applies once as pending; cannot self-approve', async () => {
    await assertSucceeds(setDoc(doc(as('nt'), 'technician_applications/nt'), app('nt')));
    await assertFails(setDoc(doc(as('cust'), 'technician_applications/cust'), app('cust'))); // customers don't apply
    await assertFails(setDoc(doc(as('nt'), 'technician_applications/nt2'), app('nt2')));
    await assertFails(updateDoc(doc(as('nt'), 'technician_applications/nt'), { status: 'approved', updatedAt: serverTimestamp() }));
  });

  test('an approved technician cannot change their own status', async () => {
    await seedTech(env, 'ok1');
    await assertFails(updateDoc(doc(as('ok1'), 'technician_applications/ok1'), { status: 'suspended', updatedAt: serverTimestamp() }));
    await assertFails(updateDoc(doc(as('ok1'), 'technician_applications/ok1'), { status: 'suspended' }));
    await assertSucceeds(updateDoc(doc(as('ok1'), 'technician_applications/ok1'), { available: false, updatedAt: serverTimestamp() }));
  });

  test('cannot create already-approved', async () => {
    await assertFails(setDoc(doc(as('nt'), 'technician_applications/nt'), app('nt', { status: 'approved' })));
  });

  test('admin verifies; the review is logged; own application is off limits', async () => {
    await seed(env, async (db) => { await setDoc(doc(db, 'technician_applications/nt'), app('nt')); });
    const decide = (uid: string, status: string, hist = 2) => updateDoc(doc(as(uid), 'technician_applications/nt'), {
      status, reviewedAt: iso(), decisionReason: status === 'approved' ? null : 'because',
      history: [...Array(hist - 1).fill({ action: 'submitted', at: iso() }), { action: status, at: iso() }].slice(-hist), updatedAt: serverTimestamp(),
    });
    await assertFails(decide('cust', 'approved'));
    await assertFails(decide('nt', 'approved'));
    await assertFails(decide('boss', 'suspended'));  // not from pending
    await assertSucceeds(decide('boss', 'approved'));
    await assertSucceeds(updateDoc(doc(as('nt'), 'technician_applications/nt'), { available: false, updatedAt: serverTimestamp() }));
    await assertFails(updateDoc(doc(as('nt'), 'technician_applications/nt'), { fullName: 'Changed', updatedAt: serverTimestamp() }));
    await assertSucceeds(decide('boss', 'suspended', 3));
    await assertFails(updateDoc(doc(as('nt'), 'technician_applications/nt'), { available: true, updatedAt: serverTimestamp() }));
  });

  test('a rejected applicant can re-apply', async () => {
    await seed(env, async (db) => { await setDoc(doc(db, 'technician_applications/nt'), app('nt', { status: 'rejected', decisionReason: 'photo' })); });
    await assertSucceeds(updateDoc(doc(as('nt'), 'technician_applications/nt'), {
      status: 'pending_review', fullName: 'New Tech', submittedAt: iso(), reviewedAt: null, decisionReason: null,
      history: [{ action: 'submitted', at: iso() }, { action: 'resubmitted', at: iso() }], updatedAt: serverTimestamp(),
    }));
  });

  test('applications are private', async () => {
    await seed(env, async (db) => { await setDoc(doc(db, 'technician_applications/nt'), app('nt')); });
    await assertSucceeds(getDoc(doc(as('nt'), 'technician_applications/nt')));
    await assertSucceeds(getDoc(doc(as('boss'), 'technician_applications/nt')));
    await assertFails(getDoc(doc(as('cust'), 'technician_applications/nt')));
  });
});

describe('reviews, addresses, media', () => {
  test('a review only for your own completed request', async () => {
    await seedRequest('done', { status: 'completed', technicianId: 'a', isOpen: false });
    await seedRequest('open');
    const review = (uid: string, id: string) => setDoc(doc(as(uid), `reviews/${id}`), { requestId: id, technicianId: 'a', customerId: uid, stars: 5, createdAt: iso() });
    await assertSucceeds(review('cust', 'done'));
    await assertFails(review('cust', 'done')); // one per request is enforced by the id, update denied
    await assertFails(review('cust2', 'done'));
    await assertFails(review('cust', 'open'));
  });

  test('saved addresses are private', async () => {
    await assertSucceeds(setDoc(doc(as('cust'), 'addresses/a1'), { userId: 'cust', areaId: 'area-a', details: 'x' }));
    await assertFails(setDoc(doc(as('cust2'), 'addresses/a2'), { userId: 'cust', areaId: 'area-a', details: 'x' }));
    await assertFails(getDoc(doc(as('cust2'), 'addresses/a1')));
    await assertSucceeds(deleteDoc(doc(as('cust'), 'addresses/a1')));
  });

  const photo = (uid: string, extra: Record<string, unknown> = {}) => ({
    ownerId: uid, purpose: 'request_photo', contentType: 'image/jpeg', byteSize: 3, data: Bytes.fromUint8Array(new Uint8Array([1, 2, 3])), createdAt: iso(), ...extra,
  });
  test('photos: owner uploads; the assigned technician reads; others cannot', async () => {
    await seedTech(env, 'a'); await seedTech(env, 'b');
    await assertSucceeds(setDoc(doc(as('cust'), 'media/m1'), photo('cust')));
    await assertFails(setDoc(doc(as('cust'), 'media/m2'), photo('cust', { contentType: 'text/html' })));
    await assertFails(setDoc(doc(as('cust'), 'media/m3'), photo('cust2')));
    await assertFails(setDoc(doc(as('cust'), 'media/m4'), photo('cust', { byteSize: 5 })));
    await assertFails(setDoc(doc(as('a'), 'media/m5'), photo('a')));        // technicians don't upload request photos
    await assertFails(getDoc(doc(as('a'), 'media/m1')));                     // not attached yet
    await seedRequest('r1', { photoIds: ['m1'] });
    await assertSucceeds(updateDoc(doc(as('cust'), 'media/m1'), { requestId: 'r1' }));
    await assertFails(updateDoc(doc(as('cust'), 'media/m1'), { requestId: 'r2' }));           // attach once
    await assertSucceeds(getDoc(doc(as('a'), 'media/m1')));                  // open request: approved techs see the problem
    await acceptTx('a', 'r1')(as('a'));
    await assertSucceeds(getDoc(doc(as('a'), 'media/m1')));
    await assertFails(getDoc(doc(as('b'), 'media/m1')));
    await assertFails(getDoc(doc(as('cust2'), 'media/m1')));
    await assertSucceeds(getDoc(doc(as('boss'), 'media/m1')));
  });

  test('technician documents stay private to the owner and admins', async () => {
    await seedTech(env, 'a'); await seedTech(env, 'b');
    await assertSucceeds(setDoc(doc(as('a'), 'media/d1'), photo('a', { purpose: 'technician_document', contentType: 'application/pdf' })));
    await assertSucceeds(getDoc(doc(as('a'), 'media/d1')));
    await assertSucceeds(getDoc(doc(as('boss'), 'media/d1')));
    await assertFails(getDoc(doc(as('b'), 'media/d1')));
    await assertFails(getDoc(doc(as('cust'), 'media/d1')));
  });
});

test('everything else is closed', async () => {
  await assertFails(getDoc(doc(as('cust'), 'secrets/x')));
  await assertFails(setDoc(doc(as('boss'), 'secrets/x'), { a: 1 }));
  await assertFails(getDoc(doc(as(), 'phones/201011111111')));
});
