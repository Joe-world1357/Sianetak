import { Ctx, Row } from './ctx';
import { fail } from './errors';
import * as accounts from './ops/accounts';
import * as catalog from './ops/catalog';
import * as requests from './ops/requests';
import * as jobs from './ops/jobs';
import * as technician from './ops/technician';
import * as admin from './ops/admin';
import * as media from './ops/media';
import * as chat from './ops/chat';
import * as notifications from './ops/notifications';

interface Caller { email?: string }

type Op = (ctx: Ctx, args: Row, caller: Caller) => Promise<unknown>;

/** Every operation the app can ask for. Authorization and validation happen inside each one. */
export const OPS: Record<string, Op> = {
  // accounts
  me: (c) => accounts.me(c),
  register: (c, a, who) => accounts.register(c, a, who.email),
  hasAdmin: (c) => accounts.hasAdmin(c),
  setupAdmin: (c, a, who) => accounts.setupAdmin(c, a, who.email),
  createAdmin: accounts.createAdmin,
  updateName: accounts.updateName,
  switchRole: accounts.switchRole,
  registerDevice: accounts.registerDevice,
  unregisterDevice: accounts.unregisterDevice,
  listUsers: accounts.listUsers,
  setUserDisabled: accounts.setUserDisabled,
  // catalog
  categories: (c) => catalog.categories(c),
  category: catalog.category,
  service: catalog.service,
  seedCatalog: (c) => catalog.seedCatalog(c),
  adminCatalog: (c) => catalog.adminCatalog(c),
  saveCategory: catalog.saveCategory,
  saveService: catalog.saveService,
  // customer requests
  requestOptions: (c) => requests.requestOptions(c),
  addresses: (c) => requests.addresses(c),
  deleteAddress: requests.deleteAddress,
  submitRequest: requests.submitRequest,
  listRequests: requests.listRequests,
  getRequest: requests.getRequest,
  cancelRequest: requests.cancelRequest,
  decideQuote: requests.decideQuote,
  rate: requests.rate,
  reportProblem: requests.reportProblem,
  // technician
  ownApplication: (c) => technician.ownApplication(c),
  submitApplication: technician.submitApplication,
  areas: (c) => technician.serviceAreas(c),
  offers: (c) => jobs.offers(c),
  respondToOffer: jobs.respondToOffer,
  availability: (c) => jobs.availability(c),
  setAvailability: jobs.setAvailability,
  jobs: jobs.jobs,
  advanceJob: jobs.advanceJob,
  sendQuote: jobs.sendQuote,
  earnings: (c) => jobs.earnings(c),
  // chat + notifications + media
  messages: chat.messages,
  sendMessage: chat.sendMessage,
  notifications: (c) => notifications.list(c),
  markNotificationsRead: (c) => notifications.markAllRead(c),
  registerMedia: media.registerMedia,
  removeMedia: media.removeMedia,
  // admin
  listApplications: admin.listApplications,
  getApplication: admin.getApplication,
  decideApplication: admin.decideApplication,
  adminOverview: (c) => admin.adminOverview(c),
  adminRequests: admin.adminRequests,
  resolveProblem: admin.resolveProblem,
  assignableTechnicians: admin.assignableTechnicians,
  assign: admin.assign,
};

export async function handle(ctx: Ctx, op: string, args: Row, caller: Caller): Promise<unknown> {
  const fn = Object.prototype.hasOwnProperty.call(OPS, op) ? OPS[op] : undefined;
  if (!fn) fail('UNKNOWN_OPERATION', 404);
  const r = await fn(ctx, args ?? {}, caller);
  return r === undefined ? null : r;
}
