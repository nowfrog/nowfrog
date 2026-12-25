# Atlas — design

Status: concept approved by Andrea (2026-12-25); visuals updated the same day (3D globe, green "pian piano" default,
calm blue sea, Flags as a second style).

## Intent

A map of the places Andrea has been, like the "visited countries / scratch map" apps, down to the smallest
administrative unit that is freely available: comuni in Italy, the deepest openly licensed level elsewhere. A place
is visited when, and only when, one of his photos was taken there. New photos land on the map by themselves.

## Decided (Andrea)

- **Visit = a photo with a position** (EXIF GPS, QuickTime location, or a place set in the app's photo editor).
  Nothing else: no Maps searches, reservations or saved lists.
- **Private, like Photos.** A section "Atlas" (UI in English) inside the app. Never in Today, widgets, Spotlight, Siri,
  Shortcuts or global search. No photo or coordinate goes to Google, Apple geocoders or any third party. Full photos
  never go to the Worker/R2.
- **Automatic for new photos** (his question "if I add new photos with GPS, how are new comuni computed?"): the PC
  script assigns them in the same run that makes their thumbnails; nothing to do by hand.
- **Look:** a 3D globe with every country border. Unexplored land plain grey with thin borders; each visited unit
  green, a light green that deepens "pian piano" with the days of photos there; seen from far, a country reads greener
  the more of it has been explored. The sea a calm, easy blue (deep navy in dark mode, never black). A second style,
  **Flags**, fills each visited unit with its piece of the country's flag (the flag spans the whole country, so the
  part showing is the part explored); it is a toggle inside Atlas, not the default.

## Approaches considered

- **A. Geocode on the phone** (CLGeocoder / MapKit). Rejected: sends coordinates to Apple, gives towns rather than
  official units, and has no unit shapes to fill.
- **B. Point-in-polygon on the PC, in nfphotos (chosen).** The pipeline already reads every photo's position and
  publishes the manifest; adding the assignment there makes it incremental for free, keeps the phone light and keeps
  everything offline once the boundaries are downloaded.
- **C. Ship all boundaries to the phone and assign there.** Rejected: tens of MB of shapes for a phone that only needs
  the visited ones, and the same work every launch.
- **Globe:** MapKit's 3D globe cannot fill shapes with images (Flags) or restyle land/sea freely, so the home view is a
  SceneKit sphere with a texture we render ourselves (equirectangular 4096×2048, cached). The country view is MapKit
  (`MKMapView`) with one custom overlay renderer that draws both styles.

## Data sources and licences

Only open licences; the data is downloaded and processed on the PC, never committed (only the scripts are), and the
derived files live in the private R2 bucket behind the app token. **GADM is never used** (its licence forbids
redistribution).

| Use | Source | Licence |
| --- | --- | --- |
| Italy: regioni, province / città metropolitane, comuni | ISTAT, *Confini delle unità amministrative a fini statistici* al 1/1/2026, generalised (UTM 32N, reprojected on the PC) | CC BY 4.0 |
| Other countries: ADM1 + deepest level | geoBoundaries gbOpen (per-country licence field checked; non-open levels skipped) | per country, see table |
| Countries: detection, world layer, fallback | Natural Earth admin-0 countries 1:10m | Public domain |
| Flags (Flags style) | lipis/flag-icons, 4×3 SVG rendered to PNG on the PC (resvg) | MIT |

Accepted licences (`boundaries.open_licence`): public domain, CC0, CC BY (incl. BY-SA), ODbL / ODC-By, Open Government
Licence, Datenlizenz Deutschland, Licence Ouverte. Rejected: NC, ND, "Other", unknown. Share-alike data (OSM-derived
ODbL, CC BY-SA) is fine because the derived shapes are never published; if they ever were, they would keep that licence.
Attribution: `docs/atlas/CREDITS.md`, and in the app under Atlas › Sources (built from each country's `sources`).

### Unit level per country (examples; any country is fetched, with its own licence, the first time a photo is there)

| Country | Smallest unit (level) | Units | Regions (ADM1) | Source, year | Licence |
| --- | --- | --- | --- | --- | --- |
| Italy | comuni (ISTAT) | 7,896 | 20 regioni | ISTAT 2026 | CC BY 4.0 |
| United States | counties (ADM2) | 3,233 | states | US Census TIGER 2018 | Public domain |
| France | communes (ADM5) | 35,010 | régions | geoBoundaries (OSM / data.gouv) 2020 | ODC-By 1.0 |
| Czechia | obce (ADM4) | 13,090 | kraje | OSM / Wambacher 2017 | CC BY-SA 2.0 |
| Netherlands | gemeenten (ADM2) | 344 | provinces | National Georegister 2022 | CC0 |
| Germany | Kreise (ADM3) | 428 | Länder | BKG 2021 | DL-DE-BY 2.0 |
| Portugal | freguesias (ADM3) | 2,905 | districts | DG Território 2021 | CC0 |
| Spain | municipios (ADM3) | 8,205 | comunidades | IGN 2018 | CC BY 4.0 |
| Poland | gminy (ADM3) | 2,480 | voivodeships | OSM / Wambacher 2017 | CC BY-SA 2.0 |
| China | counties (ADM3) | 2,867 | provinces | OSM 2017 | ODbL 1.0 |
| United Kingdom | districts (ADM3) | 216 | nations | ONS 2020 | OGL v3 |
| Belgium | communes (ADM4) | 589 | regions | Statbel 2018 | CC BY 4.0 |
| Greece | municipalities (ADM3) | 326 | regions | Wikimedia 2010 | CC0 |
| Ireland | electoral divisions (ADM4) | 166 | provinces | Tailte Éireann 2019 | CC BY 4.0 |
| Hungary | districts (ADM3) | 3,357 | counties | OSM / Wambacher 2017 | ODbL 1.0 |
| Vatican City | the country itself | 1 | — | Natural Earth | Public domain |

Counts are geoBoundaries' `admUnitCount` (ISTAT for Italy); the app shows the real totals from the built packs.

## Pipeline (PC, `tools/photos/nfphotos/`)

- `boundaries.py` — download and build. `Boundaries(dir)` keeps `raw/` (downloads, each source in its own folder) and
  `built/` (`world.json.gz`, `countries/<ISO3>.json.gz`, `flags/<iso2>.png`, `builds.json`). A country is built the first
  time a photo falls in it: ISTAT for Italy, otherwise geoBoundaries' deepest open level plus ADM1 (each unit's region
  by containment of its representative point); no open level → the country is its own single unit. Only country codes
  leave the PC (the download URLs), never a coordinate. `config.toml` `atlas_dir` moves the folder (default
  `%LOCALAPPDATA%\nowfrog-photos\atlas`; `raw/` can be deleted once `built/` exists).
- `atlas.py` — assignment and export.
  - `Gazetteer.locate(lat, lon)`: Natural Earth countries within `COAST` (0.02°, ~2 km) of the point, nearest first;
    the first country whose units contain the point wins (STRtree, `intersects`). Otherwise the nearest unit within
    `COAST` (beach, harbour, boat by the shore). Otherwise the country alone (its units could not be fetched), or
    nothing (open sea).
  - `index.db` table `atlas(id, lat, lon, build, country, region, province, unit)`. A photo is (re)assigned when it has
    no row, its position changed (an edit), or its country's boundaries were rebuilt (`builds.json`). So:
  - **New photos**: `process` gains a phase "Placing photos on the map" right after the export of thumbnails and
    manifest; the files go up with the rest of the run's upload. When nothing was assigned and no date or boundary
    changed (a signature of the assigned rows), the export is reused as is: an ordinary run costs ~1 s for Atlas. **Backfill**: the first run assigns the whole index;
    `python -m nfphotos atlas [--no-upload]` does it on its own without touching the library.
  - Failure never blocks the photos: it is listed among the run's errors and retried next run.
- Upload: the existing `wrangler r2 object put` step, ordered packs → embeddings → vocab → flags → shapes →
  atlas.json → manifest; Atlas files are remembered in `uploaded.txt` as `atlas:<path>:<sha>` (atlas.json hashed without
  its `generated` time) so unchanged files are not sent again.

## File formats (R2 `photos/v1/atlas/`, Worker routes `/photos/atlas`, `/photos/atlas/shapes`, `/photos/atlas/flags/<iso2>.png`)

- `atlas.json`: `{"version":1,"generated","countries":[{"id","iso2","name","unitLabel","regionLabel","totalUnits",
  "totalRegions","flagBox":[w,s,e,n],"sources"}],"regions":[{"id","name","c"}],"provinces":[{"id","name","c","r"}],
  "units":[{"id","name","c","r","p"?,"photos":[ids newest first],"days":["YYYY-MM-DD"]}]}`. Only visited units,
  regions and provinces. First/last visit, years, day counts and photo counts are derived in Core. ~110 KB with 4,000
  photos (photo ids are most of it).
- `shapes.json`: `{"version":1,"q":4,"world":[shape],"regions":[shape],"units":[shape]}`, shape `{"id","b":[w,s,e,n],
  "r":[ring]}`; rings are Google encoded polylines (lat, lon; 1e-4°), unclosed, even-odd. World = every country
  simplified at 0.02°; regions = every ADM1 of a visited country at 0.004°; units = the visited ones at 0.0008° (~90 m).
  A few MB uncompressed (the Worker/R2 path does not gzip; acceptable on first load, then ETag/304).
- `flags/<iso2>.png`: 640×480, only for visited countries.
- Ids: `ITA`, `ITA.R.19`, `ITA.P.283`, `ITA.U.083097` (ISTAT PRO_COM_T); elsewhere geoBoundaries shapeISO/shapeID. Ids may
  change when boundaries are rebuilt; the app keeps no state per id, so nothing breaks.

## Performance

First run on an index of a few thousand positions: tens of minutes, mostly downloading each country's boundaries
(~15 MB raw, ~2–5 MB built per country). A run with nothing new: about a second for Atlas. Typical sizes for a few
thousand photos: atlas.json ~100 KB, shapes.json ~1 MB, flags ~10 KB each.

## App

- **Section** `AppSection.atlas` in the Library group ("Atlas", "Places from your photos"), private like Photos:
  in `TodayPrivacy.excluded` (which also keeps it out of widgets, Siri, Shortcuts, Spotlight) and
  `SearchIndex.neverIndexed`. Caches under `Caches/nowfrog-atlas/` (not backed up; rebuilt from R2). The style choice
  is an `@AppStorage` preference.
- **Globe (home).** SceneKit `SCNView` with its own UV sphere (lon 0 faces +Z, u = (lon+180)/360, v = (90-lat)/180, so a
  tap's texture coordinate gives lon/lat directly), `allowsCameraControl` for rotation with inertia and pinch zoom,
  a thin additive rim shell for the atmosphere, transparent background over the system background.
  - Texture (`AtlasTextureRenderer`, CoreGraphics, off the main thread, 4096×2048, cached as PNG by `AtlasPaint.cacheKey`):
    1. sea: deep tone, then the land drawn once with a wide soft shadow in the shallow tone (a cheap coastal gradient);
    2. land: every country in grey (`countryFill`: greener with the share explored, Green style only);
    3. units: visited ones in green by `AtlasShade.level` (log of photo days, 1 day light → 20+ days deep), or, Flags
       style, clipped to the union of the country's visited units with the flag drawn over the country's `flagBox`;
    4. borders: every country in a thin border tone.
    Same pipeline for both styles; only step 3 differs.
  - Glass panel over the globe: "N countries · N regions · N places", the top country's "312 / 7,896 comuni", first visit.
    Year menu (All years / each year) and Style menu (Green / Flags) in the toolbar; a list button.
  - Tap a country: the camera flies to it, then the country view opens.
- **Country view.** `MKMapView` (muted standard map) with one overlay over the country whose renderer draws region
  borders and the visited units in the current style (flags clipped like the globe). Level of detail: only rings whose
  box meets the tile and is at least ~1.5 px are drawn, so thousands of units stay smooth. Tap a unit → its photos.
  Header: "12 / 7,896 comuni · 5 / 20 regioni", first and last visit.
- **Unit photos.** Grid of `PhotoThumb` from the Photos cache (no new downloads), filtered by the year, tapping opens
  the Photos viewer. **List fallback**: countries → visited units sorted by days, each with first visit and photo count.
- **Light/dark**: two textures (the palette has both); the system appearance picks one.

## Privacy

- Positions are read from photos already indexed on the PC; the assignment is offline; only ISO country codes are in
  download URLs (geoBoundaries API, flag-icons on GitHub).
- R2 gets: unit ids/names, photo ids (already in the manifest), visit days, simplified public boundary shapes, flags.
  No pixels beyond the existing thumbnails, no new coordinates (the manifest already carries `gps`).
- The phone never calls a geocoder for Atlas; MapKit tiles in the country view are the only map traffic (the same
  as the existing Photos place map).

## Testing

- Python (`tools/photos/tests/test_atlas.py`): licence filter, UTM→WGS84, polyline (Google's example), antimeridian
  flag box, locate (inside / beach / sea / country without units), incremental assignment (new, moved, rebuilt
  boundaries, removed position), export contents and upload ledger, a new photo placed in the same `process` run,
  the `atlas` backfill command.
- Core (`AtlasTests`): decoding, counts and headline, year filter, green ramp, paint (both styles, cache key),
  palette, polyline, even-odd hit test, projection and antimeridian.
- Worker (`photos.test.ts`): the three routes, auth, ETag/304, bad flag names.

## Open questions (for Andrea)

1. **Deeper units where geoBoundaries stops early:** Germany (Kreise, 428; Gemeinden ~10,800 exist from BKG VG250,
   DL-DE-BY 2.0), USA (counties; Census "places" are not a full partition), Hungary (districts; települések from OSM).
   Add national sources country by country?
2. **Share-alike sources** (Czechia, Poland: CC BY-SA 2.0; France, China, Hungary: ODbL/ODC-By): fine for private use;
   confirm the derived shapes stay private.
3. Should the "312 / 7,896 comuni" panel always show Italy, or the country with the most units?
4. Show unvisited unit borders inside a visited country's map (needs every unit's shape: +2–5 MB for France)?
5. Disputed areas follow Natural Earth's de facto borders (e.g. Crimea, Kosovo). OK?
