import { HttpsError, FunctionsErrorCode } from 'firebase-functions/v2/https';

/** Stable application error codes travel in `details.code`; the HTTP-ish status picks the gRPC code. */
const statusToCode: Record<number, FunctionsErrorCode> = {
  400: 'invalid-argument',
  401: 'unauthenticated',
  403: 'permission-denied',
  404: 'not-found',
  409: 'failed-precondition',
  413: 'invalid-argument',
  415: 'invalid-argument',
  422: 'invalid-argument',
  429: 'resource-exhausted',
};

export function fail(code: string, status = 400, details: Record<string, unknown> = {}): never {
  throw new HttpsError(statusToCode[status] ?? 'unknown', code, { code, status, ...details });
}
