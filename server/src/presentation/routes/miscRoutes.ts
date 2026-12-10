import { Router } from 'express';
import { z } from 'zod';
import multer from 'multer';
import { ValidationError } from '../../domain/errors';
import { adminOnly, asyncHandler, requireAuth } from '../middleware';
import { notificationRepo } from '../../infrastructure/repositories/notificationRepo';
import { auditRepo } from '../../infrastructure/repositories/auditRepo';
import { settingsRepo } from '../../infrastructure/repositories/lookupRepo';
import { notificationService } from '../../application/notificationService';

// Notifications ------------------------------------------------------------

export const notificationRoutes = Router();
notificationRoutes.use(requireAuth);

notificationRoutes.get(
  '/',
  asyncHandler(async (req, res) => {
    res.json(await notificationRepo.listForUser(req.user!.id, req.query.unread_only === 'true'));
  }),
);

notificationRoutes.post(
  '/scan',
  asyncHandler(async (_req, res) => {
    await notificationService.scan();
    res.json({ ok: true });
  }),
);

notificationRoutes.post(
  '/:id/read',
  asyncHandler(async (req, res) => {
    await notificationRepo.markRead(parseInt(req.params.id, 10), req.user!.id);
    res.json({ ok: true });
  }),
);

notificationRoutes.post(
  '/read-all',
  asyncHandler(async (req, res) => {
    await notificationRepo.markAllRead(req.user!.id);
    res.json({ ok: true });
  }),
);

// Audit log ------------------------------------------------------------------

export const auditRoutes = Router();
auditRoutes.use(requireAuth);

auditRoutes.get(
  '/',
  asyncHandler(async (req, res) => {
    res.json(
      await auditRepo.list({
        entityType: req.query.entity_type as string | undefined,
        entityId: req.query.entity_id as string | undefined,
        userId: req.query.user_id as string | undefined,
        page: Math.max(1, parseInt(String(req.query.page ?? '1'), 10)),
        pageSize: Math.min(200, parseInt(String(req.query.page_size ?? '50'), 10)),
      }),
    );
  }),
);

// Settings -------------------------------------------------------------------

export const settingsRoutes = Router();
settingsRoutes.use(requireAuth);

/**
 * Image slots used on generated forms. Stored as base64 in settings, but never
 * returned through the generic settings list (they are large and binary) and
 * only writable through the validated upload endpoint below.
 */
const BRANDING_SLOTS: Record<string, string> = {
  logo: 'org_logo',     // coat of arms, first-page header
  banner: 'org_banner', // banner across the first-page header
  footer: 'org_footer', // footer on every page
};
const BRANDING_KEYS = new Set(Object.values(BRANDING_SLOTS));
const BRANDING_MAX_BYTES = 2 * 1024 * 1024;

/** Identify PNG / JPEG from the file's own bytes; the declared type is not trusted. */
function sniffImage(buf: Buffer): 'image/png' | 'image/jpeg' | null {
  if (buf.length > 8 && buf.subarray(0, 8).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))) {
    return 'image/png';
  }
  if (buf.length > 3 && buf[0] === 0xff && buf[1] === 0xd8 && buf[2] === 0xff) return 'image/jpeg';
  return null;
}

const brandingUpload = multer({
  storage: multer.memoryStorage(),
  limits: { fileSize: BRANDING_MAX_BYTES, files: 1 },
});

function brandingKey(slot: string): string {
  const key = BRANDING_SLOTS[slot];
  if (!key) throw new ValidationError(`Unknown branding slot: ${slot} (use logo, banner or footer)`);
  return key;
}

settingsRoutes.get(
  '/',
  asyncHandler(async (_req, res) => {
    const rows = await settingsRepo.all();
    res.json(
      rows.map((r) =>
        BRANDING_KEYS.has(r.key as string) ? { ...r, value: r.value ? '(image set)' : '', is_image: true } : r,
      ),
    );
  }),
);

// GET /api/settings/branding/:slot — the stored image (404 when none is set).
settingsRoutes.get(
  '/branding/:slot',
  asyncHandler(async (req, res) => {
    const value = await settingsRepo.get(brandingKey(req.params.slot));
    const buf = value ? Buffer.from(value, 'base64') : null;
    const type = buf ? sniffImage(buf) : null;
    if (!buf || !type) {
      res.status(404).json({ error: { code: 'not_found', message: 'No image set' } });
      return;
    }
    res.setHeader('Content-Type', type);
    res.setHeader('Cache-Control', 'private, no-cache');
    res.send(buf);
  }),
);

// PUT /api/settings/branding/:slot — multipart `file`, PNG or JPEG, ≤ 2 MB.
settingsRoutes.put(
  '/branding/:slot',
  adminOnly,
  brandingUpload.single('file'),
  asyncHandler(async (req, res) => {
    const key = brandingKey(req.params.slot);
    if (!req.file) throw new ValidationError('No image uploaded (field name: file)');
    if (!sniffImage(req.file.buffer)) throw new ValidationError('Image must be a PNG or JPEG file');
    await settingsRepo.set(key, req.file.buffer.toString('base64'));
    await auditRepo.log({
      entityType: 'setting', entityId: key, action: 'update',
      newValue: `image uploaded: ${req.file.originalname} (${req.file.size} bytes)`, userId: req.user!.id,
    });
    res.json({ ok: true });
  }),
);

settingsRoutes.delete(
  '/branding/:slot',
  adminOnly,
  asyncHandler(async (req, res) => {
    const key = brandingKey(req.params.slot);
    await settingsRepo.set(key, '');
    await auditRepo.log({ entityType: 'setting', entityId: key, action: 'delete', userId: req.user!.id });
    res.json({ ok: true });
  }),
);

settingsRoutes.put(
  '/:key',
  adminOnly,
  asyncHandler(async (req, res) => {
    if (BRANDING_KEYS.has(req.params.key)) {
      throw new ValidationError('Upload images through /api/settings/branding/:slot');
    }
    const { value } = z.object({ value: z.string() }).parse(req.body);
    await settingsRepo.set(req.params.key, value);
    await auditRepo.log({
      entityType: 'setting', entityId: req.params.key, action: 'update',
      newValue: value, userId: req.user!.id,
    });
    res.json({ ok: true });
  }),
);
