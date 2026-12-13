# Photos EN 1 — ledger (2026-12-13)

Branch `photos-en-1`. Owner decision (relayed by the coordinator): "all indexing translated and done in English from
now on". Tags, category names, colours, flags and category groups in the manifest are English; Italian keeps working
as a search language.

## Rulings

1. **Scope of "indexing"**: everything the PC writes into the index and the manifest — tags, colours, flags, categories
   (and their groups, which were already English ids). Not part of the index, so unchanged: places (as geocoded,
   "Taormina, IT"), folder and file names on Drive (`Senza data`, `Ultimo aggiornamento.txt`), the PC console
   messages and launcher (Italian, for Andrea at the PC), albums, titles, captions and people names.
2. **Label = first English term.** `concepts.tsv` keeps `it<TAB>en<TAB>prompt`; `Concept.label` (and Core's
   `PhotoVocabEntry.label`, the Worker's `entryLabel`) is `en[0]` (Italian only for an entry without English).
   `vocab.json` is unchanged in shape (`it`, `en`, `prompt`, `group`): every Italian term is a search synonym that
   asks for the English label, so "spiaggia", "spiagge", "beaches" all find photos labelled "beach".
3. **Vocabulary review** (6,940 → 6,917 concepts): four parallel reviewers (line ranges) proposed `en` columns under
   one brief (natural short English names, lower case except proper nouns/adjectives and acronyms — "Christmas tree",
   "Leaning Tower of Pisa", "TV" —, no crutches like "orange fruit", every existing English term kept, every term
   unique across both languages), validated and applied by one script: ~980 English columns rewritten, mostly casing
   of proper nouns, breeds, brands and acronyms, plus clearer names ("face" for "close-up face", "oranges" for the
   fruit since "orange" is the colour, "sorb apple", "springtime" because "spring" is also the water source).
   **23 lines merged** (the later line's terms join the earlier; its prompt is dropped): singular/plural pairs that
   were two concepts (flower/flowers, tree/trees, flag/flags, towel/towels, microscope(s), unicycle(s), sky
   lantern(s), chanterelle(s), grouper(s), polka dot(s)), synonyms (bike rack/bicycle rack, umbrella/open umbrella,
   jaw harp/Jew's harp, camouflage/camo, tarot, prescription glasses → glasses, birthday party, artwork, mixed fried
   seafood, tray of pastries, dog on the beach, sea view, making tomato sauce). English terms were already unique per
   line before the review, so no two concepts share a label.
4. **Palette and flags in English**: red, orange, yellow, green, turquoise, light blue (azzurro), blue, purple, pink,
   brown, beige, white, gray, black; flags selfie, screenshot, document, receipt, portrait, landscape, night, black
   and white, food, animal, text, short video. The concepts carrying those names are relabelled to match ("orange",
   "black and white"), so rule 4 of photos-index-2 (a tag never repeats a colour or flag name) still holds in English.
   Directives use `flag=landscape` (`_` for spaces). `FLAG_CONCEPTS` lists English terms and matches any term of a
   tagged concept, either language, case and accents ignored.
5. **Parent tags stay Italian-derived** ("bambini in spiaggia" → spiaggia, bambino): English compounds would bring
   unrelated parents ("hot dog" → dog, "sea lion" → lion) and the tags keep being the same concepts as tuned on the
   real library; only their names change.
6. **Receipt words** gain English ones (total, subtotal, cash, vat, receipt, change due); still ≥ 2 needed.
7. **Migration without the image model**: labels are recomputed at every export from stored embeddings, faces, OCR,
   camera and `visual` (rule 7 of photos-index-2); the only Italian data stored for reuse is `visual.colors`, which
   `update_labels` renames in place (`Store.rename_visual_colors`, idempotent) and `pick_colors` also translates on
   read. `labels` is rewritten in English by the same export; categories are rebuilt from it. Nothing is re-embedded
   except the vocabulary prompts (its hash changed).
8. **Search (Core and Worker, same rules)**: the term table labels every vocabulary key with the entry's English
   label; colour forms and flag words are keyed by English names with Italian forms (rosso/rossa/rossi/rosse → red,
   schermate → screenshot, bianco e nero → black and white, video brevi → short video) and English plurals (reds,
   screenshots) through the shared plural variants. A manifest from before the switch still works: labels photos carry
   are terms of their own, and flag groups know the Italian names. Shared fixture: photos carry English labels; every
   Italian case has an English twin with the same result.
9. **Worker**: `photos_search` `category` maps an Italian (or plural, or colour-form) name to the English label
   through the same term table ("Spiaggia" → beach, "rossa" → red); `photos_categories` and the tool descriptions use
   English examples; the fallback category groups use the entry label.
10. **App**: no Italian-specific display code was left (group titles were English already; `PhotoCategory.display`
    only capitalises the first letter). The colour swatches list English names first and keep the Italian ones for an
    older manifest. Stored app data: recent searches are free text and keep working (Italian synonyms); "Pinned" is
    fixed collections (Favorites, Recently Added, Videos, No Date), not categories; category routes are in memory — so
    nothing to migrate.
11. **Tests**: Python 264 (tools/photos), NowfrogCore Photo* 86 on Windows, Worker 330 + `tsc --noEmit`.
12. **Rehearsal pitfall**: a script run from another folder with the venv's python imports the editable install
    (`C:\Users\nowfrog\dev\nowfrog-photos`), not the worktree; set `PYTHONPATH` to the worktree's `tools/photos` (or
    fast-forward the install first). A rehearsal on a copy of index.db with the new code was stopped by Claude Code
    (system low on memory) before it finished; one with the old code confirmed the library has 1,386 items.
13. **Worker** deployed from this branch (after merging origin/main with photos-ui-4): version
    bf3b8382-e0c9-4dc1-8a49-04c0156b065d; previous 06c20557-7159-4ab7-8e80-8283cb2519fd (rollback:
    `npx wrangler rollback 06c20557-7159-4ab7-8e80-8283cb2519fd`). iOS CI green on afff47f (run 49113567449).
14. **Real run** (main afff47f, `C:\Users\nowfrog\dev\nowfrog-photos` fast-forwarded at 14:20): `nfphotos vocab`
    re-embedded 6,917 prompts (~4.5 min on CPU) and published vocab `328f3ec8…`; `nfphotos process` filed nothing
    new and relabelled the library: 1,410 items (147 videos), 1,386 with tags (8,065 tag occurrences, 1,658 distinct),
    1,394 with colours, 848 with flags, 994 categories (things 254, places 190, nature 110, activities 108, types 107,
    events 106, food 86, colors 18, animals 15); no Italian tag/colour/flag left in the manifest, `visual` or `labels`.
    Top categories: brown 591, gray 495, light blue 435, text 399, blue 324, beige 264, selfie 201, team 186, group
    selfie 157, landscape 150. The receipt flag is on the same 3 photos as "scontrino" before (English receipt words
    added no hit). Spot-checked thumbnails (beach, sunset, food, night, red, black and white) fit their labels.
15. **The owner's 24 new files** were filed at 14:12–14:13 by a run made before the fast-forward, i.e. with the old
    (Italian) code — not this branch's run: 23 processed, 19 HEIC converted, 1 without a date, 1 Live video removed,
    0 errors (`Ultimo aggiornamento.txt`). Their index data is language-neutral except the Italian colours and labels
    that run stored; the 14:25 export renamed and relabelled them in English with the rest, so nothing is lost.
