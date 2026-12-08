// Vendored verbatim from spotifrog src/core/music/streamErrors.ts @ a12c6b2 — do not edit here; re-copy from Spotifrog.
import type { StreamAttempt, StreamFailureReason } from './types';

/*
 * Classificazione dei fallimenti di getStream. Logica pura: niente rete, niente React Native.
 */

/** Il tentativo con un client ha superato il tempo massimo. */
export class AttemptTimeoutError extends Error {
  constructor(public readonly ms: number) {
    super('timeout dopo ' + ms + ' ms');
    this.name = 'AttemptTimeoutError';
  }
}

/** Fallimento gia' classificato di un tentativo (es. playability non OK, probe 403). */
export class AttemptFailure extends Error {
  constructor(
    public readonly reason: StreamFailureReason,
    message: string,
    public readonly status?: number,
  ) {
    super(message);
    this.name = 'AttemptFailure';
  }
}

/** Status HTTP della probe sull'URL dello stream → motivo. */
export function classifyProbeStatus(status: number): StreamFailureReason {
  if (status === 403 || status === 429) return 'blocked';
  if (status >= 500) return 'network';
  return 'unplayable';
}

const NETWORK_CODES = new Set([
  'ENOTFOUND', 'EAI_AGAIN', 'ECONNREFUSED', 'ECONNRESET', 'ETIMEDOUT', 'ENETUNREACH', 'EHOSTUNREACH',
  'UND_ERR_CONNECT_TIMEOUT', 'UND_ERR_SOCKET',
]);
// Node/undici: "fetch failed"; React Native: "Network request failed"; browser/WebKit: "Failed to fetch" / "Load failed".
const NETWORK_MESSAGE = /fetch failed|network request failed|failed to fetch|load failed|network error|internet connection/i;
// youtubei.js HTTPClient: "Request to <url> failed with status code <n>".
const HTTP_STATUS_MESSAGE = /failed with status code (\d{3})/;

/** Errore lanciato durante un tentativo → motivo (+ status se e' un errore HTTP). */
export function classifyStreamError(e: unknown): { reason: StreamFailureReason; status?: number; message: string } {
  if (e instanceof AttemptFailure) {
    return e.status === undefined ? { reason: e.reason, message: e.message } : { reason: e.reason, status: e.status, message: e.message };
  }
  const message = e instanceof Error ? e.message : String(e);
  if (e instanceof AttemptTimeoutError) return { reason: 'timeout', message };
  if (e instanceof Error && e.name === 'AbortError') return { reason: 'timeout', message };
  const http = HTTP_STATUS_MESSAGE.exec(message);
  if (http) {
    const status = Number(http[1]);
    return { reason: classifyProbeStatus(status), status, message };
  }
  const cause = e instanceof Error ? (e.cause as { code?: unknown } | undefined) : undefined;
  if (NETWORK_MESSAGE.test(message) || (typeof cause?.code === 'string' && NETWORK_CODES.has(cause.code))) {
    return { reason: 'network', message };
  }
  return { reason: 'unplayable', message };
}

/**
 * Motivo complessivo dai tentativi: unplayable se il video stesso non e' riproducibile per almeno un client,
 * poi blocked, poi network (anche misto con timeout), poi timeout. Nessun tentativo → network.
 */
export function aggregateStreamFailure(attempts: StreamAttempt[]): StreamFailureReason {
  const reasons = new Set(attempts.map((x) => x.reason));
  if (reasons.size === 1) return attempts[0].reason;
  if (reasons.has('unplayable')) return 'unplayable';
  if (reasons.has('blocked')) return 'blocked';
  if (reasons.has('timeout') && !reasons.has('network')) return 'timeout';
  return 'network';
}

/** Riassunto leggibile dei tentativi: "VISIONOS: timeout dopo 8000 ms; IOS: HTTP 403". */
export function formatAttempts(attempts: StreamAttempt[]): string {
  return attempts.map((x) => x.client + ': ' + x.message).join('; ');
}
