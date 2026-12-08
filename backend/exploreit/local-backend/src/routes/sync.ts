import { Router } from 'express';
import db from '../db';
import fs from 'fs';
import path from 'path';
import sharp from 'sharp';
import jwt from 'jsonwebtoken';

const router = Router();
// nowfrog patch: the Worker address comes from .env (CLOUDFLARE_API_URL), read when a sync starts (B10).
const SAFE_FILENAME = /^[A-Za-z0-9_-][A-Za-z0-9._ ()-]{0,200}$/;
const isSafeFilename = (name: string) => typeof name === 'string' && SAFE_FILENAME.test(name) && !name.includes('..');

router.post('/', async (req, res) => {
  const token = req.headers.authorization;
  if (!token) return res.status(401).json({ error: 'Unauthorized' });
  // nowfrog patch (B16): the token is verified, not only present
  try {
    if (!process.env.JWT_SECRET) return res.status(500).json({ error: 'JWT_SECRET not configured' });
    jwt.verify(token.split(' ')[1] || '', process.env.JWT_SECRET);
  } catch {
    return res.status(401).json({ error: 'Invalid token' });
  }
  const cloudUrl = process.env.CLOUDFLARE_API_URL;
  if (!cloudUrl) return res.status(500).json({ error: 'Set CLOUDFLARE_API_URL in backend/.env' });

  // SSE setup
  res.setHeader('Content-Type', 'text/event-stream');
  res.setHeader('Cache-Control', 'no-cache');
  res.setHeader('Connection', 'keep-alive');
  res.flushHeaders();

  const send = (step: string, current: number, total: number) => {
    res.write(`data: ${JSON.stringify({ step, current, total })}\n\n`);
  };

  // nowfrog patch (B7): every cloud answer is checked; failures are counted and reported at the end
  const failures: string[] = [];
  const cloud = async (what: string, url: string, init?: RequestInit): Promise<Response | null> => {
    try {
      const r = await fetch(url, init);
      if (!r.ok) { failures.push(`${what}: HTTP ${r.status}`); return null; }
      return r;
    } catch (e: any) {
      failures.push(`${what}: ${e?.message || e}`);
      return null;
    }
  };
  const photosDir = process.env.PHOTOS_DIR ? path.resolve(process.env.PHOTOS_DIR) : path.join(__dirname, '../../../photos');

  try {
    send('Fetching cloud data...', 0, 1);

    const cloudPhotosRes = await fetch(`${cloudUrl}/api/photos`, { headers: { Authorization: token } });
    if (!cloudPhotosRes.ok) throw new Error(`Cloud photo list: HTTP ${cloudPhotosRes.status}`);
    const cloudPhotos = await cloudPhotosRes.json();

    const cloudDeletedRes = await fetch(`${cloudUrl}/api/photos/deleted`, { headers: { Authorization: token } });
    if (!cloudDeletedRes.ok) throw new Error(`Cloud tombstones: HTTP ${cloudDeletedRes.status}`);
    const cloudDeleted = await cloudDeletedRes.json();
    const cloudDeletedIds = new Set(cloudDeleted.map((d: any) => d.id));

    const localPhotos = db.prepare('SELECT * FROM photos').all() as any[];
    const localDeleted = db.prepare('SELECT * FROM deleted_photos').all() as any[];
    const localDeletedIds = new Set(localDeleted.map(d => d.id));

    const localPhotosMap = new Map(localPhotos.map(p => [p.id, p]));
    const cloudPhotosMap = new Map(cloudPhotos.map((p: any) => [p.id, p]));

    const totalSteps = localPhotos.length + cloudPhotos.length;
    let done = 0;

    // Sync local → cloud
    for (const localPhoto of localPhotos) {
      done++;
      if (cloudDeletedIds.has(localPhoto.id)) {
        send('Removing locally deleted photo...', done, totalSteps);
        db.prepare('DELETE FROM photos WHERE id = ?').run(localPhoto.id);
        // nowfrog patch (B24): the thumbnail and display copy go too
        if (isSafeFilename(localPhoto.filename)) {
          for (const dir of [photosDir, path.join(photosDir, 'thumbs'), path.join(photosDir, 'views')]) {
            const filePath = path.join(dir, localPhoto.filename);
            if (fs.existsSync(filePath)) fs.unlinkSync(filePath);
          }
        }
      } else if (!cloudPhotosMap.has(localPhoto.id)) {
        send('Uploading to cloud...', done, totalSteps);
        const filePath = path.join(photosDir, localPhoto.filename);
        if (fs.existsSync(filePath)) {
          const fileBuffer = fs.readFileSync(filePath);
          const blob = new Blob([fileBuffer]);
          const formData = new FormData();
          formData.append('photo', blob, localPhoto.filename);
          formData.append('hashtags', localPhoto.hashtags);
          formData.append('rating', localPhoto.rating.toString());
          formData.append('id', localPhoto.id);
          formData.append('timestamp', localPhoto.timestamp.toString());

          const pushed = await cloud(`Upload ${localPhoto.id}`, `${cloudUrl}/api/photos/sync`, {
            method: 'POST',
            headers: { Authorization: token },
            body: formData as any
          });
          if (!pushed) continue;

          // Upload thumbnail too
          try {
            const thumbDir = path.join(photosDir, 'thumbs');
            if (!fs.existsSync(thumbDir)) fs.mkdirSync(thumbDir, { recursive: true });
            const thumbPath = path.join(thumbDir, localPhoto.filename);
            if (!fs.existsSync(thumbPath)) {
              await sharp(filePath).resize(300, 300, { fit: 'cover' }).jpeg({ quality: 70 }).toFile(thumbPath);
            }
            const thumbBuffer = fs.readFileSync(thumbPath);
            const thumbBlob = new Blob([thumbBuffer]);
            const thumbForm = new FormData();
            thumbForm.append('file', thumbBlob, `thumb_${localPhoto.filename}`);
            await cloud(`Thumbnail ${localPhoto.id}`, `${cloudUrl}/api/photos/upload-thumb`, {
              method: 'POST',
              headers: { Authorization: token },
              body: thumbForm as any
            });
          } catch (e) { /* thumbnail upload is best-effort */ }
        }
      } else {
        send('Syncing metadata...', done, totalSteps);
        const cloudPhoto = cloudPhotosMap.get(localPhoto.id);
        if (cloudPhoto.timestamp > localPhoto.timestamp) {
           db.prepare('UPDATE photos SET hashtags = ?, rating = ?, timestamp = ? WHERE id = ?')
             .run(cloudPhoto.hashtags, cloudPhoto.rating, cloudPhoto.timestamp, localPhoto.id);
        } else if (localPhoto.timestamp > cloudPhoto.timestamp) {
           await cloud(`Update ${localPhoto.id}`, `${cloudUrl}/api/photos/${encodeURIComponent(localPhoto.id)}`, {
             method: 'PUT',
             headers: { 'Content-Type': 'application/json', Authorization: token },
             body: JSON.stringify({ hashtags: localPhoto.hashtags, rating: localPhoto.rating, timestamp: localPhoto.timestamp })
           });
        }
        // nowfrog patch (B8): no thumbnail re-upload for photos the cloud already has (the Worker makes its own)
      }
    }

    // Sync cloud → local
    for (const cloudPhoto of cloudPhotos) {
      done++;
      if (localDeletedIds.has(cloudPhoto.id)) {
        send('Deleting from cloud...', done, totalSteps);
        await cloud(`Delete ${cloudPhoto.id}`, `${cloudUrl}/api/photos/${encodeURIComponent(cloudPhoto.id)}`, { method: 'DELETE', headers: { Authorization: token } });
      } else if (!localPhotosMap.has(cloudPhoto.id)) {
        send('Downloading from cloud...', done, totalSteps);
        // nowfrog patch: a cloud file name never leaves photos/ (B5), the token goes in the header (B18)
        if (!isSafeFilename(cloudPhoto.filename)) { failures.push(`Download ${cloudPhoto.id}: unsafe file name`); continue; }
        const photoRes = await cloud(`Download ${cloudPhoto.id}`, `${cloudUrl}/photos/${encodeURIComponent(cloudPhoto.filename)}`,
          { headers: { Authorization: token } });
        if (photoRes) {
          const buffer = await photoRes.arrayBuffer();
          fs.writeFileSync(path.join(photosDir, cloudPhoto.filename), Buffer.from(buffer));
          db.prepare('INSERT INTO photos (id, filename, hashtags, rating, timestamp) VALUES (?, ?, ?, ?, ?)')
            .run(cloudPhoto.id, cloudPhoto.filename, cloudPhoto.hashtags, cloudPhoto.rating, cloudPhoto.timestamp);
        }
      } else {
        send('Checking...', done, totalSteps);
      }
    }

    // Sync deletions
    for (const d of cloudDeleted) {
       db.prepare('INSERT OR IGNORE INTO deleted_photos (id, timestamp) VALUES (?, ?)').run(d.id, d.timestamp);
    }
    for (const d of localDeleted) {
       if (!cloudDeletedIds.has(d.id)) {
          await cloud(`Tombstone ${d.id}`, `${cloudUrl}/api/photos/deleted`, {
             method: 'POST',
             headers: { 'Content-Type': 'application/json', Authorization: token },
             body: JSON.stringify(d)
          });
       }
    }

    // Sync settings (row_texts, profile_photo_order) — most recent edit wins
    send('Syncing settings...', totalSteps, totalSteps);
    const settingsKeys = ['row_texts', 'profile_photo_order'];
    for (const key of settingsKeys) {
      try {
        const localRow = db.prepare('SELECT value, timestamp FROM settings WHERE key = ?').get(key) as { value: string; timestamp: number } | undefined;
        const cloudRes = await cloud(`Setting ${key}`, `${cloudUrl}/api/settings/${key}`, { headers: { Authorization: token } });
        if (!cloudRes) continue;
        const cloudData = await cloudRes.json() as { value: string | null; timestamp: number };
        const localTs = localRow?.timestamp || 0;
        const cloudTs = cloudData.timestamp || 0;

        if (localRow?.value && !cloudData.value) {
          // Local has it, cloud doesn't → push to cloud
          await cloud(`Setting ${key}`, `${cloudUrl}/api/settings/${key}`, {
            method: 'PUT',
            headers: { 'Content-Type': 'application/json', Authorization: token },
            body: JSON.stringify({ value: localRow.value, timestamp: localTs })
          });
        } else if (cloudData.value && !localRow?.value) {
          // Cloud has it, local doesn't → pull from cloud
          db.prepare('INSERT OR REPLACE INTO settings (key, value, timestamp) VALUES (?, ?, ?)').run(key, cloudData.value, cloudTs);
        } else if (localRow?.value && cloudData.value && localRow.value !== cloudData.value) {
          if (localTs >= cloudTs) {
            // Local is newer → push to cloud
            await cloud(`Setting ${key}`, `${cloudUrl}/api/settings/${key}`, {
              method: 'PUT',
              headers: { 'Content-Type': 'application/json', Authorization: token },
              body: JSON.stringify({ value: localRow.value, timestamp: localTs })
            });
          } else {
            // Cloud is newer → pull from cloud
            db.prepare('INSERT OR REPLACE INTO settings (key, value, timestamp) VALUES (?, ?, ?)').run(key, cloudData.value, cloudTs);
          }
        }
      } catch (e) { /* best-effort */ }
    }

    if (failures.length > 0) {
      // nowfrog patch (B7): a partial sync is reported as an error, so the caller does not record a success
      res.write(`data: ${JSON.stringify({ step: 'error', error: `${failures.length} step(s) failed: ${failures.slice(0, 5).join('; ')}` })}\n\n`);
      return res.end();
    }
    res.write(`data: ${JSON.stringify({ step: 'done', current: totalSteps, total: totalSteps })}\n\n`);
    res.end();
  } catch (err: any) {
    console.error(err);
    res.write(`data: ${JSON.stringify({ step: 'error', error: err.message })}\n\n`);
    res.end();
  }
});
export default router;
