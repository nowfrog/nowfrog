import { test, expect, describe } from 'vitest';
import {
  aggregateStreamFailure,
  classifyProbeStatus,
  classifyStreamError,
  formatAttempts,
  AttemptTimeoutError,
} from './streamErrors';
import type { StreamAttempt, StreamFailureReason } from './types';

const a = (client: string, reason: StreamFailureReason, status?: number): StreamAttempt => ({
  client,
  reason,
  status,
  message: reason,
});

describe('aggregateStreamFailure', () => {
  test('se tutti i tentativi hanno lo stesso motivo usa quello', () => {
    expect(aggregateStreamFailure([a('VISIONOS', 'timeout'), a('IOS', 'timeout')])).toBe('timeout');
    expect(aggregateStreamFailure([a('VISIONOS', 'network'), a('IOS', 'network')])).toBe('network');
    expect(aggregateStreamFailure([a('VISIONOS', 'blocked', 403), a('IOS', 'blocked', 429)])).toBe('blocked');
  });
  test('almeno un blocked e nessun unplayable → blocked', () => {
    expect(aggregateStreamFailure([a('VISIONOS', 'blocked', 403), a('IOS', 'timeout'), a('YTMUSIC', 'network')])).toBe('blocked');
  });
  test('preferisce unplayable quando il video stesso non è riproducibile', () => {
    expect(aggregateStreamFailure([a('VISIONOS', 'unplayable'), a('IOS', 'blocked', 403), a('YTMUSIC', 'timeout')])).toBe('unplayable');
  });
  test('misto rete/timeout → network', () => {
    expect(aggregateStreamFailure([a('VISIONOS', 'timeout'), a('IOS', 'network')])).toBe('network');
  });
  test('nessun tentativo → network', () => {
    expect(aggregateStreamFailure([])).toBe('network');
  });
});

describe('classifyProbeStatus', () => {
  test('403 e 429 → blocked', () => {
    expect(classifyProbeStatus(403)).toBe('blocked');
    expect(classifyProbeStatus(429)).toBe('blocked');
  });
  test('5xx → network, altri 4xx → unplayable', () => {
    expect(classifyProbeStatus(503)).toBe('network');
    expect(classifyProbeStatus(404)).toBe('unplayable');
    expect(classifyProbeStatus(410)).toBe('unplayable');
  });
});

describe('classifyStreamError', () => {
  test('timeout del tentativo → timeout', () => {
    expect(classifyStreamError(new AttemptTimeoutError(8000))).toEqual({ reason: 'timeout', message: 'timeout dopo 8000 ms' });
  });
  test('AbortError → timeout', () => {
    const e = new Error('The operation was aborted');
    e.name = 'AbortError';
    expect(classifyStreamError(e).reason).toBe('timeout');
  });
  test('fetch fallita (Node e React Native) → network', () => {
    expect(classifyStreamError(new TypeError('fetch failed')).reason).toBe('network');
    expect(classifyStreamError(new TypeError('Network request failed')).reason).toBe('network');
    const withCause = new Error('boom', { cause: { code: 'ENOTFOUND' } });
    expect(classifyStreamError(withCause).reason).toBe('network');
  });
  test('richiesta InnerTube con 403/429 → blocked con status', () => {
    expect(classifyStreamError(new Error('Request to https://x failed with status code 429'))).toEqual({
      reason: 'blocked',
      status: 429,
      message: 'Request to https://x failed with status code 429',
    });
  });
  test('richiesta InnerTube con 5xx → network', () => {
    expect(classifyStreamError(new Error('Request to https://x failed with status code 502')).reason).toBe('network');
  });
  test('altri errori (decifratura, nessun formato) → unplayable', () => {
    expect(classifyStreamError(new Error('No valid URL to decipher')).reason).toBe('unplayable');
    expect(classifyStreamError('stringa').reason).toBe('unplayable');
  });
});

test('formatAttempts scrive il nome del client una sola volta', () => {
  expect(formatAttempts([{ client: 'VISIONOS', reason: 'timeout', message: 'timeout dopo 8000 ms' }, a('IOS', 'blocked', 403)])).toBe(
    'VISIONOS: timeout dopo 8000 ms; IOS: blocked',
  );
});
