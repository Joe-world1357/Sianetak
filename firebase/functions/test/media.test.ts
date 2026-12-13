import { getStorage } from 'firebase-admin/storage';
import { as, reset, makeUser, approvedTech, submission, testDb } from './helpers';
import { handle } from '../src/api';

const call = (uid: string, op: string, args: Record<string, unknown> = {}) => handle(as(uid), op, args, {});
const code = async (p: Promise<unknown>) => p.then(() => 'ok', (e) => e?.details?.code ?? e.message);
const put = async (uid: string, id: string, bytes: Buffer, contentType = 'image/png') => {
  testDb(); // make sure the app is initialised
  await getStorage().bucket().file(`media/${uid}/${id}`).save(bytes, { contentType });
};
const PNG = Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47]), Buffer.alloc(100, 1)]);

beforeEach(async () => {
  await reset();
  await makeUser('cust', 'customer');
  await makeUser('admin1', 'admin');
});

test('a real image is registered; the claimed type is not trusted', async () => {
  await put('cust', 'photo0001', PNG);
  expect(await call('cust', 'registerMedia', { id: 'photo0001', purpose: 'request_photo' })).toMatchObject({ contentType: 'image/png' });
  await put('cust', 'fake0001', Buffer.from('not an image at all, just text'), 'image/png');
  expect(await code(call('cust', 'registerMedia', { id: 'fake0001', purpose: 'request_photo' }))).toBe('UNSUPPORTED_FILE_TYPE');
  const [exists] = await getStorage().bucket().file('media/cust/fake0001').exists();
  expect(exists).toBe(false); // rejected uploads are deleted
});

test('missing files, wrong purpose and other people\'s files are refused', async () => {
  expect(await code(call('cust', 'registerMedia', { id: 'nothere01', purpose: 'request_photo' }))).toBe('MEDIA_NOT_FOUND');
  await put('cust', 'photo0002', PNG);
  expect(await code(call('cust', 'registerMedia', { id: 'photo0002', purpose: 'technician_document' }))).toBe('FORBIDDEN');
  await makeUser('other', 'customer');
  expect(await code(call('other', 'registerMedia', { id: 'photo0002', purpose: 'request_photo' }))).toBe('MEDIA_NOT_FOUND');
});

test('a request photo is attached once, and only winners and the customer can read it', async () => {
  await approvedTech('a'); await approvedTech('b');
  await put('cust', 'photo0003', PNG);
  await call('cust', 'registerMedia', { id: 'photo0003', purpose: 'request_photo' });
  const d: any = await call('cust', 'submitRequest', submission({ photoIds: ['photo0003'] }));
  let m = (await testDb().doc('media/photo0003').get()).data()!;
  expect(m.attached).toBe(true);
  expect(m.readers.sort()).toEqual(['a', 'b', 'cust']);
  expect(await code(call('cust', 'submitRequest', submission({ photoIds: ['photo0003'] })))).toBe('MEDIA_INVALID');
  await call('a', 'respondToOffer', { offerId: `${d.id}_a`, accept: true });
  m = (await testDb().doc('media/photo0003').get()).data()!;
  expect(m.readers.sort()).toEqual(['a', 'cust']); // the loser lost access
});

test('a technician document is private to its owner until an admin reviews it', async () => {
  await makeUser('t', 'technician');
  await put('t', 'doc000001', Buffer.from('%PDF-1.4 fake'), 'application/pdf');
  await call('t', 'registerMedia', { id: 'doc000001', purpose: 'technician_document' });
  await call('t', 'submitApplication', { body: { fullName: 'Tech T', specialtyCategoryIds: ['cat-plumbing'], serviceAreaIds: ['area-kima'], documents: [{ mediaId: 'doc000001', kind: 'id' }] } });
  const m = (await testDb().doc('media/doc000001').get()).data()!;
  expect(m.readers).toEqual(['t']);
  const review: any = await call('admin1', 'getApplication', { id: 't' });
  expect(review.documents[0]).toMatchObject({ id: 'doc000001', contentType: 'application/pdf' });
});
