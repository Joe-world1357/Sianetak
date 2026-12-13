import { readFileSync } from 'fs';
import { join } from 'path';
import { initializeTestEnvironment, assertFails, assertSucceeds, RulesTestEnvironment } from '@firebase/rules-unit-testing';
import { doc, getDoc, setDoc, updateDoc, deleteDoc, collection, query, where, getDocs, addDoc } from 'firebase/firestore';
import { ref, uploadBytes, getBytes } from 'firebase/storage';

let env: RulesTestEnvironment;
const root = join(__dirname, '..', '..');

beforeAll(async () => {
  env = await initializeTestEnvironment({
    projectId: 'demo-sianetak',
    firestore: { rules: readFileSync(join(root, 'firestore.rules'), 'utf8'), host: '127.0.0.1', port: 8080 },
    storage: { rules: readFileSync(join(root, 'storage.rules'), 'utf8'), host: '127.0.0.1', port: 9199 },
  });
});
afterAll(() => env.cleanup());

beforeEach(async () => {
  await env.clearFirestore();
  await env.clearStorage();
  await env.withSecurityRulesDisabled(async (c) => {
    const db = c.firestore();
    await setDoc(doc(db, 'users/cust'), { role: 'customer', name: 'C' });
    await setDoc(doc(db, 'users/cust2'), { role: 'customer', name: 'C2' });
    await setDoc(doc(db, 'users/tech'), { role: 'technician', name: 'T' });
    await setDoc(doc(db, 'users/tech2'), { role: 'technician', name: 'T2' });
    await setDoc(doc(db, 'users/boss'), { role: 'admin', name: 'A' });
    await setDoc(doc(db, 'users/banned'), { role: 'customer', disabled: true });
    await setDoc(doc(db, 'service_requests/r1'), { customerId: 'cust', technicianId: 'tech', status: 'assigned' });
    await setDoc(doc(db, 'service_requests/r1/messages/m1'), { senderId: 'cust', text: 'hi' });
    await setDoc(doc(db, 'service_requests/r2'), { customerId: 'cust2', technicianId: null, status: 'submitted' });
    await setDoc(doc(db, 'request_offers/r2_tech'), { requestId: 'r2', technicianId: 'tech', status: 'pending' });
    await setDoc(doc(db, 'notifications/n1'), { userId: 'cust', type: 'assigned', read: false });
    await setDoc(doc(db, 'technician_applications/tech'), { userId: 'tech', status: 'pending_review' });
    await setDoc(doc(db, 'media/m1'), { ownerId: 'cust', readers: ['cust', 'tech'] });
    await setDoc(doc(db, 'service_categories/c1'), { slug: 'plumbing' });
  });
});

const db = (uid?: string) => (uid ? env.authenticatedContext(uid) : env.unauthenticatedContext()).firestore();

describe('firestore rules', () => {
  test('signed-out users read nothing except the admin-exists flag', async () => {
    await assertFails(getDoc(doc(db(), 'service_categories/c1')));
    await assertFails(getDoc(doc(db(), 'service_requests/r1')));
    await assertSucceeds(getDoc(doc(db(), 'meta/app')));
  });

  test('disabled accounts lose access', async () => {
    await assertFails(getDoc(doc(db('banned'), 'service_categories/c1')));
  });

  test('customers read only their own requests', async () => {
    await assertSucceeds(getDoc(doc(db('cust'), 'service_requests/r1')));
    await assertFails(getDoc(doc(db('cust'), 'service_requests/r2')));
    await assertSucceeds(getDocs(query(collection(db('cust'), 'service_requests'), where('customerId', '==', 'cust'))));
    await assertFails(getDocs(collection(db('cust'), 'service_requests')));
  });

  test('only the assigned technician (not other technicians) reads an assigned request and its chat', async () => {
    await assertSucceeds(getDoc(doc(db('tech'), 'service_requests/r1')));
    await assertSucceeds(getDoc(doc(db('tech'), 'service_requests/r1/messages/m1')));
    await assertFails(getDoc(doc(db('tech2'), 'service_requests/r1')));
    await assertFails(getDoc(doc(db('tech2'), 'service_requests/r1/messages/m1')));
    await assertFails(getDoc(doc(db('tech'), 'service_requests/r2'))); // offered only: via the API
  });

  test('technicians read only their own offers', async () => {
    await assertSucceeds(getDoc(doc(db('tech'), 'request_offers/r2_tech')));
    await assertFails(getDoc(doc(db('tech2'), 'request_offers/r2_tech')));
  });

  test('admins read everything operational', async () => {
    await assertSucceeds(getDoc(doc(db('boss'), 'service_requests/r2')));
    await assertSucceeds(getDoc(doc(db('boss'), 'technician_applications/tech')));
    await assertSucceeds(getDoc(doc(db('boss'), 'users/cust')));
  });

  test('profiles and applications are private to the owner (and admins)', async () => {
    await assertSucceeds(getDoc(doc(db('cust'), 'users/cust')));
    await assertFails(getDoc(doc(db('cust'), 'users/tech')));
    await assertFails(getDoc(doc(db('cust2'), 'technician_applications/tech')));
    await assertSucceeds(getDoc(doc(db('tech'), 'technician_applications/tech')));
  });

  test('notifications are private', async () => {
    await assertSucceeds(getDoc(doc(db('cust'), 'notifications/n1')));
    await assertFails(getDoc(doc(db('cust2'), 'notifications/n1')));
    await assertFails(updateDoc(doc(db('cust'), 'notifications/n1'), { read: true }));
  });

  test('clients can never write business data', async () => {
    await assertFails(setDoc(doc(db('cust'), 'service_requests/new'), { customerId: 'cust', status: 'submitted' }));
    await assertFails(updateDoc(doc(db('cust'), 'service_requests/r1'), { status: 'completed' }));
    await assertFails(updateDoc(doc(db('tech'), 'service_requests/r1'), { status: 'completed' }));
    await assertFails(updateDoc(doc(db('tech2'), 'service_requests/r2'), { technicianId: 'tech2', status: 'assigned' }));
    await assertFails(updateDoc(doc(db('tech'), 'request_offers/r2_tech'), { status: 'accepted' }));
    await assertFails(deleteDoc(doc(db('cust'), 'service_requests/r1')));
    await assertFails(addDoc(collection(db('cust'), 'service_requests/r1/messages'), { senderId: 'cust', text: 'x' }));
  });

  test('nobody can change roles or verify technicians from the client', async () => {
    await assertFails(updateDoc(doc(db('cust'), 'users/cust'), { role: 'admin' }));
    await assertFails(setDoc(doc(db('cust'), 'users/cust'), { role: 'admin' }));
    await assertFails(updateDoc(doc(db('tech'), 'technician_applications/tech'), { status: 'approved' }));
    await assertFails(updateDoc(doc(db('boss'), 'technician_applications/tech'), { status: 'approved' })); // admins use the API too
    await assertFails(setDoc(doc(db('boss'), 'service_categories/c2'), { slug: 'x' }));
    await assertFails(setDoc(doc(db('cust'), 'meta/app'), { hasAdmin: false }));
  });
});

describe('storage rules', () => {
  const png = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 1, 2, 3]);
  const st = (uid: string) => env.authenticatedContext(uid).storage();
  const meta = { contentType: 'image/png' };

  test('owner uploads to their own folder only', async () => {
    await assertSucceeds(uploadBytes(ref(st('cust'), 'media/cust/abc12345'), png, meta));
    await assertFails(uploadBytes(ref(st('cust'), 'media/cust2/abc12345'), png, meta));
    await assertFails(uploadBytes(ref(env.unauthenticatedContext().storage(), 'media/cust/zzz12345'), png, meta));
    await assertFails(uploadBytes(ref(st('cust'), 'media/cust/exe12345'), png, { contentType: 'application/x-msdownload' }));
    await assertFails(uploadBytes(ref(st('cust'), 'elsewhere/file'), png, meta));
  });

  test('uploads cannot be overwritten', async () => {
    await assertSucceeds(uploadBytes(ref(st('cust'), 'media/cust/m1'), png, meta));
    await assertFails(uploadBytes(ref(st('cust'), 'media/cust/m1'), png, meta));
  });

  test('only the owner, listed readers and admins can read a file', async () => {
    await env.withSecurityRulesDisabled(async (c) => {
      await uploadBytes(ref(c.storage(), 'media/cust/m1'), png, meta);
    });
    await assertSucceeds(getBytes(ref(st('cust'), 'media/cust/m1')));
    await assertSucceeds(getBytes(ref(st('tech'), 'media/cust/m1')));
    await assertSucceeds(getBytes(ref(st('boss'), 'media/cust/m1')));
    await assertFails(getBytes(ref(st('tech2'), 'media/cust/m1')));
    await assertFails(getBytes(ref(st('cust2'), 'media/cust/m1')));
  });
});
