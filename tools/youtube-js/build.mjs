// Bundles src/entry.ts (Spotifrog's YouTubeMusicSource + polyfills) into one IIFE for JavaScriptCore.
import { build } from 'esbuild';
import { mkdirSync } from 'node:fs';

const outfile = process.argv[2] ?? '../../App/Music/YouTubeJS/youtube.bundle.js';
mkdirSync(new URL('../../App/Music/YouTubeJS/', import.meta.url), { recursive: true });
await build({
  entryPoints: ['src/entry.ts'],
  outfile,
  bundle: true,
  format: 'iife',
  platform: 'neutral',
  conditions: ['react-native'],
  mainFields: ['react-native', 'module', 'main'],
  target: 'safari17',
  minify: true,
  legalComments: 'none',
  define: { 'process.env.NODE_ENV': '"production"' },
  logLevel: 'warning',
});
console.log(`built ${outfile}`);
