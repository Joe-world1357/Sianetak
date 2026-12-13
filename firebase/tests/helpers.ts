import { readFileSync } from 'fs';
import { join } from 'path';
import { initializeTestEnvironment, RulesTestEnvironment } from '@firebase/rules-unit-testing';
import { doc, setDoc, serverTimestamp, Firestore } from 'firebase/firestore';

export async function makeEnv(): Promise<RulesTestEnvironment> {
  return initializeTestEnvironment({
    projectId: 'demo-sianetak',
    firestore: { rules: readFileSync(join(__dirname, '..', 'firestore.rules'), 'utf8'), host: '127.0.0.1', port: 8080 },
  });
}

export const iso = (d = new Date()) => d.toISOString();

/** Seeds documents with rules disabled (this is test setup, like a console edit). */
export async function seed(env: RulesTestEnvironment, fn: (db: Firestore) => Promise<void>) {
  await env.withSecurityRulesDisabled(async (c) => fn(c.firestore() as unknown as Firestore));
}

export async function seedBasics(env: RulesTestEnvironment) {
  await seed(env, async (db) => {
    await setDoc(doc(db, 'users/cust'), { name: 'Cust', phone: '+201011111111', email: 'cust@x.test', role: 'customer' });
    await setDoc(doc(db, 'users/cust2'), { name: 'Cust2', phone: '+201022222222', email: 'cust2@x.test', role: 'customer' });
    await setDoc(doc(db, 'users/boss'), { name: 'Boss', phone: '+201033333333', email: 'boss@x.test', role: 'admin' });
    await setDoc(doc(db, 'users/boss2'), { name: 'Boss2', phone: '+201044444444', email: 'boss2@x.test', role: 'admin' });
    await setDoc(doc(db, 'service_categories/cat-plumbing'), { slug: 'plumbing', active: true });
    await setDoc(doc(db, 'services/svc-leak'), { slug: 'leak', categoryId: 'cat-plumbing', active: true });
    await setDoc(doc(db, 'areas/area-a'), { slug: 'a', active: true });
  });
}

export async function seedTech(env: RulesTestEnvironment, uid: string, status = 'approved', extra: Record<string, unknown> = {}) {
  await seed(env, async (db) => {
    await setDoc(doc(db, `users/${uid}`), { name: `T ${uid}`, phone: '+201055555555', email: `${uid}@x.test`, role: 'technician' });
    await setDoc(doc(db, `technician_applications/${uid}`), {
      userId: uid, status, fullName: `Tech ${uid}`, specialtyIds: ['cat-plumbing'], areaIds: ['area-a'],
      documents: [], history: [{ action: 'submitted', at: iso() }], available: true, submittedAt: iso(), ...extra,
    });
  });
}

/** What the app writes when a customer submits a request. */
export function requestData(customerId = 'cust', extra: Record<string, unknown> = {}) {
  return {
    reference: 'SN-261213-ABCDE', customerId, customerName: 'Cust', customerPhone: '+201011111111',
    serviceId: 'svc-leak', categoryId: 'cat-plumbing', description: 'Water is leaking under the sink',
    photoIds: [], areaId: 'area-a', schedule: { type: 'asap' }, status: 'submitted', isOpen: true,
    submittedAt: iso(), submittedTs: serverTimestamp(), technicianId: null,
    timeline: [{ status: 'submitted', at: iso() }], createdAt: serverTimestamp(), updatedAt: serverTimestamp(),
    ...extra,
  };
}

export async function adminRead<T>(env: RulesTestEnvironment, fn: (db: Firestore) => Promise<T>): Promise<T> {
  let out: T | undefined;
  await env.withSecurityRulesDisabled(async (c) => {
    out = await fn(c.firestore() as unknown as Firestore);
  });
  return out as T;
}
