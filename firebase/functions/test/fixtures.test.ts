import { mkdirSync, writeFileSync } from 'fs';
import { join } from 'path';
import { as, reset, makeUser, approvedTech, submission } from './helpers';
import { handle } from '../src/api';

/**
 * Records real server responses as JSON for the Flutter contract test
 * (mobile/test/server_contract_test.dart parses them with the app's own models).
 * Regenerate with `npm run fixtures`; a normal test run does not touch the files.
 */
const WRITE = process.env.WRITE_FIXTURES === '1';
const outDir = join(__dirname, '..', '..', '..', 'mobile', 'test', 'fixtures', 'api');
const call = (uid: string, op: string, args: Record<string, unknown> = {}) => handle(as(uid), op, args, {});
const save = (name: string, value: unknown) => {
  if (!WRITE) return;
  mkdirSync(outDir, { recursive: true });
  writeFileSync(join(outDir, `${name}.json`), JSON.stringify(value, null, 2) + '\n');
};

test('record API fixtures', async () => {
  await reset();
  await makeUser('cust', 'customer');
  await makeUser('admin1', 'admin');
  await approvedTech('tech');
  await approvedTech('tech2');
  const d: any = await call('cust', 'submitRequest', submission({ saveAddress: true, address: { areaId: 'area-aswan-city-centre', details: 'Building 4, second floor', landmark: 'Near the mosque', latitude: 24.0889, longitude: 32.8998, saveAsAddress: true } }));
  save('categories', await call('cust', 'categories'));
  save('category', await call('cust', 'category', { slug: 'plumbing' }));
  save('service', await call('cust', 'service', { slug: 'plumbing-leak-repair' }));
  save('request_options', await call('cust', 'requestOptions'));
  save('request_detail_customer', d);
  save('request_page', await call('cust', 'listRequests'));
  save('offers', await call('tech', 'offers'));
  save('request_detail_offered_technician', await call('tech', 'getRequest', { id: d.id }));
  const accepted: any = await call('tech', 'respondToOffer', { offerId: `${d.id}_tech`, accept: true });
  save('request_detail_assigned_technician', accepted);
  save('jobs', await call('tech', 'jobs', { active: true }));
  await call('tech', 'advanceJob', { id: d.id, to: 'en_route' });
  await call('tech', 'advanceJob', { id: d.id, to: 'arrived' });
  save('request_detail_quoted', await call('tech', 'sendQuote', { id: d.id, amountMinor: 25000, note: 'parts included' }));
  await call('cust', 'decideQuote', { id: d.id, approve: true });
  await call('cust', 'sendMessage', { id: d.id, text: 'Please call when you arrive' });
  save('messages', await call('tech', 'messages', { id: d.id }));
  save('request_detail_completed', await call('tech', 'advanceJob', { id: d.id, to: 'completed' }));
  await call('cust', 'rate', { id: d.id, stars: 5, comment: 'great' });
  save('request_detail_rated', await call('cust', 'getRequest', { id: d.id }));
  save('request_detail_problem', await call('cust', 'reportProblem', { id: d.id, text: 'The leak came back after a day' }));
  save('earnings', await call('tech', 'earnings'));
  save('notifications', await call('cust', 'notifications'));
  save('addresses', await call('cust', 'addresses'));
  save('me_customer', await call('cust', 'me'));
  save('areas', await call('cust', 'areas'));
  // Applications
  await makeUser('newtech', 'technician');
  await call('newtech', 'submitApplication', { body: { fullName: 'New Tech', yearsOfExperience: 4, bio: 'Plumber', specialtyCategoryIds: ['cat-plumbing'], serviceAreaIds: ['area-aswan-city-centre'], documents: [] } });
  save('own_application', await call('newtech', 'ownApplication'));
  save('applications_pending', await call('admin1', 'listApplications', { status: 'pending_review' }));
  save('application_review', await call('admin1', 'getApplication', { id: 'newtech' }));
  save('admin_overview', await call('admin1', 'adminOverview'));
  save('admin_requests', await call('admin1', 'adminRequests', { statuses: [] }));
  const d2: any = await call('cust', 'submitRequest', submission());
  await call('tech2', 'respondToOffer', { offerId: `${d2.id}_tech2`, accept: false }).catch(() => null);
  save('assignable', await call('admin1', 'assignableTechnicians', { requestId: d2.id }));
  expect(d.status).toBe('submitted');
});
