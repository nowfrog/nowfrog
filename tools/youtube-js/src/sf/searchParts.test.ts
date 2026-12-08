import { test, expect } from 'vitest';
import { combineSearchParts } from './searchParts';

const ok = <T>(value: T[]): PromiseFulfilledResult<T[]> => ({ status: 'fulfilled', value });
const ko = (reason: unknown): PromiseRejectedResult => ({ status: 'rejected', reason });

test('una parte fallita diventa lista vuota, le altre restano', () => {
  const r = combineSearchParts(ok([1]), ko(new Error('x')), ok(['a']), ok([true]));
  expect(r).toEqual({ songs: [1], albums: [], artists: ['a'], playlists: [true] });
});
test('tutte fallite: rilancia il primo errore', () => {
  const first = new Error('primo');
  expect(() =>
    combineSearchParts(ko(first), ko(new Error('b')), ko(new Error('c')), ko(new Error('d'))),
  ).toThrow(first);
});
