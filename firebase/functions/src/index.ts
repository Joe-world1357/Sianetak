import { initializeApp } from 'firebase-admin/app';
import { getFirestore } from 'firebase-admin/firestore';
import { onCall, HttpsError } from 'firebase-functions/v2/https';
import { onSchedule } from 'firebase-functions/v2/scheduler';
import { handle } from './api';
import { Ctx } from './ctx';
import { makePushSender } from './push';
import { sweepExpired } from './ops/dispatch';

initializeApp();
const db = getFirestore();
const sendPush = makePushSender(db);
const REGION = 'europe-west1';

/**
 * The single entry point the app calls: `{op, args}`. Firebase verifies the caller's ID token;
 * `ctx.uid` always comes from it, never from the request body.
 */
export const api = onCall({ region: REGION, maxInstances: 20, enforceAppCheck: false }, async (req) => {
  if (!req.auth) throw new HttpsError('unauthenticated', 'UNAUTHENTICATED', { code: 'UNAUTHENTICATED', status: 401 });
  const ctx: Ctx = { db, uid: req.auth.uid, now: () => new Date(), sendPush };
  const { op, args } = (req.data ?? {}) as { op?: string; args?: Record<string, unknown> };
  try {
    return { data: await handle(ctx, String(op), args ?? {}, { email: req.auth.token.email }) };
  } catch (e) {
    if (e instanceof HttpsError) throw e;
    console.error(`op ${op} failed`, e);
    throw new HttpsError('internal', 'INTERNAL', { code: 'INTERNAL', status: 500 });
  }
});

/** Offers lapse after 15 minutes; every minute, expire them and hand unmatched requests to operations. */
export const sweepOffers = onSchedule({ region: REGION, schedule: 'every 1 minutes' }, async () => {
  await sweepExpired({ db, uid: '', now: () => new Date(), sendPush });
});
