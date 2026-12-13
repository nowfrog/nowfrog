# Photos index 2 — ledger (2026-12-13)

Branch `photos-index-2`. Goal: a much richer search vocabulary, per-photo labels (tags, colours, flags) computed on
the PC, categories in the manifest, label-aware AND search on the phone and in the Worker.

## Rulings

1. **Vocabulary format.** `concepts.tsv` keeps `it<TAB>en<TAB>prompt`; a `#! group=<g>` line sets the group of the
   lines after it (things, places, colors, types, events, activities, food, animals, nature) and may add
   `flag=<flag>` when those concepts imply a photo flag (`#! group=nature flag=paesaggio`). The first Italian term is
   the label shown in the app; plurals and synonyms are extra terms of the same line. `vocab.json` entries gain
   `group` (old readers ignore it). A term belongs to one line only, across both languages (stronger than before:
   the search maps a term to exactly one concept).
2. **People** concepts (bambino, famiglia, sposa…) are in group `things` (the contract has no people group); photo
   types (selfie, ritratto, foto di gruppo) are `types`.
3. **Tag calibration** (`labels.py`). Margin M = cos(photo, prompt) − soft maximum over 10 generic background prompts
   ("a photo", "an image", …), so a tag must beat "a photo of something". Per concept, z = (M − absent level) / spread,
   where the absent level is the 20th percentile of the concept's margins over the library and the spread comes from
   the 5th–20th percentile gap (both shrunk towards the global values for small libraries). A tag needs M ≥ floor,
   z ≥ z_min, and either M within `window` of the photo's best concept or z ≥ z_strong. At most 15 per photo; score
   = 1 − 0.5·exp(−(z − z_min)/z_scale), 0.5 at the threshold. Thresholds tuned on the real library (see Real run).
4. **Tags never repeat colour or flag names**: a concept whose label is a palette colour or a flag (rosso, selfie,
   paesaggio…) feeds the flag/colour, not `tags`, so every category name means one thing.
5. **Colours from pixels**: k-means (k = 8, Lab, deterministic k-means++) on the 400 px thumbnail from the local
   export packs (no Drive read), centroids named with a fixed Italian palette (rosso, arancione, giallo, verde,
   turchese, azzurro, blu, viola, rosa, marrone, beige; low chroma → bianco / grigio / nero by lightness), shades of
   one name merged, max 3 with share ≥ 12 %. Stored per photo in `visual` (computed once).
6. **Flags**: selfie = front-camera lens or selfie concept; screenshot = PNG (or screenshot concept) with no camera;
   documento / scontrino / ritratto / notte = their concepts (named in `labels.FLAG_CONCEPTS` or flagged sections),
   scontrino also from OCR receipt words (≥ 2 of totale, contanti, iva, resto, …), ritratto also from 1–2 faces with
   the largest ≥ 4 % of the frame, notte also from a dark thumbnail (mean L < 0.18) taken 20:00–05:59; paesaggio =
   a landscape concept and no face ≥ 1 % of the frame; bianco e nero = < 2 % of pixels with chroma > 10; cibo /
   animale = any food / animal tag; testo = OCR with ≥ 10 letters/digits and ≥ 2 words; video breve = video ≤ 15 s
   (length read once with ffmpeg). Category groups of flags: cibo → food, animale → animals, paesaggio and notte →
   nature, the rest → types.
7. **Storage**: index.db tables `visual` (pixels, length), `labels` (rewritten at every export: tags depend on the
   whole library's statistics and on the vocabulary) and `textvecs` (background prompt vectors, embedded once).
   Backfill is automatic: every export labels every photo; nothing is re-embedded.
8. **Categories**: every tag/colour/flag on ≥ 2 photos; cover = best tag score / largest colour share / newest photo
   for flags; sorted by n desc, then name.
9. **Search v2** (Core and Worker, shared vectors in `worker/test/fixtures/photo-search.json`): spans match vocabulary
   terms, labels carried by photos, colour forms (rossa/rossi/rosse → rosso, English names) and flag words
   ("schermate", "video brevi", "bianco e nero" as one phrase). **Every term must hold (AND)** — label, text
   (title/caption/OCR/albums) or the term's own vector dot ≥ 0.20; score = exact hits + similarity to the mean vector,
   so exact label/text hits rank first. Old behaviour "barca e mare" = averaged vector (any of both) is replaced by
   AND. Plural rules gain `-ge → -gia` and `-ce → -cia` (spiagge, arance).
10. **Worker**: `photos_search` results carry `tags` (top 10 names), `colors`, `flags`; new `category` filter;
    new read tool `photos_categories` (group filter, `min`, falls back to counting labels on an older manifest).
11. **Owner decision (relayed by the coordinator): fixed library folder name `Photos Archive`.** His PC mirror tool
    copies Drive to D:\ by relative path, so the dated rename at the end of every run would recopy the whole
    archive. The rename is removed; each real run that changed something (filed, no-date, duplicates, Live videos)
    overwrites `Ultimo aggiornamento.txt` in the root with the date (DD-MM-YYYY) and the run's counts. Root
    discovery stays marker-first; the name fallback accepts `Photos Archive` and the old `Photos Archive (DD-MM-YY)`.
12. **Vocabulary**: 6,940 concepts written in four parallel chunks (animals/nature, food, objects/clothing/vehicles,
    places/types/events/activities/colours/people) and merged with a cross-file dedupe: a term already taken by an
    earlier line is dropped from the later one (its label moves to its next Italian term; a line left without
    terms or with a duplicate prompt is dropped). "rosa" is the colour (the flower is "rose"), "bianco e nero" is the
    photo type. Sea/coast, lakes/rivers and landscape sections carry `flag=paesaggio`.
13. **Tuned tag thresholds on the real library** (519 items, mostly people and beach photos): floor 0.01, z_min 3,
    window 0.03 with a near-top margin of at least 0.035, z_strong 8. The first defaults (z_min 4, window 0.04, no
    near-top floor) tagged emotions and scenes everywhere ("rilassato", "guardare il mare" on 15 % of the library);
    stricter values left group photos with no tags at all because group concepts are common in this library and
    their per-concept z never gets high.
14. **Parent tags**: a tag also brings the concepts whose Italian term is a run of whole words of its label
    ("bambini in spiaggia" -> spiaggia, bambino; "silhouette al tramonto" -> tramonto) when that concept's own
    z ≥ 2, with the child's score. Without it "spiaggia" was almost never a tag: specific beach concepts always won.
    Known limit: CLIP reads group photos of young people indoors as event scenes ("escape room", "coworking",
    "festa di laurea"); those tags score low (0.5–0.65) and rank after exact matches of stronger tags.
15. Flags from concepts match any Italian term of a tagged concept (not only its label).
16. **Quiet launcher** (coordinator request): RapidOCR's logger is set to ERROR (before and after its constructor,
    which resets the level), so the console shows only the Italian progress lines and the summary. The summary of a
    run that exported adds "Etichette calcolate: N" (photos with tags) and "Colori: N" (photos with colours).
17. **App single source**: after photos-ui-2 landed, `PhotoManifestExtras` reads the labels NowfrogCore decodes;
    the app's own `PhotoCategory` is gone (Core's, with display helpers as an app extension). Core's `PhotoTag`
    decodes leniently like the app's decoder did (bare string, missing score, bad elements dropped), best first.
18. Worker deployed from this branch: version 1898c019-3252-459a-9aa0-d26ec0e3ab47; previous
    5b0e1878-3ab5-4756-b5eb-721796d457f1 (rollback: `npx wrangler rollback 5b0e1878-3ab5-4756-b5eb-721796d457f1`).
19. **Neutral colours after the real run**: grigio was on 450 of 534 photos and nero on 317 (overcast skies,
    stone, dark clothes), so bianco/grigio/nero are named only with a share ≥ 40 % (chromatic colours stay at 12 %).
    The thresholds are applied when labelling (`pick_colors`), also to colours stored by earlier runs, so changing
    them needs no new pass over the thumbnails. OpenCV's "[ WARN ] setPreferableTarget" lines are silenced too.
20. Backup of the state to `.nowfrog/`, restore and the guided installer were started here and then handed to the
    photos-setup-1 branch by the coordinator; none of it was committed on this branch.
