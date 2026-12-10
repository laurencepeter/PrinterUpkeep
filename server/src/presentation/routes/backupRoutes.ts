import { Router } from 'express';
import fs from 'fs';
import os from 'os';
import multer from 'multer';
import { z } from 'zod';
import { adminOnly, asyncHandler, requireAuth } from '../middleware';
import { backupService } from '../../application/backupService';
import { auditRepo } from '../../infrastructure/repositories/auditRepo';
import { ValidationError } from '../../domain/errors';

/**
 * Admin-only full backup / restore.
 *
 *   GET  /api/backup/export?format=zip   everything: data + documents (restorable)
 *   GET  /api/backup/export?format=xlsx  one sheet per table, for people to read
 *   POST /api/backup/import              multipart `file` (the ZIP) + `confirm=REPLACE`
 *
 * The ZIP holds user password hashes and every uploaded document: treat it as
 * a secret (encrypted storage, restricted access, delete when no longer needed).
 */
export const backupRoutes = Router();
backupRoutes.use(requireAuth, adminOnly);

const maxMb = parseInt(process.env.BACKUP_MAX_MB ?? '2048', 10);
const upload = multer({
  storage: multer.diskStorage({ destination: os.tmpdir() }),
  limits: { fileSize: maxMb * 1024 * 1024, files: 1 },
});

backupRoutes.get(
  '/export',
  asyncHandler(async (req, res) => {
    const format = z.enum(['zip', 'xlsx']).parse((req.query.format as string) ?? 'zip');
    const stamp = new Date().toISOString().slice(0, 19).replace(/[:T]/g, '-');
    await auditRepo.log({
      entityType: 'system', entityId: 'backup', action: 'export', newValue: format, userId: req.user!.id,
    });
    if (format === 'xlsx') {
      res.setHeader('Content-Type', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
      res.setHeader('Content-Disposition', `attachment; filename="printerupkeep-data-${stamp}.xlsx"`);
      res.send(await backupService.exportWorkbook());
      return;
    }
    res.setHeader('Content-Type', 'application/zip');
    res.setHeader('Content-Disposition', `attachment; filename="printerupkeep-backup-${stamp}.zip"`);
    res.setHeader('Cache-Control', 'no-store');
    await backupService.exportZip(res, req.user!.username);
  }),
);

backupRoutes.post(
  '/import',
  upload.single('file'),
  asyncHandler(async (req, res) => {
    const file = req.file;
    try {
      if (!file) throw new ValidationError('No backup uploaded (field name: file)');
      if (req.body?.confirm !== 'REPLACE') {
        throw new ValidationError('Restoring replaces ALL data — send confirm=REPLACE to proceed');
      }
      const summary = await backupService.restoreZip(file.path);
      // The audit table was just replaced, so this is the first entry after the
      // restore. The restoring admin may not exist in the backup: fall back to
      // an anonymous entry rather than failing on the foreign key.
      const entry = {
        entityType: 'system', entityId: 'backup', action: 'restore',
        newValue: `backup from ${summary.backup_created_at} restored by ${req.user!.username}`,
      };
      await auditRepo
        .log({ ...entry, userId: req.user!.id })
        .catch(() => auditRepo.log(entry))
        .catch(() => undefined);
      res.json(summary);
    } finally {
      if (file) fs.promises.unlink(file.path).catch(() => undefined);
    }
  }),
);
