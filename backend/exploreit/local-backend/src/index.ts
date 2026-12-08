// nowfrog patch (B10): load .env before any module reads process.env (imports run first)
import 'dotenv/config';
import express from 'express';
import cors from 'cors';
import path from 'path';
import fs from 'fs';
import crypto from 'crypto';
import authRoutes from './routes/auth';
import photoRoutes from './routes/photos';
import syncRoutes from './routes/sync';
import { requireAuth } from './middleware/auth';
import jwt from 'jsonwebtoken';
import sharp from 'sharp';
import db from './db';

const app = express();
const port = process.env.PORT || 3001;

// Ensure photos directory exists
const photosDir = process.env.PHOTOS_DIR 
  ? path.resolve(process.env.PHOTOS_DIR) 
  : path.join(__dirname, '../../photos');

if (!fs.existsSync(photosDir)) {
  fs.mkdirSync(photosDir, { recursive: true });
}

// Auto-import photos from folder that aren't in the DB
const knownFiles = new Set(
  (db.prepare('SELECT filename FROM photos').all() as { filename: string }[]).map(r => r.filename)
);
const imageExts = new Set(['.jpg', '.jpeg', '.png', '.gif', '.webp', '.heic', '.heif']);
const files = fs.readdirSync(photosDir);
let imported = 0;
for (const file of files) {
  if (!knownFiles.has(file) && imageExts.has(path.extname(file).toLowerCase())) {
    const id = crypto.randomUUID();
    db.prepare('INSERT INTO photos (id, filename, hashtags, rating, timestamp) VALUES (?, ?, ?, ?, ?)')
      .run(id, file, '', 0, Math.round(fs.statSync(path.join(photosDir, file)).mtimeMs)); // nowfrog patch (B9): `| 0` truncated ms to 32 bits
    imported++;
  }
}
if (imported > 0) console.log(`Auto-imported ${imported} new photo(s) from folder`);

app.use(cors());
app.use(express.json());

// Ensure thumbs directory exists
const thumbsDir = path.join(photosDir, 'thumbs');
if (!fs.existsSync(thumbsDir)) {
  fs.mkdirSync(thumbsDir, { recursive: true });
}

// nowfrog patch (B5): a file name is one plain path component, never `..`, `/` or `\\`
const SAFE_FILENAME = /^[A-Za-z0-9_-][A-Za-z0-9._ ()-]{0,200}$/;
export const isSafeFilename = (name: string) => SAFE_FILENAME.test(name) && !name.includes('..');

// Auth check for photo routes: `Authorization: Bearer` (nowfrog, B18) or `?token=` (PWA)
const photoAuth = (req: any, res: any, next: any) => {
  const header = (req.headers.authorization || '') as string;
  const token = header.startsWith('Bearer ') ? header.slice(7).trim() : (req.query.token as string);
  if (!token) return res.status(401).send('Unauthorized');
  try {
    if (!process.env.JWT_SECRET) return res.status(500).send('JWT_SECRET not configured');
    jwt.verify(token, process.env.JWT_SECRET);
    next();
  } catch(e) {
    return res.status(401).send('Unauthorized');
  }
};

// Thumbnail endpoint - generates and caches 300px thumbnails
app.get('/photos/thumb/:filename', photoAuth, async (req, res) => {
  const { filename } = req.params;
  if (!isSafeFilename(filename)) return res.status(400).send('Bad file name');
  const thumbPath = path.join(thumbsDir, filename);
  const origPath = path.join(photosDir, filename);

  if (fs.existsSync(thumbPath)) {
    res.setHeader('Cache-Control', 'public, max-age=604800, immutable');
    return res.sendFile(thumbPath);
  }

  if (!fs.existsSync(origPath)) return res.status(404).send('Not found');

  try {
    await sharp(origPath)
      .resize(300, 300, { fit: 'cover' })
      .jpeg({ quality: 70 })
      .toFile(thumbPath);
    res.setHeader('Cache-Control', 'public, max-age=604800, immutable');
    res.sendFile(thumbPath);
  } catch (e) {
    res.sendFile(origPath);
  }
});

// Display-sized copy for the full screen viewer: the originals are several hundred KB each,
// which is what makes photos crawl in. Generated once, then cached next to the thumbnails.
const viewsDir = path.join(photosDir, 'views');
if (!fs.existsSync(viewsDir)) fs.mkdirSync(viewsDir, { recursive: true });

app.get('/photos/view/:filename', photoAuth, async (req, res) => {
  const { filename } = req.params;
  if (!isSafeFilename(filename)) return res.status(400).send('Bad file name');
  const viewPath = path.join(viewsDir, filename);
  const origPath = path.join(photosDir, filename);

  if (fs.existsSync(viewPath)) {
    res.setHeader('Cache-Control', 'public, max-age=604800, immutable');
    return res.sendFile(viewPath);
  }
  if (!fs.existsSync(origPath)) return res.status(404).send('Not found');

  try {
    await sharp(origPath)
      .resize({ width: 1600, withoutEnlargement: true })
      .jpeg({ quality: 80 })
      .toFile(viewPath);
    res.setHeader('Cache-Control', 'public, max-age=604800, immutable');
    res.sendFile(viewPath);
  } catch (e) {
    res.sendFile(origPath);
  }
});

// Full photo access
app.use('/photos', photoAuth, express.static(photosDir, { maxAge: '7d', immutable: true }));

app.use('/api/auth', authRoutes);
app.use('/api/photos', requireAuth, photoRoutes);
app.use('/api/sync', syncRoutes);

// Settings endpoints
app.get('/api/settings/:key', requireAuth, (req, res) => {
  const row = db.prepare('SELECT value, timestamp FROM settings WHERE key = ?').get(req.params.key) as { value: string; timestamp: number } | undefined;
  res.json({ value: row?.value || null, timestamp: row?.timestamp || 0 });
});
app.put('/api/settings/:key', requireAuth, (req, res) => {
  const timestamp = req.body.timestamp || Date.now();
  db.prepare('INSERT OR REPLACE INTO settings (key, value, timestamp) VALUES (?, ?, ?)').run(req.params.key, req.body.value, timestamp);
  res.json({ success: true });
});

app.listen(Number(port), '0.0.0.0', () => {
  console.log(`ExploreIT backend running on http://0.0.0.0:${port}`);
});
