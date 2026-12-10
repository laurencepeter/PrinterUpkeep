import archiver from 'archiver';
import yauzl from 'yauzl';
import ExcelJS from 'exceljs';
import { Writable } from 'stream';
import { PoolClient } from 'pg';
import { config } from '../config';
import { pool, query, withTransaction } from '../db/pool';
import { ValidationError } from '../domain/errors';
import { fileStorage, StorageNotFound } from '../infrastructure/storage/fileStorage';

/**
 * Full-system backup and restore.
 *
 * A backup is a ZIP:
 *   manifest.json            format, creation time, applied migrations, row counts
 *   data/<table>.json        every row of every app table, as Postgres' own JSON
 *   files/<fileId>__<name>   every uploaded document, named by its ticket_files id
 *
 * Tables are discovered from the database (not hard-coded), so tables added by
 * later migrations are included automatically. Rows are serialised with
 * json_agg and restored with json_populate_recordset, so Postgres does every
 * type conversion (dates, numerics, arrays, timestamps) itself: nothing is
 * shifted by the API's time zone or rounded by JavaScript.
 *
 * Restore REPLACES the data: every table is emptied and refilled in foreign-key
 * order, with the original primary keys kept, so tickets keep their history,
 * files and links. Files are then written back to storage under their original
 * keys, which re-attaches each one to its ticket via ticket_files.
 */

const FORMAT = 'printerupkeep-backup';
const FORMAT_VERSION = 1;

/** Never exported: bookkeeping and short-lived secrets. */
const EXCLUDED_TABLES = new Set(['schema_migrations', 'auth_handoff_codes']);

/**
 * Tables merged (upserted) instead of replaced on restore, so settings added by
 * newer migrations survive restoring an older backup.
 */
const MERGE_TABLES: Record<string, string> = { settings: 'key' };

/** Limits that protect the API from oversized or malicious archives. */
const MAX_DATA_BYTES = 512 * 1024 * 1024; // all data/*.json combined, uncompressed
const MAX_FILE_BYTES = 200 * 1024 * 1024; // any single stored document
const INSERT_CHUNK = 500;

export interface BackupManifest {
  format: string;
  format_version: number;
  created_at: string;
  created_by?: string;
  schema: string;
  migrations: string[];
  tables: Record<string, number>;
  files: { exported: number; missing: string[] };
}

export interface RestoreSummary {
  tables: Record<string, number>;
  files: { restored: number; missing: string[]; skipped: string[] };
  backup_created_at: string;
}

function ident(name: string): string {
  if (!/^[a-z_][a-z0-9_]*$/.test(name)) throw new ValidationError(`Unsupported table name: ${name}`);
  return `"${name}"`;
}

/** File names inside the archive: <ticket_files.id>__<sanitised original name>. */
function archiveFileName(id: string, fileName: string): string {
  const safe = String(fileName ?? 'file').replace(/[^\w.\-]+/g, '_').slice(0, 150);
  return `files/${id}__${safe}`;
}

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** All app tables, ordered so every table comes after the tables it references. */
async function tablesInDependencyOrder(client?: PoolClient): Promise<string[]> {
  const run = client ? client.query.bind(client) : pool.query.bind(pool);
  const tables = (
    await run(
      `SELECT table_name FROM information_schema.tables
       WHERE table_schema = $1 AND table_type = 'BASE TABLE' ORDER BY table_name`,
      [config.db.schema],
    )
  ).rows.map((r: { table_name: string }) => r.table_name).filter((t: string) => !EXCLUDED_TABLES.has(t));

  const deps = (
    await run(
      `SELECT c.relname AS child, p.relname AS parent
       FROM pg_constraint k
       JOIN pg_class c ON c.oid = k.conrelid
       JOIN pg_class p ON p.oid = k.confrelid
       JOIN pg_namespace n ON n.oid = c.relnamespace
       WHERE k.contype = 'f' AND n.nspname = $1 AND c.relname <> p.relname`,
      [config.db.schema],
    )
  ).rows as Array<{ child: string; parent: string }>;

  const parents = new Map<string, Set<string>>(tables.map((t: string) => [t, new Set<string>()]));
  for (const d of deps) {
    if (parents.has(d.child) && parents.has(d.parent)) parents.get(d.child)!.add(d.parent);
  }
  const ordered: string[] = [];
  const done = new Set<string>();
  const visiting = new Set<string>();
  const visit = (t: string) => {
    if (done.has(t)) return;
    if (visiting.has(t)) throw new Error(`Circular foreign keys involving ${t}`);
    visiting.add(t);
    for (const p of parents.get(t) ?? []) visit(p);
    visiting.delete(t);
    done.add(t);
    ordered.push(t);
  };
  tables.forEach(visit);
  return ordered;
}

async function tableJson(table: string): Promise<string> {
  const rows = await query<{ data: string }>(
    `SELECT coalesce(json_agg(t), '[]'::json)::text AS data FROM (SELECT * FROM ${ident(table)} ORDER BY 1) t`,
  );
  return rows[0].data;
}

async function appliedMigrations(client?: PoolClient): Promise<string[]> {
  const run = client ? client.query.bind(client) : pool.query.bind(pool);
  return (await run(`SELECT version FROM schema_migrations ORDER BY version`)).rows.map(
    (r: { version: string }) => r.version,
  );
}

export const backupService = {
  /** Stream a full ZIP backup (data + documents) to `out`. */
  async exportZip(out: Writable, createdBy: string): Promise<void> {
    const archive = archiver('zip', { zlib: { level: 6 } });
    const finished = new Promise<void>((resolve, reject) => {
      archive.on('error', reject);
      out.on('close', resolve);
      out.on('finish', resolve);
    });
    archive.pipe(out);

    const tables = await tablesInDependencyOrder();
    const manifest: BackupManifest = {
      format: FORMAT,
      format_version: FORMAT_VERSION,
      created_at: new Date().toISOString(),
      created_by: createdBy,
      schema: config.db.schema,
      migrations: await appliedMigrations(),
      tables: {},
      files: { exported: 0, missing: [] },
    };

    for (const table of tables) {
      const json = await tableJson(table);
      manifest.tables[table] = (JSON.parse(json) as unknown[]).length;
      archive.append(json, { name: `data/${table}.json` });
    }

    if (tables.includes('ticket_files')) {
      const files = await query<{ id: string; file_name: string; storage_path: string }>(
        `SELECT id, file_name, storage_path FROM ticket_files ORDER BY created_at`,
      );
      for (const f of files) {
        try {
          const object = await fileStorage.get(f.storage_path);
          archive.append(object.buffer, { name: archiveFileName(f.id, f.file_name) });
          manifest.files.exported++;
        } catch (err) {
          if (!(err instanceof StorageNotFound)) console.error('[backup] could not read', f.storage_path, err);
          manifest.files.missing.push(f.id);
        }
      }
    }

    archive.append(JSON.stringify(manifest, null, 2), { name: 'manifest.json' });
    await archive.finalize();
    await finished;
  },

  /** Human-readable workbook: one sheet per table (no documents, no password hashes). */
  async exportWorkbook(): Promise<Buffer> {
    const workbook = new ExcelJS.Workbook();
    workbook.created = new Date();
    for (const table of await tablesInDependencyOrder()) {
      const rows = JSON.parse(await tableJson(table)) as Array<Record<string, unknown>>;
      const sheet = workbook.addWorksheet(table.slice(0, 31));
      const columns = rows.length
        ? Object.keys(rows[0]).filter((c) => c !== 'password_hash')
        : [];
      sheet.columns = columns.map((c) => ({ header: c, key: c, width: Math.min(40, Math.max(12, c.length + 2)) }));
      sheet.getRow(1).font = { bold: true };
      for (const r of rows) {
        const record: Record<string, unknown> = {};
        for (const c of columns) {
          const v = r[c];
          record[c] = v !== null && typeof v === 'object' ? JSON.stringify(v) : v;
        }
        sheet.addRow(record);
      }
      sheet.views = [{ state: 'frozen', ySplit: 1 }];
    }
    return Buffer.from(await workbook.xlsx.writeBuffer());
  },

  /** Restore a ZIP produced by exportZip. Replaces all data. */
  async restoreZip(zipPath: string): Promise<RestoreSummary> {
    // Pass 1: manifest + table data (small enough to hold in memory).
    const data = new Map<string, Array<Record<string, unknown>>>();
    let manifest: BackupManifest | null = null;
    let dataBytes = 0;
    await forEachEntry(zipPath, async (entry, read) => {
      const name = entry.fileName;
      if (name === 'manifest.json' || (name.startsWith('data/') && name.endsWith('.json'))) {
        dataBytes += entry.uncompressedSize;
        if (dataBytes > MAX_DATA_BYTES) throw new ValidationError('Backup data is too large');
        const text = (await read(MAX_DATA_BYTES)).toString('utf8');
        if (name === 'manifest.json') {
          manifest = JSON.parse(text) as BackupManifest;
        } else {
          const rows = JSON.parse(text);
          if (!Array.isArray(rows)) throw new ValidationError(`${name} is not an array`);
          data.set(name.slice(5, -5), rows);
        }
      }
    });

    const m = manifest as BackupManifest | null;
    if (!m || m.format !== FORMAT) throw new ValidationError('Not a PrinterUpkeep backup (manifest.json missing)');
    if (m.format_version > FORMAT_VERSION) {
      throw new ValidationError('This backup was made by a newer version of PrinterUpkeep — update the app first');
    }

    const summary: RestoreSummary = {
      tables: {},
      files: { restored: 0, missing: [], skipped: [] },
      backup_created_at: m.created_at,
    };

    await withTransaction(async (client) => {
      // One restore at a time.
      await client.query(`SELECT pg_advisory_xact_lock(hashtext('printerupkeep_restore'))`);

      const current = await appliedMigrations(client);
      const newer = (m.migrations ?? []).filter((v) => !current.includes(v));
      if (newer.length) {
        throw new ValidationError(
          `Backup has migrations this server lacks (${newer.join(', ')}) — deploy the latest version first`,
        );
      }

      const tables = await tablesInDependencyOrder(client);
      const replace = tables.filter((t) => !(t in MERGE_TABLES));
      if (replace.length) {
        // CASCADE also empties excluded tables that reference these (e.g. SSO
        // hand-off codes), which can never be valid after a restore anyway.
        await client.query(`TRUNCATE ${replace.map(ident).join(', ')} RESTART IDENTITY CASCADE`);
      }

      for (const table of tables) {
        const rows = data.get(table);
        if (!rows || rows.length === 0) {
          summary.tables[table] = 0;
          continue;
        }
        const targetCols = (
          await client.query(
            `SELECT column_name FROM information_schema.columns
             WHERE table_schema = $1 AND table_name = $2 AND is_generated = 'NEVER'`,
            [config.db.schema, table],
          )
        ).rows.map((r: { column_name: string }) => r.column_name);
        const present = new Set<string>();
        for (const r of rows) Object.keys(r).forEach((k) => present.add(k));
        const cols = targetCols.filter((c: string) => present.has(c));
        if (!cols.length) continue;
        const colList = cols.map(ident).join(', ');
        const conflictKey = MERGE_TABLES[table];
        const onConflict = conflictKey
          ? ` ON CONFLICT (${ident(conflictKey)}) DO UPDATE SET ${cols
              .filter((c: string) => c !== conflictKey)
              .map((c: string) => `${ident(c)} = EXCLUDED.${ident(c)}`)
              .join(', ')}`
          : '';

        for (let i = 0; i < rows.length; i += INSERT_CHUNK) {
          const chunk = rows.slice(i, i + INSERT_CHUNK);
          await client.query(
            `INSERT INTO ${ident(table)} (${colList})
             SELECT ${colList} FROM json_populate_recordset(NULL::${ident(table)}, $1::json)${onConflict}`,
            [JSON.stringify(chunk)],
          );
        }
        summary.tables[table] = rows.length;
      }

      // Move every serial/identity sequence past the restored ids.
      const serials = (
        await client.query(
          `SELECT c.table_name, c.column_name,
                  pg_get_serial_sequence(quote_ident(c.table_schema) || '.' || quote_ident(c.table_name), c.column_name) AS seq
           FROM information_schema.columns c
           WHERE c.table_schema = $1`,
          [config.db.schema],
        )
      ).rows.filter((r: { seq: string | null }) => r.seq) as Array<{ table_name: string; column_name: string; seq: string }>;
      for (const s of serials) {
        await client.query(
          `SELECT setval($1::regclass, COALESCE((SELECT max(${ident(s.column_name)}) FROM ${ident(s.table_name)}), 0) + 1, false)`,
          [s.seq],
        );
      }
    });

    // Pass 2: documents, written back under their original storage keys.
    const fileRows = new Map(
      (data.get('ticket_files') ?? []).map((r) => [String(r.id), String(r.storage_path ?? '')]),
    );
    const seen = new Set<string>();
    await forEachEntry(zipPath, async (entry, read) => {
      const name = entry.fileName;
      if (!name.startsWith('files/') || name.endsWith('/')) return;
      const id = name.slice(6).split('__')[0];
      const key = fileRows.get(id);
      if (!UUID_RE.test(id) || !key || key.includes('..') || key.startsWith('/')) {
        summary.files.skipped.push(name);
        return;
      }
      if (entry.uncompressedSize > MAX_FILE_BYTES) {
        summary.files.skipped.push(name);
        return;
      }
      const buffer = await read(MAX_FILE_BYTES);
      const mime = (data.get('ticket_files') ?? []).find((r) => String(r.id) === id)?.mime_type;
      await fileStorage.put(key, buffer, String(mime ?? 'application/octet-stream'));
      seen.add(id);
      summary.files.restored++;
    });
    for (const id of fileRows.keys()) if (!seen.has(id)) summary.files.missing.push(id);

    return summary;
  },
};

/**
 * Visit every entry of a ZIP on disk, one at a time. `read` buffers the
 * current entry, refusing more than `limit` bytes (guards against zip bombs
 * that lie about their uncompressed size).
 */
function forEachEntry(
  zipPath: string,
  onEntry: (entry: yauzl.Entry, read: (limit: number) => Promise<Buffer>) => Promise<void>,
): Promise<void> {
  return new Promise((resolve, reject) => {
    yauzl.open(zipPath, { lazyEntries: true, autoClose: true }, (err, zip) => {
      if (err || !zip) {
        reject(new ValidationError('The uploaded file is not a valid ZIP archive'));
        return;
      }
      const fail = (e: unknown) => {
        zip.close();
        reject(e);
      };
      zip.on('error', fail);
      zip.on('end', () => resolve());
      zip.on('entry', (entry: yauzl.Entry) => {
        const read = (limit: number) =>
          new Promise<Buffer>((res, rej) => {
            zip.openReadStream(entry, (e, stream) => {
              if (e || !stream) {
                rej(e ?? new Error('Unreadable entry'));
                return;
              }
              const chunks: Buffer[] = [];
              let size = 0;
              stream.on('data', (c: Buffer) => {
                size += c.length;
                if (size > limit) {
                  stream.destroy();
                  rej(new ValidationError(`Archive entry too large: ${entry.fileName}`));
                  return;
                }
                chunks.push(c);
              });
              stream.on('error', rej);
              stream.on('end', () => res(Buffer.concat(chunks)));
            });
          });
        onEntry(entry, read).then(() => zip.readEntry(), fail);
      });
      zip.readEntry();
    });
  });
}
