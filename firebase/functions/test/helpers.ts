import { initializeApp, getApps, deleteApp } from 'firebase-admin/app';
import { getFirestore, Firestore } from 'firebase-admin/firestore';
import { Ctx, Push } from '../src/ctx';
import { clearCatalogCache } from '../src/catalog-read';
import { seedCatalogDocs } from '../src/ops/catalog';

process.env.FIRESTORE_EMULATOR_HOST ??= '127.0.0.1:8080';
process.env.GCLOUD_PROJECT = 'demo-sianetak';
process.env.FIREBASE_STORAGE_EMULATOR_HOST ??= '127.0.0.1:9199';

export function testDb(): Firestore {
  const app = getApps()[0] ?? initializeApp({ projectId: 'demo-sianetak', storageBucket: 'demo-sianetak.appspot.com' });
  return getFirestore(app);
}

export const pushes: Push[] = [];
let clock = new Date('2026-12-13T10:00:00Z');
export const setClock = (d: Date) => { clock = d; };
export const advance = (ms: number) => { clock = new Date(clock.getTime() + ms); };

export function as(uid: string): Ctx {
  return { db: testDb(), uid, now: () => clock, sendPush: async (p) => { pushes.push(...p); } };
}

/** Wipes the emulator and seeds the catalog, then creates users directly (Auth is not involved). */
export async function reset(): Promise<void> {
  const db = testDb();
  await fetch(`http://${process.env.FIRESTORE_EMULATOR_HOST}/emulator/v1/projects/demo-sianetak/databases/(default)/documents`, { method: 'DELETE' });
  pushes.length = 0;
  setClock(new Date('2026-12-13T10:00:00Z'));
  clearCatalogCache(as('x'));
  await seedCatalogDocs(as('admin1'));
  void db;
}

export async function makeUser(uid: string, role: 'customer' | 'technician' | 'admin', extra: Record<string, unknown> = {}) {
  const db = testDb();
  await db.doc(`users/${uid}`).set({
    name: uid, phone: `+2010${String(Math.abs(hash(uid))).padStart(8, '0').slice(0, 8)}`, email: `${uid}@x.test`,
    role, locale: 'ar', ...extra,
  });
  if (role === 'admin') await db.doc('meta/app').set({ hasAdmin: true });
}

function hash(s: string) { let h = 0; for (const c of s) h = (h * 31 + c.charCodeAt(0)) | 0; return h; }

export async function approvedTech(uid: string, opts: { categories?: string[]; areas?: string[] } = {}) {
  await makeUser(uid, 'technician');
  await testDb().doc(`technician_applications/${uid}`).set({
    userId: uid, status: 'approved', fullName: `Tech ${uid}`, specialtyIds: opts.categories ?? ['cat-plumbing'],
    areaIds: opts.areas ?? ['area-aswan-city-centre'], documents: [], history: [], available: true,
    submittedAt: '2026-12-01T00:00:00.000Z',
  });
}

export const submission = (extra: Record<string, unknown> = {}) => ({
  body: {
    serviceId: 'svc-plumbing-leak-repair', description: 'Water is leaking under the kitchen sink',
    schedule: { type: 'asap' },
    address: { areaId: 'area-aswan-city-centre', details: 'Building 4, second floor', landmark: 'Near the mosque' },
    ...extra,
  },
  idempotencyKey: `key-${Math.random().toString(36).slice(2)}`,
});

export { deleteApp };
