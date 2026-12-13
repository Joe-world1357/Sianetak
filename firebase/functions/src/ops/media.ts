import { getStorage } from 'firebase-admin/storage';
import { Ctx, Row, requireUser, stamp } from '../ctx';
import { fail } from '../errors';
import { AppRules } from '../rules';

export function sniffContentType(b: Uint8Array): string | null {
  const starts = (m: number[]) => b.length >= m.length && m.every((x, i) => b[i] === x);
  if (starts([0xff, 0xd8, 0xff])) return 'image/jpeg';
  if (starts([0x89, 0x50, 0x4e, 0x47])) return 'image/png';
  if (starts([0x25, 0x50, 0x44, 0x46])) return 'application/pdf';
  return null;
}

export const mediaPath = (ownerId: string, id: string) => `media/${ownerId}/${id}`;

/**
 * The app uploads the file straight to Cloud Storage (storage rules: owner only, size and type
 * limited), then calls this. The server checks the real bytes (not the claimed type) and
 * only then records the file, so a bad upload is deleted and never usable.
 */
export async function registerMedia(ctx: Ctx, args: Row): Promise<Row> {
  const me = await requireUser(ctx);
  const id = String(args.id ?? '');
  const purpose = String(args.purpose ?? '');
  if (!/^[A-Za-z0-9_-]{8,64}$/.test(id) || !['request_photo', 'technician_document'].includes(purpose)) fail('VALIDATION_FAILED');
  if (purpose === 'technician_document' && me.role !== 'technician') fail('FORBIDDEN', 403);
  if (purpose === 'request_photo' && me.role !== 'customer') fail('FORBIDDEN', 403);
  const file = (ctx as any).bucket?.file(mediaPath(me.id, id)) ?? getStorage().bucket().file(mediaPath(me.id, id));
  const [exists] = await file.exists();
  if (!exists) fail('MEDIA_NOT_FOUND', 404);
  const [bytes] = await file.download({ start: 0, end: 16 });
  const [meta] = await file.getMetadata();
  const size = Number(meta.size);
  const type = sniffContentType(bytes);
  const limit = type?.startsWith('image/') ? AppRules.maxPhotoBytes : 2 * AppRules.maxPhotoBytes;
  const bad = !type || (purpose === 'request_photo' && !type.startsWith('image/')) || size > limit;
  if (bad) {
    await file.delete({ ignoreNotFound: true });
    fail(!type || (purpose === 'request_photo' && !type.startsWith('image/')) ? 'UNSUPPORTED_FILE_TYPE' : 'FILE_TOO_LARGE', size > limit ? 413 : 415);
  }
  await ctx.db.doc(`media/${id}`).create({
    ownerId: me.id, purpose, contentType: type, byteSize: size, attached: false, readers: [me.id], ...stamp(ctx, true),
  });
  return { id, contentType: type, byteSize: size };
}

export async function removeMedia(ctx: Ctx, args: Row): Promise<void> {
  const me = await requireUser(ctx);
  const ref = ctx.db.doc(`media/${String(args.id)}`);
  const s = await ref.get();
  if (!s.exists || s.data()!.ownerId !== me.id || s.data()!.attached === true) return;
  await ref.delete();
  await getStorage().bucket().file(mediaPath(me.id, ref.id)).delete({ ignoreNotFound: true });
}
