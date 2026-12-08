import { Hono } from 'hono';
import { cors } from 'hono/cors';
import { sign, verify } from 'hono/jwt';

// HalfFrog Worker, patched for the nowfrog native client (backend/halffrog/DEPLOY.md lists every change).
// All changes are additive: the PWA and the PC scripts keep working unchanged.

type Bindings = {
  DB: D1Database;
  BUCKET: R2Bucket;
  APP_PASSWORD: string;
  JWT_SECRET: string;
  IGDB_CLIENT_ID: string;
  IGDB_CLIENT_SECRET: string;
};

const app = new Hono<{ Bindings: Bindings }>();
app.use('*', cors());

// [nowfrog] Uniform JSON for unhandled errors (a malformed body used to become a text 500).
app.onError((err, c) => {
  if (err instanceof SyntaxError) return c.json({ error: 'Invalid JSON body' }, 400);
  console.error(err);
  return c.json({ error: 'Internal error' }, 500);
});

// Un client con l'orologio avanti non deve poter far vincere per sempre una
// modifica vecchia: il tempo dichiarato viene accettato ma limitato.
const CLOCK_TOLERANCE = 60000;
const clampTs = (value: unknown, now: number): number => {
  const n = Number(value);
  if (!Number.isFinite(n) || n <= 0) return now;
  return Math.min(n, now + CLOCK_TOLERANCE);
};

// Il token per le risorse dura a lungo e, entro il periodo, e sempre identico:
// e questo che permette al browser di tenere in cache le immagini invece di
// riscaricarle a ogni accesso.
const ASSET_PERIOD = 30 * 24 * 60 * 60 * 1000;
const issueAssetToken = (secret: string, now: number) => {
  const exp = Math.floor(now / ASSET_PERIOD) * ASSET_PERIOD + ASSET_PERIOD * 3;
  return sign({ scope: 'assets', exp: Math.floor(exp / 1000) }, secret);
};
const issueApiToken = (secret: string, now: number) =>
  sign({ sub: 'admin', exp: Math.floor(now / 1000) + 60 * 60 * 24 * 7 }, secret);

const thumbName = (filename: string) => filename.replace(/\.[^.]+$/, '') + '.webp';

// [nowfrog] Upload hygiene (bug 15): a client-chosen name becomes an R2 key suffix, so it must be one plain
// file name. Names the PWA and the PC produce ({gameId}_{hash8}.{ext}, cover_..., *.webp) all pass unchanged.
const MAX_UPLOAD = 25 * 1024 * 1024;
const plainName = (name: unknown, exts: string[]): string | null => {
  const n = String(name ?? '');
  if (!n || n.length > 200 || /[\\/\x00-\x1f]/.test(n) || n.startsWith('.')) return null;
  const ext = n.split('.').pop()?.toLowerCase() || '';
  return exts.includes(ext) ? n : null;
};
const IMAGE_EXTS = ['jpg', 'jpeg', 'png', 'webp', 'gif', 'heic'];

// ---- Root ----
app.get('/', (c) => c.json({ name: 'HALF-FROG API', status: 'ok', version: '1.2.0' }));

// ---- Auth ----
// [nowfrog] Bug 11: failed logins are counted per IP (and overall) in D1; past the limit the answer is 429.
// If the table is missing (migration not applied) the check is skipped, so login never breaks.
const LOGIN_WINDOW = 15 * 60 * 1000;
const LOGIN_MAX_PER_IP = 10;
const LOGIN_MAX_TOTAL = 50;

async function loginBlocked(db: D1Database, ip: string, now: number): Promise<boolean> {
  try {
    const since = now - LOGIN_WINDOW;
    const perIp = await db.prepare('SELECT COUNT(*) AS n FROM login_failures WHERE ip = ? AND at >= ?').bind(ip, since).first<{ n: number }>();
    const total = await db.prepare('SELECT COUNT(*) AS n FROM login_failures WHERE at >= ?').bind(since).first<{ n: number }>();
    return Number(perIp?.n || 0) >= LOGIN_MAX_PER_IP || Number(total?.n || 0) >= LOGIN_MAX_TOTAL;
  } catch { return false; }
}

async function noteLoginFailure(db: D1Database, ip: string, now: number) {
  try {
    await db.batch([
      db.prepare('INSERT INTO login_failures (ip, at) VALUES (?, ?)').bind(ip, now),
      db.prepare('DELETE FROM login_failures WHERE at < ?').bind(now - 24 * 60 * 60 * 1000),
    ]);
  } catch { /* table missing: no throttle */ }
}

app.post('/api/auth/login', async (c) => {
  let password: unknown;
  try { ({ password } = await c.req.json()); } catch { return c.json({ error: 'Invalid JSON body' }, 400); }
  const stored = c.env.APP_PASSWORD?.trim();
  const secret = c.env.JWT_SECRET?.trim();
  if (!stored || !secret) return c.json({ error: 'Server not configured' }, 500);

  const now = Date.now();
  const ip = c.req.header('CF-Connecting-IP') || 'unknown';
  if (await loginBlocked(c.env.DB, ip, now)) {
    c.header('Retry-After', '900');
    return c.json({ error: 'Too many attempts, try again later' }, 429);
  }

  const enc = new TextEncoder();
  const inputHash = new Uint8Array(await crypto.subtle.digest('SHA-256', enc.encode(typeof password === 'string' ? password : '')));
  const storedHash = new Uint8Array(await crypto.subtle.digest('SHA-256', enc.encode(stored)));
  let match = inputHash.length === storedHash.length;
  for (let i = 0; i < storedHash.length; i++) match = match && (inputHash[i] === storedHash[i]);

  if (match) {
    const token = await issueApiToken(secret, now);
    const assetToken = await issueAssetToken(secret, now);
    return c.json({ token, assetToken });
  }
  await noteLoginFailure(c.env.DB, ip, now);
  await new Promise(r => setTimeout(r, 2000));
  return c.json({ error: 'Invalid password' }, 401);
});

app.get('/api/auth/check', async (c) => {
  const token = c.req.header('Authorization')?.split(' ')[1];
  if (!token) return c.json({ valid: false });
  try {
    const secret = c.env.JWT_SECRET?.trim();
    const payload = await verify(token, secret, 'HS256');
    if ((payload as any)?.scope === 'assets') return c.json({ valid: false });
    // Il token per le risorse viene rinnovato qui, cosi una sessione lunga non
    // deve rifare l'accesso solo perche il periodo e scaduto.
    return c.json({ valid: true, assetToken: await issueAssetToken(secret, Date.now()) });
  } catch { return c.json({ valid: false }); }
});

// [nowfrog] Bug 2: the asset token (scope "assets", stable for 30 days, visible in every image URL) is no
// longer accepted as an API token. The PWA never sends it as a bearer token.
const auth = async (c: any, next: any) => {
  const token = c.req.header('Authorization')?.split(' ')[1];
  if (!token) return c.json({ error: 'Unauthorized' }, 401);
  let payload: any;
  try { payload = await verify(token, c.env.JWT_SECRET?.trim(), 'HS256'); }
  catch { return c.json({ error: 'Invalid token' }, 401); }
  if (payload?.scope === 'assets') return c.json({ error: 'Invalid token' }, 401);
  return next();
};

// [nowfrog] New: a valid API token buys a fresh 7-day one, so a device does not have to keep the password.
app.post('/api/auth/refresh', auth, async (c) => {
  const secret = c.env.JWT_SECRET?.trim();
  const now = Date.now();
  return c.json({ token: await issueApiToken(secret, now), assetToken: await issueAssetToken(secret, now) });
});

// [nowfrog] Bug 13: the bare paths are protected explicitly too, not only their sub-paths.
for (const p of ['/api/games', '/api/tags', '/api/screenshots', '/api/sync', '/api/settings', '/api/activity']) {
  app.use(p, auth);
  app.use(`${p}/*`, auth);
}

// ---- Games CRUD ----
app.get('/api/games', async (c) => {
  const { results } = await c.env.DB.prepare('SELECT id, data, timestamp FROM games ORDER BY timestamp DESC').all();
  const games = (results || []).map((r: any) => ({ ...JSON.parse(r.data), _ts: r.timestamp }));
  return c.json({ games });
});

// La regola "vince la modifica piu recente" vale anche qui, non solo nei client:
// una modifica fatta offline e consegnata in ritardo non deve cancellare una
// modifica piu recente fatta da un altro dispositivo nel frattempo.
const UPSERT_GIOCO = `INSERT INTO games (id, data, timestamp, updated_at) VALUES (?, ?, ?, ?)
  ON CONFLICT(id) DO UPDATE SET data = excluded.data, timestamp = excluded.timestamp, updated_at = excluded.updated_at
  WHERE excluded.timestamp >= games.timestamp`;

const currentGame = async (db: D1Database, id: string) => {
  const row = await db.prepare('SELECT data, timestamp FROM games WHERE id = ?').bind(id).first<{ data: string; timestamp: number }>();
  return row ? { ...JSON.parse(row.data), _ts: Number(row.timestamp) } : null;
};

app.post('/api/games', async (c) => {
  const { game } = await c.req.json();
  if (!game?.id || typeof game.id !== 'string') return c.json({ error: 'Missing game id' }, 400);
  const now = Date.now();
  const ts = clampTs(game._ts, now);

  // Se il gioco e stato cancellato dopo questa modifica, la cancellazione vince
  // e il gioco non risorge.
  const tomba = await c.env.DB.prepare('SELECT timestamp FROM deleted_games WHERE id = ?')
    .bind(game.id).first<{ timestamp: number }>();
  if (tomba && ts < Number(tomba.timestamp)) {
    return c.json({ success: false, rejected: 'deleted', timestamp: Number(tomba.timestamp) });
  }

  const data = JSON.stringify({ ...game, _ts: ts });
  await c.env.DB.batch([
    c.env.DB.prepare(UPSERT_GIOCO).bind(game.id, data, ts, now),
    c.env.DB.prepare('DELETE FROM deleted_games WHERE id = ?').bind(game.id),
  ]);

  // Si restituisce quello che e rimasto scritto davvero: se ha vinto una
  // versione piu recente gia presente, il client lo scopre al prossimo delta.
  const salvato = await c.env.DB.prepare('SELECT data, timestamp FROM games WHERE id = ?')
    .bind(game.id).first<{ data: string; timestamp: number }>();
  const effettivo = Number(salvato?.timestamp ?? ts);
  const accepted = effettivo === ts;
  // [nowfrog] Bug 1: when an older write loses, the winning record comes back so the client can adopt it
  // instead of keeping its old content with the new time.
  if (!accepted && salvato) {
    return c.json({ success: true, timestamp: effettivo, updated_at: now, accepted, game: { ...JSON.parse(salvato.data), _ts: effettivo } });
  }
  return c.json({ success: true, timestamp: effettivo, updated_at: now, accepted });
});

// [nowfrog] Bug 5: the batch honours deletions like the single route (an older write does not resurrect a
// deleted game, and only an accepted write clears the tombstone), skips elements without an id instead of
// failing the whole batch, and reports per game. `success`, `count` and `updated_at` keep their meaning.
app.post('/api/games/batch', async (c) => {
  const { games } = await c.req.json();
  if (!Array.isArray(games)) return c.json({ error: 'Invalid' }, 400);
  const now = Date.now();
  const valid = games.filter((g: any) => g && typeof g.id === 'string' && g.id);
  const { results: lapidi } = await c.env.DB.prepare('SELECT id, timestamp FROM deleted_games').all();
  const cancellati = new Map((lapidi || []).map((r: any) => [r.id, Number(r.timestamp)]));
  const stmtUpsert = c.env.DB.prepare(UPSERT_GIOCO);
  const stmtClean = c.env.DB.prepare('DELETE FROM deleted_games WHERE id = ?');
  const results: any[] = [];
  const batch: D1PreparedStatement[] = [];
  for (const g of valid) {
    const ts = clampTs(g._ts, now);
    const tomba = cancellati.get(g.id);
    if (tomba !== undefined && ts < tomba) { results.push({ id: g.id, accepted: false, rejected: 'deleted', timestamp: tomba }); continue; }
    batch.push(stmtUpsert.bind(g.id, JSON.stringify({ ...g, _ts: ts }), ts, now), stmtClean.bind(g.id));
    results.push({ id: g.id, ts });
  }
  if (batch.length) await c.env.DB.batch(batch);
  for (const r of results) {
    if (r.rejected) continue;
    const row = await c.env.DB.prepare('SELECT timestamp FROM games WHERE id = ?').bind(r.id).first<{ timestamp: number }>();
    r.timestamp = Number(row?.timestamp ?? r.ts);
    r.accepted = r.timestamp === r.ts;
    delete r.ts;
  }
  return c.json({ success: true, count: games.length, updated_at: now, results, skipped: games.length - valid.length });
});

// An R2 object may be shared by two games (same save name or cover): delete it only if no other game uses it.
const usedByOtherGame = async (db: D1Database, field: 'cover' | 'saveFile', value: string, exceptId: string) => {
  const row = await db.prepare(`SELECT id FROM games WHERE id <> ? AND json_extract(data, '$.${field}') = ? LIMIT 1`)
    .bind(exceptId, value).first();
  return !!row;
};

// [nowfrog] Bug 16: `?ts=` (client delete time, clamped) dates the tombstone, so a deletion delivered late does
// not beat an edit made elsewhere in the meantime: if the stored game is newer than the deletion, nothing is
// deleted and the newer record comes back. D1 changes are one batch; R2 objects go afterwards and only when no
// other game references them (bug 8.8, shared save names). Without `ts` the behaviour is the old one.
app.delete('/api/games/:id', async (c) => {
  const id = c.req.param('id');
  const now = Date.now();
  const tsParam = c.req.query('ts');
  const ts = tsParam ? clampTs(tsParam, now) : now;
  const row = await c.env.DB.prepare('SELECT data, timestamp FROM games WHERE id = ?').bind(id).first<{ data: string; timestamp: number }>();
  if (row && tsParam && Number(row.timestamp) > ts) {
    return c.json({ success: false, rejected: 'newer', game: { ...JSON.parse(row.data), _ts: Number(row.timestamp) } });
  }
  const { results: ss } = await c.env.DB.prepare('SELECT id, filename FROM screenshots WHERE game_id = ?').bind(id).all();
  const stmts = [
    ...(ss || []).map((s: any) => c.env.DB.prepare('INSERT OR REPLACE INTO deleted_screenshots (id, timestamp, updated_at) VALUES (?, ?, ?)').bind(s.id, ts, now)),
    c.env.DB.prepare('DELETE FROM screenshots WHERE game_id = ?').bind(id),
    c.env.DB.prepare('DELETE FROM games WHERE id = ?').bind(id),
    c.env.DB.prepare('INSERT OR REPLACE INTO deleted_games (id, timestamp, updated_at) VALUES (?, ?, ?)').bind(id, ts, now),
  ];
  await c.env.DB.batch(stmts);
  if (row) {
    const g = JSON.parse(row.data);
    if (g.cover && !(await usedByOtherGame(c.env.DB, 'cover', g.cover, id))) await c.env.BUCKET.delete(`covers/${g.cover}`);
    if (g.saveFile && !(await usedByOtherGame(c.env.DB, 'saveFile', g.saveFile, id))) await c.env.BUCKET.delete(`saves/${g.saveFile}`);
  }
  for (const s of ss || []) {
    const fn = (s as any).filename;
    await c.env.BUCKET.delete(`screenshots/${fn}`);
    await c.env.BUCKET.delete(`thumbs/${thumbName(fn)}`);
  }
  return c.json({ success: true });
});

app.get('/api/games/deleted', async (c) => {
  const { results } = await c.env.DB.prepare('SELECT * FROM deleted_games').all();
  return c.json(results);
});

// ---- Tags ----
app.get('/api/tags', async (c) => {
  const { results } = await c.env.DB.prepare('SELECT * FROM tags ORDER BY label').all();
  const tags = (results || []).map((r: any) => ({ id: r.id, label: r.label, hidden: !!r.hidden, _ts: r.timestamp }));
  return c.json({ tags });
});

app.post('/api/tags/batch', async (c) => {
  const { tags } = await c.req.json();
  if (!Array.isArray(tags)) return c.json({ error: 'Invalid' }, 400);
  const now = Date.now();
  // Un dispositivo che non sa ancora della cancellazione rimanda l'elenco
  // completo, tag eliminato compreso: non deve farlo risorgere. Vince solo una
  // modifica fatta dopo la cancellazione.
  const { results: lapidi } = await c.env.DB.prepare('SELECT id, timestamp FROM deleted_tags').all();
  const cancellati = new Map((lapidi || []).map((r: any) => [r.id, Number(r.timestamp)]));
  // Come per i giochi: una modifica vecchia non sovrascrive una piu recente.
  const stmt = c.env.DB.prepare(`INSERT INTO tags (id, label, hidden, timestamp, updated_at) VALUES (?, ?, ?, ?, ?)
    ON CONFLICT(id) DO UPDATE SET label = excluded.label, hidden = excluded.hidden,
      timestamp = excluded.timestamp, updated_at = excluded.updated_at
    WHERE excluded.timestamp >= tags.timestamp`);
  const stmtClean = c.env.DB.prepare('DELETE FROM deleted_tags WHERE id = ?');
  // [nowfrog] A tag without id or label is skipped instead of failing the whole batch with a 500.
  const batch = tags.filter((t: any) => t && t.id != null && typeof t.label === 'string' && t.label).flatMap((t: any) => {
    const ts = clampTs(t._ts, now);
    const tomba = cancellati.get(String(t.id));
    if (tomba !== undefined && ts <= tomba) return [];
    return [stmt.bind(String(t.id), t.label, t.hidden ? 1 : 0, ts, now), stmtClean.bind(String(t.id))];
  });
  if (batch.length) await c.env.DB.batch(batch);
  return c.json({ success: true, updated_at: now });
});

app.delete('/api/tags/:id', async (c) => {
  const id = c.req.param('id');
  const ts = Date.now();
  await c.env.DB.batch([
    c.env.DB.prepare('DELETE FROM tags WHERE id = ?').bind(id),
    c.env.DB.prepare('INSERT OR REPLACE INTO deleted_tags (id, timestamp, updated_at) VALUES (?, ?, ?)').bind(id, ts, ts),
  ]);
  return c.json({ success: true });
});

// ---- Screenshots ----
app.get('/api/screenshots', async (c) => {
  const { results } = await c.env.DB.prepare('SELECT * FROM screenshots ORDER BY timestamp DESC').all();
  return c.json({ screenshots: results || [] });
});

app.post('/api/screenshots', async (c) => {
  const formData = await c.req.parseBody();
  const file = formData['file'] as File;
  const gameId = formData['gameId'] as string;
  const customFilename = formData['filename'] as string;
  if (!file || typeof file === 'string' || !gameId) return c.json({ error: 'Missing data' }, 400);
  if (file.size > MAX_UPLOAD) return c.json({ error: 'File too large' }, 413);

  // Use provided filename if given (for sync), otherwise generate one
  let filename: string | null;
  if (customFilename) {
    filename = plainName(customFilename, IMAGE_EXTS);
    if (!filename) return c.json({ error: 'Invalid filename' }, 400);
  } else {
    const ext = (file.name.split('.').pop()?.toLowerCase() || 'jpg').replace(/[^a-z0-9]/g, '') || 'jpg';
    filename = `${gameId}_${crypto.randomUUID()}.${ext}`;
  }
  const id = filename.replace(/[^a-zA-Z0-9]/g, '_');
  const ts = Date.now();

  await c.env.BUCKET.put(`screenshots/${filename}`, file, { httpMetadata: { contentType: file.type || 'image/jpeg' } });
  // [nowfrog] Bug 4: uploading a file again (same content = same name = same id) clears its tombstone, so the
  // screenshot is not dropped again on every device right after being re-added.
  await c.env.DB.batch([
    c.env.DB.prepare('INSERT OR REPLACE INTO screenshots (id, game_id, filename, timestamp, updated_at) VALUES (?, ?, ?, ?, ?)').bind(id, gameId, filename, ts, ts),
    c.env.DB.prepare('DELETE FROM deleted_screenshots WHERE id = ?').bind(id),
  ]);
  return c.json({ id, gameId, filename, timestamp: ts }, 201);
});

app.delete('/api/screenshots/:id', async (c) => {
  const id = c.req.param('id');
  const ss = await c.env.DB.prepare('SELECT filename FROM screenshots WHERE id = ?').bind(id).first<{ filename: string }>();
  if (ss) {
    await c.env.BUCKET.delete(`screenshots/${ss.filename}`);
    await c.env.BUCKET.delete(`thumbs/${thumbName(ss.filename)}`);
  }
  const ts = Date.now();
  await c.env.DB.batch([
    c.env.DB.prepare('DELETE FROM screenshots WHERE id = ?').bind(id),
    c.env.DB.prepare('INSERT OR REPLACE INTO deleted_screenshots (id, timestamp, updated_at) VALUES (?, ?, ?)').bind(id, ts, ts),
  ]);
  return c.json({ success: true });
});

app.get('/api/screenshots/deleted', async (c) => {
  const { results } = await c.env.DB.prepare('SELECT * FROM deleted_screenshots').all();
  return c.json(results);
});

// ---- Saves (R2) ----
app.use('/api/saves', auth);
app.use('/api/saves/*', auth);

// Il nome arriva dal client, quindi va ridotto a un nome semplice: non deve
// poter contenere un percorso ne uscire dalla cartella saves/.
const nomeSalvataggio = (proposto: unknown, gameId: string): string => {
  const grezzo = String(proposto || '').split(/[\\/]/).pop() || '';
  const pulito = grezzo.replace(/[\x00-\x1f]/g, '').trim();
  if (!pulito || !pulito.toLowerCase().endsWith('.zip') || pulito.length > 150) {
    return `save_${gameId}.zip`;
  }
  return pulito;
};

// [nowfrog] Bug 8: with `link=0` the route only stores the file; the client sets `saveFile` itself through the
// normal last-writer-wins game update. Without it (PWA) the game row is still updated, but as a conditional
// update of the existing row (never a blind replace, never a resurrection), and an old file is deleted only if
// no other game uses it.
app.post('/api/saves', async (c) => {
  const formData = await c.req.parseBody();
  const file = formData['file'] as File;
  const gameId = formData['gameId'] as string;
  if (!file || typeof file === 'string' || !gameId) return c.json({ error: 'Missing data' }, 400);
  if (file.size > 100 * 1024 * 1024) return c.json({ error: 'File too large' }, 413);

  const filename = nomeSalvataggio(formData['filename'], gameId);
  await c.env.BUCKET.put(`saves/${filename}`, file, { httpMetadata: { contentType: 'application/zip' } });
  if (String(formData['link'] ?? '') === '0') return c.json({ success: true, filename });

  const game = await c.env.DB.prepare('SELECT data, timestamp FROM games WHERE id = ?').bind(gameId).first<{ data: string; timestamp: number }>();
  if (game) {
    const g = JSON.parse(game.data);
    // Se il salvataggio cambia nome, il file vecchio non serve piu.
    if (g.saveFile && g.saveFile !== filename && !(await usedByOtherGame(c.env.DB, 'saveFile', g.saveFile, gameId))) {
      await c.env.BUCKET.delete(`saves/${g.saveFile}`);
    }
    g.saveFile = filename;
    const ts = Math.max(Date.now(), Number(game.timestamp) + 1);
    g._ts = ts;
    await c.env.DB.prepare('UPDATE games SET data = ?, timestamp = ?, updated_at = ? WHERE id = ? AND timestamp = ?')
      .bind(JSON.stringify(g), ts, Date.now(), gameId, game.timestamp).run();
  }
  return c.json({ success: true, filename });
});

app.delete('/api/saves/:gameId', async (c) => {
  const gameId = c.req.param('gameId');
  if (c.req.query('link') === '0') {
    const filename = nomeSalvataggio(c.req.query('filename'), gameId);
    if (!(await usedByOtherGame(c.env.DB, 'saveFile', filename, gameId))) await c.env.BUCKET.delete(`saves/${filename}`);
    return c.json({ success: true });
  }
  const game = await c.env.DB.prepare('SELECT data, timestamp FROM games WHERE id = ?').bind(gameId).first<{ data: string; timestamp: number }>();
  if (game) {
    const g = JSON.parse(game.data);
    // Il nome vero e quello registrato nel gioco: dedurlo dall'identificativo
    // funzionava solo finche i file si chiamavano save_<id>.zip.
    if (g.saveFile && !(await usedByOtherGame(c.env.DB, 'saveFile', g.saveFile, gameId))) await c.env.BUCKET.delete(`saves/${g.saveFile}`);
    delete g.saveFile;
    const ts = Math.max(Date.now(), Number(game.timestamp) + 1);
    g._ts = ts;
    await c.env.DB.prepare('UPDATE games SET data = ?, timestamp = ?, updated_at = ? WHERE id = ? AND timestamp = ?')
      .bind(JSON.stringify(g), ts, Date.now(), gameId, game.timestamp).run();
  }
  return c.json({ success: true });
});

// ---- Covers (R2) ----
// Senza queste due righe chiunque poteva scrivere nel bucket senza autenticarsi.
app.use('/api/covers', auth);
app.use('/api/covers/*', auth);

app.post('/api/covers', async (c) => {
  const formData = await c.req.parseBody();
  const file = formData['file'] as File;
  const filename = plainName(formData['filename'], IMAGE_EXTS);
  if (!file || typeof file === 'string' || !formData['filename']) return c.json({ error: 'Missing data' }, 400);
  if (!filename) return c.json({ error: 'Invalid filename' }, 400);
  if (file.size > MAX_UPLOAD) return c.json({ error: 'File too large' }, 413);
  await c.env.BUCKET.put(`covers/${filename}`, file, { httpMetadata: { contentType: file.type || 'image/jpeg' } });
  return c.json({ success: true, filename });
});

// ---- Miniature (R2) ----
// Le griglie mostrano queste, non gli originali: un riquadro da 110 px non deve
// scaricare un PNG da 5 MB.
app.use('/api/thumbs', auth);
app.use('/api/thumbs/*', auth);

// [nowfrog] The name stays `<stem>.webp` (the PC sync and the asset route rely on it), but the stored content
// type follows the file: iOS cannot always encode WebP, so the app may send a JPEG thumbnail.
app.post('/api/thumbs', async (c) => {
  const formData = await c.req.parseBody();
  const file = formData['file'] as File;
  const filename = plainName(formData['filename'], ['webp']);
  if (!file || typeof file === 'string' || !formData['filename']) return c.json({ error: 'Missing data' }, 400);
  if (!filename) return c.json({ error: 'Invalid filename' }, 400);
  if (file.size > 5 * 1024 * 1024) return c.json({ error: 'File too large' }, 413);
  const type = /^image\/(jpeg|png|webp)$/.test(file.type || '') ? file.type : 'image/webp';
  await c.env.BUCKET.put(`thumbs/${filename}`, file, { httpMetadata: { contentType: type } });
  return c.json({ success: true, filename });
});

// Elenco delle miniature gia presenti, per non rigenerare quelle che ci sono.
app.get('/api/thumbs', async (c) => {
  const names: string[] = [];
  let cursor: string | undefined;
  do {
    const list = await c.env.BUCKET.list({ prefix: 'thumbs/', cursor, limit: 1000 });
    for (const obj of list.objects) names.push(obj.key.slice('thumbs/'.length));
    cursor = list.truncated ? list.cursor : undefined;
  } while (cursor);
  return c.json({ thumbs: names });
});

// ---- Settings ----
// [nowfrog] Bug 14: keys are plain names, and an older write does not overwrite a newer one.
const SETTING_KEY = /^[A-Za-z0-9._-]{1,64}$/;

app.get('/api/settings/:key', async (c) => {
  const key = c.req.param('key');
  if (!SETTING_KEY.test(key)) return c.json({ error: 'Invalid key' }, 400);
  const row = await c.env.DB.prepare('SELECT value, timestamp FROM settings WHERE key = ?').bind(key).first<{ value: string; timestamp: number }>();
  return c.json({ value: row?.value || null, timestamp: row?.timestamp || 0 });
});

app.put('/api/settings/:key', async (c) => {
  const key = c.req.param('key');
  if (!SETTING_KEY.test(key)) return c.json({ error: 'Invalid key' }, 400);
  const { value, timestamp } = await c.req.json();
  if (typeof value !== 'string' || value.length > 64 * 1024) return c.json({ error: 'Invalid value' }, 400);
  const ts = clampTs(timestamp, Date.now());
  await c.env.DB.prepare(`INSERT INTO settings (key, value, timestamp) VALUES (?, ?, ?)
    ON CONFLICT(key) DO UPDATE SET value = excluded.value, timestamp = excluded.timestamp
    WHERE excluded.timestamp >= settings.timestamp`).bind(key, value, ts).run();
  return c.json({ success: true });
});

// ---- Serve assets from R2 (with token auth) ----
// [nowfrog] The token may also come as `Authorization: Bearer` (native clients keep it out of URLs and cache
// keys). `?token=` keeps working for the PWA.
const assetAuth = async (c: any): Promise<boolean> => {
  const token = c.req.query('token') || c.req.header('Authorization')?.split(' ')[1];
  if (!token) return false;
  try { await verify(token, c.env.JWT_SECRET?.trim(), 'HS256'); return true; }
  catch { return false; }
};

app.get('/assets/covers/:filename', async (c) => {
  if (!await assetAuth(c)) return c.text('Unauthorized', 401);
  const object = await c.env.BUCKET.get(`covers/${c.req.param('filename')}`);
  if (!object) return c.text('Not found', 404);
  const headers = new Headers();
  object.writeHttpMetadata(headers);
  headers.set('Cache-Control', 'public, max-age=604800, immutable');
  return new Response(object.body, { headers });
});

app.get('/assets/saves/:filename', async (c) => {
  if (!await assetAuth(c)) return c.text('Unauthorized', 401);
  const object = await c.env.BUCKET.get(`saves/${c.req.param('filename')}`);
  if (!object) return c.text('Not found', 404);
  const headers = new Headers();
  headers.set('Content-Type', 'application/zip');
  headers.set('Content-Disposition', `attachment; filename="${c.req.param('filename').replace(/"/g, '')}"`);
  return new Response(object.body, { headers });
});

app.get('/assets/screenshots/:filename', async (c) => {
  if (!await assetAuth(c)) return c.text('Unauthorized', 401);
  const object = await c.env.BUCKET.get(`screenshots/${c.req.param('filename')}`);
  if (!object) return c.text('Not found', 404);
  const headers = new Headers();
  object.writeHttpMetadata(headers);
  headers.set('Cache-Control', 'public, max-age=604800, immutable');
  return new Response(object.body, { headers });
});

app.get('/assets/thumbs/:filename', async (c) => {
  if (!await assetAuth(c)) return c.text('Unauthorized', 401);
  const name = c.req.param('filename');
  let object = await c.env.BUCKET.get(`thumbs/${name}`);
  let fallback = false;
  if (!object) {
    // Ripiego sull'originale: finche le miniature non ci sono tutte,
    // l'interfaccia mostra l'immagine intera invece di un riquadro vuoto.
    // L'estensione di partenza non e nota (.jpg, .png, ...), quindi si chiede a D1.
    const base = name.replace(/\.webp$/, '');
    const row = await c.env.DB.prepare('SELECT filename FROM screenshots WHERE filename LIKE ? LIMIT 1')
      .bind(base + '.%').first<{ filename: string }>();
    if (row) object = await c.env.BUCKET.get(`screenshots/${row.filename}`);
    fallback = !!object;
  }
  if (!object) return c.text('Not found', 404);
  const headers = new Headers();
  object.writeHttpMetadata(headers);
  // [nowfrog] Bug 12: the original served in place of a missing thumbnail is cached for minutes, not a year,
  // so the real thumbnail replaces it once uploaded.
  headers.set('Cache-Control', fallback ? 'public, max-age=300' : 'public, max-age=31536000, immutable');
  return new Response(object.body, { headers });
});

// ---- Activity (nowfrog, dossier §9.1) ----
// Events the user records when they happen (added, started, completed, rated, played minutes…). Same rules as
// games: client ids, last-writer-wins on `timestamp`, tombstones, and a place in /api/sync/state.
const ACTIVITY_UPSERT = `INSERT INTO activity_events (id, section, kind, game_id, title, at, value, note, timestamp, updated_at)
  VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
  ON CONFLICT(id) DO UPDATE SET section = excluded.section, kind = excluded.kind, game_id = excluded.game_id,
    title = excluded.title, at = excluded.at, value = excluded.value, note = excluded.note,
    timestamp = excluded.timestamp, updated_at = excluded.updated_at
  WHERE excluded.timestamp >= activity_events.timestamp`;

app.post('/api/activity/batch', async (c) => {
  const { events } = await c.req.json();
  if (!Array.isArray(events)) return c.json({ error: 'Invalid' }, 400);
  if (events.length > 500) return c.json({ error: 'Too many events (max 500)' }, 400);
  const now = Date.now();
  const { results: lapidi } = await c.env.DB.prepare('SELECT id, timestamp FROM deleted_activity').all();
  const cancellati = new Map((lapidi || []).map((r: any) => [r.id, Number(r.timestamp)]));
  const stmt = c.env.DB.prepare(ACTIVITY_UPSERT);
  const results: any[] = [];
  const batch: D1PreparedStatement[] = [];
  for (const e of events) {
    if (!e || typeof e.id !== 'string' || !e.id || typeof e.kind !== 'string' || typeof e.itemId !== 'string') {
      results.push({ id: e?.id ?? null, accepted: false, rejected: 'invalid' });
      continue;
    }
    const ts = clampTs(e.timestamp, now);
    const tomba = cancellati.get(e.id);
    if (tomba !== undefined && ts <= tomba) { results.push({ id: e.id, accepted: false, rejected: 'deleted' }); continue; }
    const at = Number(e.at);
    const value = e.value == null || !Number.isFinite(Number(e.value)) ? null : Number(e.value);
    batch.push(stmt.bind(e.id, String(e.section || 'games'), e.kind, e.itemId, String(e.title || ''),
      Number.isFinite(at) ? at : now, value, e.note == null ? null : String(e.note), ts, now));
    results.push({ id: e.id, accepted: true });
  }
  if (batch.length) await c.env.DB.batch(batch);
  return c.json({ success: true, updated_at: now, results });
});

app.delete('/api/activity/:id', async (c) => {
  const id = c.req.param('id');
  const now = Date.now();
  await c.env.DB.batch([
    c.env.DB.prepare('DELETE FROM activity_events WHERE id = ?').bind(id),
    c.env.DB.prepare('INSERT OR REPLACE INTO deleted_activity (id, timestamp, updated_at) VALUES (?, ?, ?)').bind(id, now, now),
  ]);
  return c.json({ success: true });
});

const activityRow = (r: any) => ({ id: r.id, section: r.section, kind: r.kind, itemId: r.game_id, title: r.title, at: r.at,
  value: r.value, note: r.note, timestamp: r.timestamp, updated_at: r.updated_at });

app.get('/api/activity', async (c) => {
  const since = Number(c.req.query('since')) || 0;
  const where = ['updated_at >= ?'];
  const binds: any[] = [since];
  if (c.req.query('game_id')) { where.push('game_id = ?'); binds.push(c.req.query('game_id')); }
  if (c.req.query('from')) { where.push('at >= ?'); binds.push(Number(c.req.query('from')) || 0); }
  if (c.req.query('to')) { where.push('at < ?'); binds.push(Number(c.req.query('to')) || 0); }
  const { results } = await c.env.DB.prepare(`SELECT * FROM activity_events WHERE ${where.join(' AND ')} ORDER BY at`).bind(...binds).all();
  return c.json({ events: (results || []).map(activityRow) });
});

// ---- Stato per la sincronizzazione ----
// Con since=0 restituisce tutto, quindi i client vecchi continuano a funzionare;
// con un segnalibro restituisce solo cio che e cambiato dopo.
app.get('/api/sync/state', async (c) => {
  const since = Number(c.req.query('since')) || 0;
  const [games, tags, screenshots, deletedGames, deletedSS, deletedTags] = await Promise.all([
    c.env.DB.prepare('SELECT id, data, timestamp, updated_at FROM games WHERE updated_at >= ?').bind(since).all(),
    c.env.DB.prepare('SELECT * FROM tags WHERE updated_at >= ?').bind(since).all(),
    c.env.DB.prepare('SELECT * FROM screenshots WHERE updated_at >= ?').bind(since).all(),
    c.env.DB.prepare('SELECT * FROM deleted_games WHERE updated_at >= ?').bind(since).all(),
    c.env.DB.prepare('SELECT * FROM deleted_screenshots WHERE updated_at >= ?').bind(since).all(),
    c.env.DB.prepare('SELECT * FROM deleted_tags WHERE updated_at >= ?').bind(since).all(),
  ]);
  // [nowfrog] Activity rides along (new keys; old clients ignore them). Missing tables are tolerated.
  let activity: any = { results: [] }, deletedActivity: any = { results: [] };
  try {
    [activity, deletedActivity] = await Promise.all([
      c.env.DB.prepare('SELECT * FROM activity_events WHERE updated_at >= ?').bind(since).all(),
      c.env.DB.prepare('SELECT * FROM deleted_activity WHERE updated_at >= ?').bind(since).all(),
    ]);
  } catch { /* migration 004 not applied yet */ }

  // Il confronto e >= e il cursore e il massimo visto: un record puo arrivare
  // due volte, mai zero. La fusione e idempotente, quindi il doppione non fa
  // danni mentre un buco ne farebbe.
  let cursor = since;
  for (const set of [games, tags, screenshots, deletedGames, deletedSS, deletedTags, activity, deletedActivity]) {
    for (const r of set.results || []) cursor = Math.max(cursor, Number((r as any).updated_at) || 0);
  }

  return c.json({
    games: (games.results || []).map((r: any) => ({ id: r.id, timestamp: r.timestamp, data: JSON.parse(r.data) })),
    tags: (tags.results || []).map((r: any) => ({ id: r.id, label: r.label, hidden: !!r.hidden, timestamp: r.timestamp })),
    screenshots: screenshots.results || [],
    deletedGames: deletedGames.results || [],
    deletedScreenshots: deletedSS.results || [],
    deletedTags: deletedTags.results || [],
    activity: (activity.results || []).map(activityRow),
    deletedActivity: deletedActivity.results || [],
    cursor,
    full: since === 0,
  });
});

// ---- R2 Cleanup ----
// [nowfrog] Bug 9: objects uploaded in the last 24 hours are never deleted: a file whose game update is still
// queued on a device (offline) is not an orphan yet.
const CLEANUP_GRACE = 24 * 60 * 60 * 1000;

app.post('/api/r2/cleanup', auth, async (c) => {
  // Get valid files from D1
  const [games, screenshots] = await Promise.all([
    c.env.DB.prepare('SELECT data FROM games').all(),
    c.env.DB.prepare('SELECT filename FROM screenshots').all(),
  ]);
  const validKeys = new Set<string>();
  for (const r of games.results || []) {
    const g = JSON.parse((r as any).data);
    if (g.cover) validKeys.add(`covers/${g.cover}`);
    // Senza questa riga la pulizia cancellava tutti i salvataggi.
    if (g.saveFile) validKeys.add(`saves/${g.saveFile}`);
  }
  for (const r of screenshots.results || []) {
    const fn = (r as any).filename;
    validKeys.add(`screenshots/${fn}`);
    validKeys.add(`thumbs/${thumbName(fn)}`);
  }

  // List all R2 objects and delete orphans
  const now = Date.now();
  let deleted = 0, kept = 0, recent = 0, cursor: string | undefined;
  do {
    const list = await c.env.BUCKET.list({ cursor, limit: 500 });
    for (const obj of list.objects) {
      if (validKeys.has(obj.key)) { kept++; }
      else if (now - new Date(obj.uploaded).getTime() < CLEANUP_GRACE) { recent++; kept++; }
      else { await c.env.BUCKET.delete(obj.key); deleted++; }
    }
    cursor = list.truncated ? list.cursor : undefined;
  } while (cursor);

  return c.json({ kept, deleted, validKeys: validKeys.size, recent });
});

// ---- IGDB Proxy ----
// [nowfrog] Bug 6: IGDB failures are reported as errors (502 with IGDB's status) instead of a 200 that the
// clients read as "No games found"; a failed Twitch token is not cached.
let igdbToken: string | null = null;
let igdbTokenExpires = 0;

class IGDBError extends Error {
  constructor(public status: number, message: string) { super(message); }
}

async function getIGDBToken(env: Bindings): Promise<string> {
  if (igdbToken && Date.now() < igdbTokenExpires) return igdbToken;
  const res = await fetch('https://id.twitch.tv/oauth2/token', {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: `client_id=${encodeURIComponent(env.IGDB_CLIENT_ID)}&client_secret=${encodeURIComponent(env.IGDB_CLIENT_SECRET)}&grant_type=client_credentials`,
  });
  const data = await res.json().catch(() => ({})) as any;
  if (!res.ok || typeof data.access_token !== 'string') {
    igdbToken = null; igdbTokenExpires = 0;
    throw new IGDBError(res.status || 500, 'IGDB login failed');
  }
  igdbToken = data.access_token;
  igdbTokenExpires = Date.now() + (Math.max(Number(data.expires_in) || 0, 120) - 60) * 1000;
  return igdbToken!;
}

async function igdbFetch(env: Bindings, endpoint: string, body: string) {
  const token = await getIGDBToken(env);
  const res = await fetch(`https://api.igdb.com/v4/${endpoint}`, {
    method: 'POST',
    headers: { 'Client-ID': env.IGDB_CLIENT_ID, 'Authorization': `Bearer ${token}`, 'Content-Type': 'text/plain' },
    body,
  });
  if (res.status === 401) { igdbToken = null; igdbTokenExpires = 0; }
  if (!res.ok) throw new IGDBError(res.status, `IGDB answered ${res.status}`);
  return res.json();
}

const igdbErrorResponse = (c: any, e: unknown) => {
  if (e instanceof IGDBError) {
    if (e.status === 429) c.header('Retry-After', '1');
    return c.json({ error: e.message, igdbStatus: e.status }, 502);
  }
  throw e;
};

// APICalypse string literal: escape backslashes first, then quotes.
const apicalypseString = (s: string) => s.replace(/\\/g, '\\\\').replace(/"/g, '\\"');

app.use('/api/igdb/*', auth);

app.post('/api/igdb/search', async (c) => {
  const { query } = await c.req.json();
  if (!query || typeof query !== 'string' || !query.trim()) return c.json({ error: 'Missing query' }, 400);
  if (query.length > 200) return c.json({ error: 'Query too long' }, 400);
  const body = `search "${apicalypseString(query.trim())}"; fields name,summary,cover.url,cover.image_id,genres.name,platforms.name,platforms.abbreviation,involved_companies.company.name,involved_companies.publisher,involved_companies.developer,first_release_date,rating; where version_parent = null; limit 15;`;
  try { return c.json(await igdbFetch(c.env, 'games', body)); } catch (e) { return igdbErrorResponse(c, e); }
});

app.post('/api/igdb/platforms', async (c) => {
  const { names } = await c.req.json();
  if (!Array.isArray(names) || !names.length) return c.json({ error: 'Missing names' }, 400);
  const nameList = names.filter((n: unknown) => typeof n === 'string').slice(0, 50).map((n: string) => `"${apicalypseString(n)}"`).join(',');
  if (!nameList) return c.json({ error: 'Missing names' }, 400);
  const body = `fields name,abbreviation,platform_logo.image_id; where abbreviation = (${nameList}) | name = (${nameList}); limit 50;`;
  try { return c.json(await igdbFetch(c.env, 'platforms', body)); } catch (e) { return igdbErrorResponse(c, e); }
});

app.post('/api/igdb/details', async (c) => {
  // Il valore finisce dentro una query IGDB: deve essere un intero, non testo.
  const igdbId = Number((await c.req.json()).igdbId);
  if (!Number.isInteger(igdbId) || igdbId <= 0) return c.json({ error: 'Invalid igdbId' }, 400);
  try {
    const [game, ttb] = await Promise.all([
      igdbFetch(c.env, 'games', `fields name,summary,storyline,cover.url,cover.image_id,genres.name,platforms.name,platforms.abbreviation,involved_companies.company.name,involved_companies.publisher,involved_companies.developer,first_release_date,rating,game_modes.name; where id = ${igdbId};`),
      igdbFetch(c.env, 'game_time_to_beats', `fields *; where game_id = ${igdbId}; limit 1;`).catch(() => []),
    ]);
    const result = (game as any[])?.[0] || null;
    if (result && (ttb as any[])?.length) result.time_to_beat = (ttb as any[])[0];
    return c.json(result);
  } catch (e) { return igdbErrorResponse(c, e); }
});

export default app;
