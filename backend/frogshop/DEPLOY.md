# FrogShop cloud Worker: patch for the nowfrog iOS client

This folder holds a patch for the FrogShop Cloudflare Worker (`inventario-cloud`).
It is not a complete project: you copy it over the real Worker source, which lives
in the FROGSHOP folder on Drive (`<FROGSHOP>/cloud` below). Every change is
**additive and backward compatible**:

- The web page (`src/pagina.html`) is unchanged and keeps working.
- The Surface sync (`POST /sync`) sends and accepts exactly the same columns, with the same rules (see "Surface sync" below).
- Every request the page or the Surface sent before still gets the same answer, except
  the bug fixes listed below (for example, an unknown item id now returns 404
  instead of `{fatto: true}`).

Files:

| File | Goes to |
|---|---|
| `src/index.ts`, `src/dati.ts`, `src/sicurezza.ts`, `src/sincronizza.ts` | `<FROGSHOP>/cloud/src/` (overwrite) |
| `migrations/0004_nowfrog.sql` | `<FROGSHOP>/cloud/migrations/` (new) |
| `test/nowfrog.test.ts` | `<FROGSHOP>/cloud/test/` (new; the old test files are unchanged) |

Do not copy anything else. `pagina.html`, `pwa.ts`, `wrangler.jsonc`, `package*.json`
and the other tests stay as they are.

Tests: the existing suite was 118 passed before the patch. With the patch it is
187 passed (118 old + 69 new), and no old test was changed.

## What changes (A–Q) and what each one fixes

| | Change | Bug or gap it fixes |
|---|---|---|
| A | Migration `0004_nowfrog.sql`: tables `contatore`, `richiesta`, `sessione_revocata`; columns `oggetto.prezzo_finale`, `oggetto.stato_prima` | Storage for B, F, G and N. Adds tables and columns only. No existing row is rewritten. |
| B | `nuovoId` takes ids from `contatore` in one atomic `UPDATE … RETURNING` | `MAX(id)+1` was read-then-write: two concurrent requests (for example, a phone retrying) got the same id, and for photos the second request overwrote the first one's R2 thumbnail. Deleted ids were also reused, so a new item inherited the old item's tombstone and the next sync deleted it. Falls back to the old method if the table is missing. |
| C | `Rifiuto` error class (message + HTTP status). The router returns `{errore}` with the Rifiuto's status. Any other error stays the generic `400 {"errore":"richiesta non riuscita"}`. | User-facing messages ("serve un titolo", "dimmi su quale annuncio…", link errors) were lost behind the generic message, except on `/api/articolo`. That route's own `try/catch` sent out the message of *any* error, including raw D1 errors. That catch is now removed. An unparseable JSON body now says `richiesta non leggibile` (still 400). |
| D | `sposta`, `correggi`, `venduto`, `butta`, `ripristina`, `foto`, `collega` on an unknown item → `404 oggetto non trovato`. `sposta` to an unknown container → `400 recipiente non trovato`. `elimina` on an unknown item is still a silent 200. | These calls used to answer `{fatto:true}` while doing nothing. An offline phone with a stale id believed the change was applied. Moving an item into a non-existent container made it vanish from every list. |
| E | `correggi` accepts `{titolo?, note?}`. A `titolo` that is present must be non-blank. `note` is trimmed (empty → NULL), and `null` clears it. A body with neither → `400 niente da correggere`. | Notes could not be edited from the phone. The old `{titolo}` body works as before. |
| F | `venduto` and `butta` save the previous state in `stato_prima`. `ripristina` restores `COALESCE(stato_prima,'in_vendita')`. `venduto` with an `importo` on an item **without** a listing stores the amount in `oggetto.prezzo_finale`. The `importo` is now validated (finite, 0 to 1,000,000, rounded to cents). | Restore always set `in_vendita`, even for items that were never for sale. The sale amount of an item with no listing was silently dropped. |
| G | `POST /api/articolo` (and `collega`) accept an optional `rif` (string, at most 64 chars). The same `rif` returns the stored response and creates nothing. The response is stored in the same D1 batch as the insert. | On mobile networks the response gets lost more often than the request. Every retry created a duplicate item. Two simultaneous attempts with the same `rif` also end with one item: the second batch hits the primary key and gets the first one's response. |
| H | Photo upload: the body must start with JPEG magic `FF D8 FF` (otherwise `400`). SHA-256 dedupe: a photo already on the same item returns its existing `foto_id`; a photo on another item → `409 questa foto e' gia' su «…»`. The D1 row is written **before** the R2 put, and removed again if the put fails. The id comes from B, and `ordine` is computed inside the INSERT. | Retried uploads duplicated photos. Non-JPEG files were served as `image/jpeg` and saved as `.jpg` on the Surface. The old R2-first order could leave orphan files that no row named. |
| I | `POST /api/annuncio/:id/prezzo` `{prezzo: number \| null}` (0 to 1,000,000, rounded to cents) → updates `prezzo` and `aggiornato_il`. Unknown listing → 404. | The phone had no way to change the asking price. |
| J | `POST /api/oggetto/:id/collega` `{link, rif?}` → creates a listing for an existing item (same parsing and duplicate check as `/api/articolo`: active, `manuale`, EUR, title = the item's title). Returns `{annuncio_id}`. | You could only attach a link when creating an item. |
| K | `GET /api/specchio?da=<ISO>` (session) → `{adesso, completo, righe:{recipiente, oggetto, annuncio, oggetto_annuncio, foto}, cancellazioni}`. The response is complete when `da` is missing or unparseable, or when the Surface synced after `da`. Otherwise it holds the rows changed after `da`, plus tombstones. | The phone's offline mirror. The `foto` rows carry no `hash`/`percorso`, and `oggetto` carries `prezzo_finale`. |
| L | `/sync` writes `stato.ultimo_scambio` whenever it wrote or deleted something. It also writes it if `applica` throws partway, because some chunks may already be applied. | Surface rows keep their Surface timestamps, which are often older than the phone's cursor. Without this, the phone would never see them. |
| M | `cerca` escapes `%`, `_` and `\` and uses `LIKE … ESCAPE '\'` | Searching "100%" or "set_lego" matched unrelated items, and "%" alone returned half the stock. |
| N | `POST /api/esci` revokes the presented token server-side (`sessione_revocata`, expired rows pruned). Revoked tokens are rejected everywhere. `GET /api/sessione` sends a fresh `Set-Cookie` when the token has less than 15 days left. | "Logout" only deleted the browser cookie. A copied token stayed valid for 30 days. Daily users were also logged out every 30 days. If the table is missing, tokens are treated as not revoked, as before. |
| O | `consumaChiaveLink` is one `INSERT … ON CONFLICT DO NOTHING`, checked with `meta.changes === 1` | Read-then-write: two simultaneous openings of the one-time link (for example, a chat preview and the real tap) could both get a session. |
| P | `GET /api/oggetto/:id`: each entry of `annunci` also returns `titolo` and `prezzo_finale` | The app shows the listing title and the amount received. The web page ignores the extra fields. |
| Q | `sincronizza.applica` writes incoming Surface rows with an upsert (`INSERT … ON CONFLICT(<key>) DO UPDATE SET col = excluded.col` for every non-key column in `COLONNE`) instead of `INSERT OR REPLACE`. Last-write-wins, tombstones and the 500-statement batching are unchanged. | `INSERT OR REPLACE` deletes the row and re-inserts it. Whenever the Surface sent a newer version of an item, every column outside `COLONNE` was reset: `prezzo_finale` and `stato_prima` became NULL, so a sale amount without a listing was lost. Synced columns behave exactly as before: one that is missing from the incoming row still goes back to its default, because `excluded.col` is the value the new row would have had. Side effect: the frozen `oggetto.quantita` column (D58) now also keeps its value instead of being reset to 1. Nothing reads it. |

## 1. Back up first

From `<FROGSHOP>/cloud`:

```sh
# the remote database, in full
npx wrangler d1 export inventario --remote --output=backup-inventario-before-0004.sql

# the source that is deployed today (keep it until the new version has run for a while)
cp -r src src-before-0004        # or copy the folder in Explorer
```

Keep both somewhere outside the Worker folder, for example next to the other FROGSHOP backups.

## 2. Copy the files

```text
backend/frogshop/src/index.ts             -> <FROGSHOP>/cloud/src/index.ts
backend/frogshop/src/dati.ts              -> <FROGSHOP>/cloud/src/dati.ts
backend/frogshop/src/sicurezza.ts         -> <FROGSHOP>/cloud/src/sicurezza.ts
backend/frogshop/src/sincronizza.ts       -> <FROGSHOP>/cloud/src/sincronizza.ts
backend/frogshop/migrations/0004_nowfrog.sql -> <FROGSHOP>/cloud/migrations/0004_nowfrog.sql
backend/frogshop/test/nowfrog.test.ts     -> <FROGSHOP>/cloud/test/nowfrog.test.ts
```

The files here use LF line endings, and some of the originals use CRLF. Both work.

## 3. Test, migrate, deploy

From `<FROGSHOP>/cloud`, in this order:

```sh
npx vitest run                                        # expect: Tests 187 passed
npx wrangler d1 migrations apply inventario --remote  # applies only 0004
npx wrangler deploy
```

Apply the migration **before** the deploy. The new code relies on the new columns
(`stato_prima`, `prezzo_finale`) for sell, trash and restore. The old code still
running in the meantime is not affected by the migration.

You can deploy right after migrating. The new `nuovoId` also takes `MAX(id)+1`
into account, so ids created by the old Worker in the minutes between the two
commands are not reused.

## 4. Verify

1. Open the web page and log in. Search, open an item, move it, rename it. Mark one as sold and restore it. Everything should look as before.
2. `GET /api/sessione` (in the browser, while logged in) → `{"dentro":true}`.
3. `GET /api/specchio` → `"completo": true` and every table filled. Try `/api/specchio?da=<the adesso you just got>` → `"completo": false` and (almost) empty `righe`.
4. Let the Surface run one sync, then repeat step 3 with the old `adesso` → `"completo": true` again. This is expected: L forces a full mirror after a sync that changed something.
5. Optional: `npx wrangler d1 execute inventario --remote --command "SELECT * FROM contatore"`. You should see three rows, each value at least 1000000.

## 5. Roll back

Redeploy the old source: put `src-before-0004` back as `src`, then run `npx wrangler deploy`.

The migration is additive, so it can stay. The old code never reads the new tables
or columns. With the old code back, Surface rows are written with
`INSERT OR REPLACE` again, so the first newer version of an item from the Surface
resets that item's `prezzo_finale` and `stato_prima` to NULL. Do **not** delete `migrations/0004_nowfrog.sql` from the folder: wrangler
records it as applied. Restoring the D1 export is only needed if data went wrong,
which this patch is not expected to cause.

## Surface sync: unaffected

- `COLONNE` in `sincronizza.ts` is unchanged. `oggetto.prezzo_finale` and `oggetto.stato_prima` are cloud-only. They are never sent to the Surface, and the Surface never sends them.
- `applica` decides what to write exactly as before (last-write-wins, ties go to the cloud, tombstones, 500-statement batches). Only the way it writes changed: an upsert instead of a replace (Q), which keeps the cloud-only columns. `scambia` also adds the `ultimo_scambio` write (L) after applying.
- **Optional Surface follow-up:** add `oggetto.prezzo_finale` to the Surface schema and to `sincronia.COLONNE` (and then to `COLONNE.oggetto` here). Sale amounts for items without a listing would then reach the Surface's sales diary. Today they stay in the cloud, visible to the phone through `/api/specchio` and `/api/oggetto/:id`.

## Notes for the iOS client

- Send a fresh `rif` (for example, a UUID) per user action on `/api/articolo` and `/api/oggetto/:id/collega`, and reuse it on retries.
- For `/api/specchio`, store `adesso` and send it back as `da` next time. Ideally subtract a couple of minutes: re-reading a row costs nothing, while a write that took its timestamp just before `adesso` but committed just after the read would otherwise be missed. When `completo` is true, replace the local mirror instead of merging into it.
- Photos must be JPEG. A `409` on a photo upload means "this exact image is already on another item".
- Call `GET /api/sessione` at app start: it renews the cookie when needed.
