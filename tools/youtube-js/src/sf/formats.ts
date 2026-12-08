// Vendored verbatim from spotifrog src/core/music/formats.ts @ a12c6b2 — do not edit here; re-copy from Spotifrog.
import { NoAudioFormatError } from './types';

export interface RawFormat {
  itag: number;
  mimeType: string;
  bitrate: number;
  url?: string;
  /** Il formato ha signatureCipher/cipher: non ha ancora un url, lo si ottiene decifrandolo dopo la scelta. */
  ciphered?: boolean;
  contentLength?: number;
  hasVideo: boolean;
  hasAudio: boolean;
}

const PREFERRED_ITAG = 140; // AAC mp4 a 128 kbps, riproducibile su iOS

/**
 * Sceglie il formato audio riproducibile su iOS: preferisce itag 140, altrimenti il bitrate massimo tra gli audio mp4.
 * Sono candidati i formati con url oppure cifrati (`ciphered`): la decifratura si fa solo sul formato scelto.
 */
export function pickAudioFormat(formats: RawFormat[]): RawFormat {
  const candidates = formats.filter(
    (f) => f.hasAudio && !f.hasVideo && (!!f.url || !!f.ciphered) && f.mimeType.startsWith('audio/mp4'),
  );
  if (candidates.length === 0) {
    throw new NoAudioFormatError();
  }
  const preferred = candidates.find((f) => f.itag === PREFERRED_ITAG);
  if (preferred) return preferred;
  return candidates.reduce((best, f) => (f.bitrate > best.bitrate ? f : best));
}

const FALLBACK_TTL_MS = 5 * 60 * 60 * 1000;

/** Ricava la scadenza dell'URL dal parametro `expire` (secondi unix); in assenza usa ora + 5 ore. */
export function parseExpiry(url: string, now: Date = new Date()): Date {
  const match = /[?&]expire=(\d+)/.exec(url);
  if (match) {
    return new Date(Number(match[1]) * 1000);
  }
  return new Date(now.getTime() + FALLBACK_TTL_MS);
}
