// Vendored verbatim from spotifrog src/core/music/searchParts.ts @ a12c6b2 — do not edit here; re-copy from Spotifrog.
type Part<T> = PromiseSettledResult<T[]>;

/**
 * Unisce le quattro ricerche filtrate. Una parte fallita diventa lista vuota (le altre restano utilizzabili);
 * se falliscono tutte si rilancia il primo errore, cosi' la UI distingue "offline" da "nessun risultato".
 */
export function combineSearchParts<S, A, R, P>(
  songs: Part<S>,
  albums: Part<A>,
  artists: Part<R>,
  playlists: Part<P>,
): { songs: S[]; albums: A[]; artists: R[]; playlists: P[] } {
  const parts = [songs, albums, artists, playlists];
  if (parts.every((p) => p.status === 'rejected')) {
    throw (parts[0] as PromiseRejectedResult).reason;
  }
  return {
    songs: songs.status === 'fulfilled' ? songs.value : [],
    albums: albums.status === 'fulfilled' ? albums.value : [],
    artists: artists.status === 'fulfilled' ? artists.value : [],
    playlists: playlists.status === 'fulfilled' ? playlists.value : [],
  };
}

