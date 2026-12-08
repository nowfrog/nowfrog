import { test, expect } from 'vitest';
import { pickAudioFormat, parseExpiry, type RawFormat } from './formats';
import { NoAudioFormatError } from './types';

const f = (o: Partial<RawFormat>): RawFormat => ({ itag: 0, mimeType: '', bitrate: 0, hasVideo: false, hasAudio: true, url: 'https://x/?expire=1800000000', ...o });

test('preferisce itag 140 (AAC mp4) anche se esiste un formato con bitrate più alto', () => {
  const r = pickAudioFormat([f({ itag: 251, mimeType: 'audio/webm; codecs="opus"', bitrate: 160000 }), f({ itag: 140, mimeType: 'audio/mp4; codecs="mp4a.40.2"', bitrate: 130000 })]);
  expect(r.itag).toBe(140);
});
test('senza itag 140 sceglie l\'audio mp4 con bitrate più alto', () => {
  const r = pickAudioFormat([f({ itag: 139, mimeType: 'audio/mp4; codecs="mp4a.40.5"', bitrate: 48000 }), f({ itag: 141, mimeType: 'audio/mp4; codecs="mp4a.40.2"', bitrate: 256000 })]);
  expect(r.itag).toBe(141);
});
test('itag 140 (130 kbps) vince su itag 141 (256 kbps, audio/mp4)', () => {
  const r = pickAudioFormat([f({ itag: 141, mimeType: 'audio/mp4; codecs="mp4a.40.2"', bitrate: 256000 }), f({ itag: 140, mimeType: 'audio/mp4; codecs="mp4a.40.2"', bitrate: 130000 })]);
  expect(r.itag).toBe(140);
});
test('accetta un formato cifrato senza url (si decifra dopo la scelta)', () => {
  const r = pickAudioFormat([f({ itag: 140, mimeType: 'audio/mp4; codecs="mp4a.40.2"', bitrate: 130000, url: undefined, ciphered: true })]);
  expect(r.itag).toBe(140);
});
test('ignora i formati con video e quelli webm', () => {
  expect(() => pickAudioFormat([f({ itag: 18, mimeType: 'video/mp4', hasVideo: true }), f({ itag: 251, mimeType: 'audio/webm; codecs="opus"' })])).toThrow(NoAudioFormatError);
});
test('ignora i formati senza url', () => {
  expect(() => pickAudioFormat([f({ itag: 140, mimeType: 'audio/mp4', url: undefined })])).toThrow(NoAudioFormatError);
});
test('parseExpiry legge il parametro expire (secondi unix)', () => {
  expect(parseExpiry('https://rr1.googlevideo.com/videoplayback?expire=1800000000&x=1').toISOString()).toBe(new Date(1800000000 * 1000).toISOString());
});
test('parseExpiry senza expire: ora + 5 ore', () => {
  const now = new Date('2026-11-15T10:00:00Z');
  expect(parseExpiry('https://x/', now).toISOString()).toBe('2026-11-15T15:00:00.000Z');
});
