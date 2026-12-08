// Renders the nowfrog app icons (the "n" with frog eyes) from one template: SVG sources in design/icons, 1024 px
// PNGs into the asset catalog (one .appiconset per icon, AppIcon = Night) and small previews for Settings.
// Run: cd tools/icons && npm ci && node build.mjs
import { Resvg } from '@resvg/resvg-js';
import { mkdirSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

const root = new URL('../../', import.meta.url).pathname.replace(/^\/([A-Za-z]:)/, '$1');
const assets = join(root, 'App/Resources/Assets.xcassets');

const icons = [
  { id: 'night', set: 'AppIcon', bg: ['#312e81', '#0e5c63', '#065f46'], glow: '#5eead4', n: ['#d1fae5', '#34d399'], eye: ['#ffffff', '#d1fae5'], pupil: '#1e1b4b', shadow: '#022c22' },
  { id: 'green', set: 'AppIcon-Green', bg: ['#4ade80', '#16a34a', '#047857'], glow: '#ffffff', n: ['#ffffff', '#ecfdf5'], eye: ['#ffffff', '#f0fdf4'], pupil: '#052e16', shadow: '#064e3b' },
  { id: 'black', set: 'AppIcon-Black', bg: ['#1c1c1e', '#0b0b0c', '#000000'], glow: '#22d3ee', n: ['#6ee7b7', '#22d3ee'], eye: ['#6ee7b7', '#22d3ee'], pupil: '#000000', shadow: '#0e7490' },
  { id: 'red', set: 'AppIcon-Red', bg: ['#f87171', '#dc2626', '#991b1b'], glow: '#fde68a', n: ['#fef08a', '#facc15'], eye: ['#fffbeb', '#fef3c7'], pupil: '#7f1d1d', shadow: '#450a0a' },
  { id: 'yellow', set: 'AppIcon-Yellow', bg: ['#fef08a', '#fde047', '#f59e0b'], glow: '#ffffff', n: ['#22c55e', '#15803d'], eye: ['#ffffff', '#f0fdf4'], pupil: '#052e16', shadow: '#92400e' },
];

const svg = (c) => `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <defs>
    <linearGradient id="bg" x1="0.1" y1="0" x2="0.9" y2="1"><stop offset="0" stop-color="${c.bg[0]}"/><stop offset="0.55" stop-color="${c.bg[1]}"/><stop offset="1" stop-color="${c.bg[2]}"/></linearGradient>
    <radialGradient id="glow" cx="0.5" cy="0.4" r="0.6"><stop offset="0" stop-color="${c.glow}" stop-opacity="0.35"/><stop offset="1" stop-color="${c.glow}" stop-opacity="0"/></radialGradient>
    <linearGradient id="n" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="${c.n[0]}"/><stop offset="1" stop-color="${c.n[1]}"/></linearGradient>
    <radialGradient id="eye" cx="0.4" cy="0.35" r="0.7"><stop offset="0" stop-color="${c.eye[0]}"/><stop offset="1" stop-color="${c.eye[1]}"/></radialGradient>
    <filter id="sh" x="-20%" y="-20%" width="140%" height="140%"><feDropShadow dx="0" dy="18" stdDeviation="22" flood-color="${c.shadow}" flood-opacity="0.45"/></filter>
  </defs>
  <rect width="1024" height="1024" fill="url(#bg)"/>
  <rect width="1024" height="1024" fill="url(#glow)"/>
  <!-- subject bounds 228…888 vertically: moved up 46 so it sits in the optical centre -->
  <g transform="translate(0 -46)">
    <g filter="url(#sh)">
      <path d="M318 806 V560 Q318 392 512 392 Q706 392 706 560 V806" stroke="url(#n)" stroke-width="164" fill="none" stroke-linecap="round"/>
      <circle cx="372" cy="332" r="104" fill="url(#eye)"/>
      <circle cx="652" cy="332" r="104" fill="url(#eye)"/>
    </g>
    <circle cx="384" cy="342" r="46" fill="${c.pupil}"/>
    <circle cx="664" cy="342" r="46" fill="${c.pupil}"/>
    <circle cx="400" cy="324" r="14" fill="#ffffff"/>
    <circle cx="680" cy="324" r="14" fill="#ffffff"/>
    <path d="M348 260 Q372 244 398 252" stroke="#ffffff" stroke-opacity="0.7" stroke-width="12" fill="none" stroke-linecap="round"/>
    <path d="M628 260 Q652 244 678 252" stroke="#ffffff" stroke-opacity="0.7" stroke-width="12" fill="none" stroke-linecap="round"/>
  </g>
</svg>
`;

const png = (source, size) => new Resvg(source, { fitTo: { mode: 'width', value: size } }).render().asPng();
const json = (o) => JSON.stringify(o, null, 2) + '\n';

for (const c of icons) {
  const source = svg(c);
  writeFileSync(join(root, 'design/icons', `${c.id}.svg`), source);
  const set = join(assets, `${c.set}.appiconset`);
  mkdirSync(set, { recursive: true });
  writeFileSync(join(set, 'icon.png'), png(source, 1024));
  writeFileSync(join(set, 'Contents.json'), json({
    images: [{ filename: 'icon.png', idiom: 'universal', platform: 'ios', size: '1024x1024' }],
    info: { author: 'xcode', version: 1 },
  }));
  const preview = join(assets, `IconPreview-${c.id}.imageset`);
  mkdirSync(preview, { recursive: true });
  writeFileSync(join(preview, 'preview.png'), png(source, 240));
  writeFileSync(join(preview, 'Contents.json'), json({
    images: [{ filename: 'preview.png', idiom: 'universal' }],
    info: { author: 'xcode', version: 1 },
  }));
}
console.log(`rendered ${icons.length} icons`);
