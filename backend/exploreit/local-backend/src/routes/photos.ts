import { Router } from 'express';
import multer from 'multer';
import path from 'path';
import fs from 'fs';
import crypto from 'crypto';
import sharp from 'sharp';
import db from '../db';

const router = Router();

const photosDir = process.env.PHOTOS_DIR
  ? path.resolve(process.env.PHOTOS_DIR)
  : path.join(__dirname, '../../../photos');

const thumbsDir = path.join(photosDir, 'thumbs');
const viewsDir = path.join(photosDir, 'views');

const storage = multer.diskStorage({
  destination: (req, file, cb) => {
    cb(null, photosDir);
  },
  filename: (req, file, cb) => {
    const ext = path.extname(file.originalname);
    const filename = `${crypto.randomUUID()}${ext}`;
    cb(null, filename);
  }
});

const upload = multer({ storage });

router.post('/', upload.single('photo'), (req, res) => {
  if (!req.file) {
    return res.status(400).json({ error: 'No photo uploaded' });
  }

  const { hashtags, rating } = req.body;
  const id = crypto.randomUUID();
  const filename = req.file.filename;
  const timestamp = Date.now();

  const stmt = db.prepare('INSERT INTO photos (id, filename, hashtags, rating, timestamp) VALUES (?, ?, ?, ?, ?)');
  stmt.run(id, filename, hashtags || '', parseInt(rating) || 0, timestamp);

  // Generate thumbnail and display copy immediately (fire-and-forget, don't block response)
  if (!fs.existsSync(thumbsDir)) fs.mkdirSync(thumbsDir, { recursive: true });
  if (!fs.existsSync(viewsDir)) fs.mkdirSync(viewsDir, { recursive: true });
  sharp(req.file.path)
    .resize(300, 300, { fit: 'cover' })
    .jpeg({ quality: 70 })
    .toFile(path.join(thumbsDir, filename))
    .catch(() => {});
  sharp(req.file.path)
    .resize({ width: 1600, withoutEnlargement: true })
    .jpeg({ quality: 80 })
    .toFile(path.join(viewsDir, filename))
    .catch(() => {});

  res.status(201).json({ id, filename, hashtags, rating, timestamp });
});

// Upload pre-generated thumbnail (from client or sync)
router.post('/upload-thumb', upload.single('file'), (req, res) => {
  if (!req.file) return res.status(400).json({ error: 'No file' });
  // multer saved it to photosDir, move to thumbs
  const src = path.join(photosDir, req.file.filename);
  // nowfrog patch (B4/B5): only `thumb_<filename of a photo>`, never a path that leaves thumbs/
  const target = req.file.originalname.replace(/^thumb_/, '');
  const known = db.prepare('SELECT id FROM photos WHERE filename = ?').get(target);
  if (!/^[A-Za-z0-9_-][A-Za-z0-9._ ()-]{0,200}$/.test(target) || target.includes('..') || !known) {
    fs.unlinkSync(src);
    return res.status(400).json({ error: 'The file must be named thumb_<photo filename>' });
  }
  if (!fs.existsSync(thumbsDir)) fs.mkdirSync(thumbsDir, { recursive: true });
  const dest = path.join(thumbsDir, target);
  try {
    fs.renameSync(src, dest);
  } catch {
    // If rename fails (cross-device), copy and delete
    fs.copyFileSync(src, dest);
    fs.unlinkSync(src);
  }
  res.json({ success: true });
});

// Tags endpoint — aggregated tag list with counts and preview photos
router.get('/tags', (req, res) => {
  // SQL string literals must be single-quoted: better-sqlite3 reads "" as a column name and errors out
  const photos = db.prepare("SELECT id, filename, hashtags FROM photos WHERE hashtags != '' AND hashtags IS NOT NULL").all() as { id: string; filename: string; hashtags: string }[];
  const tagMap = new Map<string, { count: number; previews: { id: string; filename: string }[] }>();

  for (const photo of photos) {
    const tags = photo.hashtags.split(/[\s,]+/).map(t => t.trim().replace(/^#/, '').toLowerCase()).filter(t => t.length > 0);
    for (const tag of tags) {
      if (!tagMap.has(tag)) tagMap.set(tag, { count: 0, previews: [] });
      const entry = tagMap.get(tag)!;
      entry.count++;
      if (entry.previews.length < 3) entry.previews.push({ id: photo.id, filename: photo.filename });
    }
  }

  const result = Array.from(tagMap.entries())
    .sort((a, b) => a[0].localeCompare(b[0]))
    .map(([name, data]) => ({ name, count: data.count, previews: data.previews }));

  res.json(result);
});

// List photos — supports pagination (?limit=50&offset=0) and tag filter (?tag=nature)
// Without limit: returns plain array (backward compat for sync)
router.get('/', (req, res) => {
  const limit = parseInt(req.query.limit as string) || 0;
  const offset = parseInt(req.query.offset as string) || 0;
  const tag = (req.query.tag as string || '').toLowerCase().replace(/^#/, '');

  if (tag) {
    const all = db.prepare('SELECT * FROM photos ORDER BY timestamp DESC').all() as any[];
    const filtered = all.filter(p => {
      const tags = (p.hashtags || '').split(/[\s,]+/).map((t: string) => t.trim().replace(/^#/, '').toLowerCase()).filter((t: string) => t.length > 0);
      return tags.includes(tag);
    });
    const total = filtered.length;
    const photos = limit > 0 ? filtered.slice(offset, offset + limit) : filtered;
    return res.json({ photos, total, hasMore: limit > 0 && offset + photos.length < total });
  }

  if (limit > 0) {
    const total = (db.prepare('SELECT COUNT(*) as count FROM photos').get() as { count: number }).count;
    const photos = db.prepare('SELECT * FROM photos ORDER BY timestamp DESC LIMIT ? OFFSET ?').all(limit, offset);
    return res.json({ photos, total, hasMore: offset + (photos as any[]).length < total });
  }

  // No limit = return all as array (backward compat for sync)
  const photos = db.prepare('SELECT * FROM photos ORDER BY timestamp DESC').all();
  res.json(photos);
});

router.put('/:id', (req, res) => {
  const { id } = req.params;
  const { hashtags, rating, timestamp } = req.body;
  const ts = timestamp || Date.now();

  const stmt = db.prepare('UPDATE photos SET hashtags = ?, rating = ?, timestamp = ? WHERE id = ?');
  const result = stmt.run(hashtags || '', parseInt(rating) || 0, ts, id);

  if (result.changes === 0) {
    return res.status(404).json({ error: 'Photo not found' });
  }

  res.json({ success: true });
});

router.delete('/:id', (req, res) => {
  const { id } = req.params;
  const photo = db.prepare('SELECT filename FROM photos WHERE id = ?').get(id) as { filename: string } | undefined;
  const stmt = db.prepare('DELETE FROM photos WHERE id = ?');
  const result = stmt.run(id);

  db.prepare('INSERT OR IGNORE INTO deleted_photos (id, timestamp) VALUES (?, ?)').run(id, Date.now());

  if (result.changes === 0) {
    return res.status(404).json({ error: 'Photo not found' });
  }

  if (photo) {
    const filePath = path.join(photosDir, photo.filename);
    if (fs.existsSync(filePath)) fs.unlinkSync(filePath);
    const thumbPath = path.join(thumbsDir, photo.filename);
    if (fs.existsSync(thumbPath)) fs.unlinkSync(thumbPath);
    const viewPath = path.join(viewsDir, photo.filename);
    if (fs.existsSync(viewPath)) fs.unlinkSync(viewPath);
  }

  res.json({ success: true });
});

export default router;
