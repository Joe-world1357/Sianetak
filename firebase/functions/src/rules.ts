/** Business rules in one place (approved by the product owner; see docs/FIREBASE_BACKEND.md). */
export const AppRules = {
  /** How long an eligible technician has to accept an offer. */
  offerMinutes: 15,
  commissionPercent: 10,
  maxPhotos: 5,
  maxPhotoBytes: 5 * 1024 * 1024,
  maxOpenRequests: 5,
  scheduleLeadMinutes: 120,
  scheduleDaysAhead: 7,
  /** Appointment windows in minutes from local (Africa/Cairo) midnight. */
  slotWindows: [
    [9 * 60, 12 * 60],
    [12 * 60, 15 * 60],
    [15 * 60, 18 * 60],
    [18 * 60, 21 * 60],
  ] as Array<[number, number]>,
  timeZone: 'Africa/Cairo',
};

/** Cancellation is allowed until work starts (approved policy). */
export const CANCELLABLE = new Set([
  'submitted', 'unmatched', 'assigned', 'en_route', 'arrived', 'quoted', 'quote_rejected',
]);
export const FINAL = new Set(['completed', 'cancelled']);

/** Technician-driven transitions: target -> allowed current statuses. */
export const TECHNICIAN_STEPS: Record<string, string[]> = {
  en_route: ['assigned'],
  arrived: ['en_route'],
  completed: ['in_progress'],
};

export function isStrongPassword(p: string): boolean {
  return p.length >= 8 && p.length <= 128 && /[A-Za-z؀-ۿ]/.test(p) && /[0-9٠-٩]/.test(p);
}

/** Egyptian mobile numbers: returns +20XXXXXXXXXX or null. */
export function normalizeEgyptMobile(raw: string): string | null {
  const digits = raw
    .replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x0660))
    .replace(/[\s\-()+]/g, '');
  const m = /^(?:0020|20|0)?(1[0125]\d{8})$/.exec(digits);
  return m ? `+20${m[1]}` : null;
}

/** UTC instant of local Cairo wall time `minutes` after midnight on the given Cairo date. */
export function cairoInstant(y: number, mo: number, d: number, minutes: number): Date {
  const guess = Date.UTC(y, mo, d, 0, minutes);
  const fmt = new Intl.DateTimeFormat('en-US', {
    timeZone: AppRules.timeZone, hourCycle: 'h23',
    year: 'numeric', month: 'numeric', day: 'numeric', hour: 'numeric', minute: 'numeric',
  });
  const offsetAt = (t: number) => {
    const p = Object.fromEntries(fmt.formatToParts(new Date(t)).map((x) => [x.type, Number(x.value)]));
    return Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute) - Math.floor(t / 60000) * 60000;
  };
  const first = guess - offsetAt(guess);
  return new Date(guess - offsetAt(first));
}

export function cairoToday(now: Date): { y: number; m: number; d: number } {
  const p = Object.fromEntries(
    new Intl.DateTimeFormat('en-US', { timeZone: AppRules.timeZone, year: 'numeric', month: 'numeric', day: 'numeric' })
      .formatToParts(now).map((x) => [x.type, Number(x.value)]),
  );
  return { y: p.year, m: p.month - 1, d: p.day };
}
