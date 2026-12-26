# Atlas — design

Status: concept approved by Andrea (2026-12-25); visuals updated the same day (3D globe, green "pian piano" default,
calm blue sea, Flags as a second style); then the defining feature: marking places by hand and the scratch-card
("gratta e vinci") reveal, automatic and by hand.

## Intent

A map of the places Andrea has been, like the "visited countries / scratch map" apps, down to the smallest
administrative unit that is freely available: comuni in Italy, the deepest openly licensed level elsewhere. A place
is visited when one of his photos was taken there, or when he marked it by hand. New photos land on the map by
themselves, and the map is a scratch card: unexplored land is a grey metallic coating that comes off.

## Decided (Andrea)

- **Visit = a photo with a position** (EXIF GPS, QuickTime location, or a place set in the app's photo editor),
  **or marked by hand** at any level: a country, a region or a smallest unit. Nothing else: no Maps searches,
  reservations or saved lists.
- **Manual marks** live on the phone (`Documents/Atlas/atlas-marks.json`: nowfrog's backup copies Documents only,
  so that is where they must be, in a section folder like Profile and Journal), apart from the photo-derived set, and
  are shown merged with it; only marks can be unmarked (a photographed place stays visited).
  A marked place keeps the green fill, as one day of photos (the lightest green); a whole region marked reads light
  green, a whole country a little tinted. Marks are undated: they count in "All years" only.
- **Scratch card.** Unexplored land is a grey scratch-off coating: metallic, finely brushed, with a soft sheen.
  - *Automatic:* opening Atlas with places visited since the last look, the camera flies to each new country or unit in
    turn and a coin scratches the coating off in natural strokes, revealing the green (or the flag); coating flakes and
    dust, a light scratching sound (silent switch respected), haptics. Tap to skip; then "+3 comuni, +1 country". What
    was revealed is kept on the phone (`Application Support/nowfrog/atlas-seen.json`, UI state, not backed up) so each
    place is revealed once.
  - *By hand:* Scratch mode on a country's map: rub an unexplored place with a finger, a coin follows it and the coating
    comes off where it passes, only inside the place's outline; at about 60 % the rest clears with a flourish (shimmer,
    light confetti) and the place is marked.
  - Reduce Motion: a crossfade instead of the coin, the fly-to and the flourish.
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

## File formats (R2 `photos/v1/atlas/`, Worker routes `/photos/atlas`, `/photos/atlas/shapes`, `/photos/atlas/flags/<iso2>.png`, `/photos/atlas/countries/<ISO3>`)

- `atlas.json`: `{"version":1,"generated","countries":[{"id","iso2","name","unitLabel","regionLabel","totalUnits",
  "totalRegions","flagBox":[w,s,e,n],"sources"}],"regions":[{"id","name","c"}],"provinces":[{"id","name","c","r"}],
  "units":[{"id","name","c","r","p"?,"photos":[ids newest first],"days":["YYYY-MM-DD"]}]}`. Only visited units,
  regions and provinces. First/last visit, years, day counts and photo counts are derived in Core. ~110 KB with 4,000
  photos (photo ids are most of it).
- `shapes.json`: `{"version":1,"q":4,"world":[shape],"regions":[shape],"units":[shape]}`, shape `{"id","b":[w,s,e,n],
  "r":[ring]}`; rings are Google encoded polylines (lat, lon; 1e-4°), unclosed, even-odd. World = every country
  simplified at 0.02°; regions = every ADM1 of a visited country at 0.004°; units = the visited ones at 0.0008° (~90 m).
  A few MB uncompressed (the Worker/R2 path does not gzip; acceptable on first load, then ETag/304).
- World shapes also carry `"n"` (name) and `"i2"` (ISO alpha-2) so any country can be marked by hand.
- `countries/<ISO3>.json` (**country pack**, for marking and scratching any place, not only photographed ones):
  `{"version":1,"build","country":{as in atlas.json},"regions":[{"id","name","c"}],"provinces":[…],
  "units":[{"id","name","c","r","p"?}],"shapes":{"q":4,"regions":[shape],"units":[shape]}}`: every region and unit of a
  built country (the countries with photos, plus config.toml `atlas_countries = ["JPN", …]` for countries to mark
  without photos). Rewritten only when the country's boundaries change. Italy ≈ 2 MB, France ≈ 8 MB, fetched by the app
  only when that country's map opens, then cached (ETag/304). A country without a pack can still be marked or scratched
  as a whole.
- `flags/<iso2>.png`: 640×480, for visited countries and countries with a pack.
- Ids: `ITA`, `ITA.R.19`, `ITA.P.283`, `ITA.U.083097` (ISTAT PRO_COM_T); elsewhere geoBoundaries shapeISO/shapeID. Ids may
  change when boundaries are rebuilt; the app keeps no state per id, so nothing breaks.

## Performance

First run on an index of a few thousand positions: tens of minutes, mostly downloading each country's boundaries
(~15 MB raw, ~2–5 MB built per country). A run with nothing new: about a second for Atlas. Typical sizes for a few
thousand photos: atlas.json ~100 KB, shapes.json ~1 MB, flags ~10 KB each.

## App

- **Section** `AppSection.atlas` in the Life group (moved from Library in v2) ("Atlas", "Places from your photos"), private like Photos:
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
- **Marks** (`AtlasMarks` in Core; `AtlasModel.mark/unmark`): tap an unexplored place on a country map → "Mark Messina as
  Visited", "Mark Sicilia (whole region)", "Mark Japan (whole country)", or "Scratch It Off"; a marked one offers
  Unmark (also in the unit view and the country menu). `AtlasFile.merging(marks)` adds marked units (no photos, no days,
  `manual`), flags photographed ones as `manual`, and records whole regions and countries; stats, paint, texture, list
  and reveal all read the merged file. A marked unit's shape comes from its country pack.
- **Storage safety.** Both files are written atomically with `completeFileProtectionUntilFirstUserAuthentication`
  (readable by the background backup once the phone was unlocked after a restart). Reading tells apart a missing file
  (empty), a file that does not decode (moved aside as `*.unreadable-<time>.json`, then empty) and a file that is there
  but cannot be read now (`AtlasJSONFile.Read.unavailable`: locked phone, protection, I/O). In the last case the model
  stays "not loaded": marking, unmarking and saving are refused ("Unlock your iPhone…"), no reveal runs (everything
  would look new), and the read is retried when the app becomes active or protected data becomes available. A seen
  file from an earlier test build in Documents is moved to Application Support once.
- **Coating** (`AtlasCoating`): grey `AtlasPalette.land` + a 128 px brushed-metal grain tile (seeded noise averaged
  along x, drawn with the overlay blend) + a soft diagonal sheen. Globe: the grain is in the texture and the sphere is
  Blinn-lit with a 1024×512 **sheen map** as specular (coating shiny, explored places and sea matte), so the foil
  glints as the globe turns. Country map: the renderer fills the whole country with the coating (grain screen-sized,
  sheen across the country so tiles match), then marked regions, visited units, faint borders of every unit (from the
  pack, once ≥12 px) so a place can be found under the coating, then region and country borders.
- **Automatic reveal** (`AtlasRevealPlan` in Core, `AtlasRevealDirector` in the app). `AtlasSeen` holds the countries and
  units already revealed; `AtlasRevealPlan.make(file, stats, seen)` lists new countries (a step each, its new units
  inside) and new units of seen countries (a step each), in order of first visit, at most 8 animated (the most recent;
  the rest clear with them), and the summary ("+3 comuni, +1 commune, +1 country"; singular labels from
  `AtlasLabels`). First open: everything is new. On open, the globe shows the texture of the file as it was
  (`fileBefore`: the plan's places removed); per step the camera flies to the place (a country: its largest landmass
  fills the view; a unit: its neighbourhood, down to ~80 km across, closer than pinching allows), then two patch
  layers are laid on the sphere (child nodes, a 256×128 UV sphere scaled 1.0015 / 1.003, the image mapped onto the
  place's lon/lat box with `contentsTransform`, 2 px transparent margin and clamp so nothing repeats): under, a sharp
  render of the neighbourhood with the place in its "after" paint; over, the coating clipped to the place's outline. A
  CADisplayLink moves along `AtlasStrokes.zigzag` (parallel slanted passes, overlapping, a seeded hand-like wobble,
  the same strokes for the same place) and erases each frame's stretch from the coating bitmap (clear blend, round
  caps, ragged dots), the coin and flakes following the projected point; then the coating fades with a shimmer and
  confetti over the projected outline. At the end the "after" texture crossfades in, the patches go, the camera pulls
  back, the summary shows for 3 s and `seen` is saved. Tap anywhere skips to the end. Places across the antimeridian
  (or a country whose largest landmass crosses it) reveal with the final crossfade only. Reduce Motion: crossfade only.
- **Scratch mode** (country map toolbar). One finger scratches, two fingers move, pinch zooms. A touch on an unexplored
  unit (from the pack; or the whole country when it has no pack and is unexplored) starts a session: over the map a
  layer with the place's fill (green, or the flag) clipped to its outline and above it the place's coating bitmap
  (≤900 px, transparent outside the outline, so scratches never leave the place), kept on the place as the map moves
  (`mapViewDidChangeVisibleRegion`). Each move erases a coin-wide stroke (radius 18 pt at the current zoom) and adds it
  to an `AtlasScratchMask` (a 72-cell grid over the outline's box, cells inside the outline even-odd); at
  `revealThreshold` = 60 % coverage the coating fades with the flourish and the place is marked (`scratched: true`).
- **Coin and effects** (`AtlasScratchFX`): a gold coin drawn once (radial gradient, reeded edge, embossed leaf,
  highlight), held a little above the finger; a `CAEmitterLayer` of coating flakes (gravity, spin) and fine dust whose
  birth rate follows the coin's speed; `UIImpactFeedbackGenerator(.light)` ticks every ~26 pt of travel and a success
  notification at the reveal; a scratching sound synthesised by an `AVAudioSourceNode` (band-passed noise with crackle,
  as loud as the coin is fast) that plays only when the app's audio session is ambient / solo ambient (the music player
  sets playback: then Atlas is silent rather than ignoring the silent switch) and never changes the session.
- **60 fps**: one coating bitmap of ≤1024² updated per frame (a `makeImage` and a material/layer contents swap), patch
  renders off the main thread, emitters on the GPU.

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
- Core (`AtlasMarksTests`): marks merged with the photo places (new units, photographed units flagged, whole regions and
  countries), counts with marks and the year filter, unmarking, manual shade = one day, paint of marked regions and
  countries, save/load (an unreadable file is moved aside, never lost); **new since last seen** (only the new places,
  order of first visit, nothing left after `seen` is saved, first open capped to the most recent, marked places
  included, summary wording, singular labels); **scratch coverage** over the polygon (half scratched ≈ 50 %, the 60 %
  threshold, strokes outside the place or in a hole do not count, a tiny place), the zig-zag covering ≥ 97 % of a
  square, a long strip and a triangle, the same strokes for the same seed, point along a stroke; country pack decoding.
- Python: country packs (every unit, rewritten only on a new build), world names, upload key and order of packs, the
  `atlas_countries` setting.
- Worker (`photos.test.ts`): the routes (atlas, shapes, flags, country packs), auth, ETag/304, bad flag names and
  country codes.

## Decided later (defaults, 2026-12-25)

- **Packs**: built for every country with at least one photo (plus `atlas_countries`); a country without a pack can be
  marked or scratched only as a whole.
- **First open**: the reveal animates the 8 most recent places; the rest clear with the final crossfade.
- **Derived shapes stay private**: only in R2 behind the Worker's auth, never in the repo (this also settles the
  share-alike sources for private use).
- **Headline panel**: the counts ("N countries · N regions · N places") and the comuni count of Italy
  ("312 / 7,896 comuni"; the first country when Italy has none).
- **`atlas_dir`** stays on the G: drive (`config.toml`), not on C:.

## Open questions (for Andrea)

1. **Deeper units where geoBoundaries stops early:** Germany (Kreise, 428; Gemeinden ~10,800 exist from BKG VG250,
   DL-DE-BY 2.0), USA (counties; Census "places" are not a full partition), Hungary (districts; települések from OSM).
   Add national sources country by country?
2. Marks are undated (they count in "All years" only). Should marking ask for a year?
3. Flags for countries marked by hand without a pack are not exported (the green fill is used in the Flags style).
4. Disputed areas follow Natural Earth's de facto borders (e.g. Crimea, Kosovo). OK?

## v2 (after 1.2.0): a globe like "Terrae"

What 1.2.0 got wrong, from Andrea's use: per-place patch spheres floating over the globe (slabs, streaks, z-fighting,
worst on first open, when the automatic reveal also took the camera for half a minute); free rotation that never stayed
upright; a muted palette; an Italian card on the world view; taps that opened Apple Maps; a scratch at a random spot.

- **One sphere, one texture.** The 4096×2048 equirectangular texture is the only thing on the sphere (sea pleasant blue,
  land neutral grey, visited countries in the accent green, units deeper green with more days, thin white borders), drawn
  on the phone and cached by `AtlasPaint.cacheKey`, regenerated when marks change. No geometry above the sphere apart
  from the atmosphere rim shell (additive, no depth writes).
- **Detail level.** Past ~40° of visible arc (`AtlasGlobeCamera.wantsDetail`) a sharp texture of the visible box is drawn
  (country, region and unit borders, visited units, country and region names with a halo) and blended into the same
  sphere by a surface shader modifier (`detailTexture`, `detailBox`, `detailAlpha`, edge fade): no second surface, so
  nothing can float or z-fight. Redrawn a moment after the camera stops; faded out when zooming back out.
- **Camera** (`AtlasGlobeCamera`, Core, tested): north always up, yaw free, pitch clamped to ±60°, fling with decay,
  pinch within 1.06…4.6 radii, double tap home (Italy). Taps: ray–sphere → lon/lat → `AtlasCountryIndex` (10° grid,
  smallest box first) → fly to the country's main box → in-app sheet. Never Apple Maps.
- **Sky.** Navy-to-black radial gradient, two seeded tileable star layers (the far one with a faint Milky Way haze) with
  a little parallax as the globe turns, ~36 slowly twinkling stars (none with Reduce Motion), a soft glow behind the
  globe so the rim reads. All drawn on the phone; no image assets.
- **Bottom card: the world only.** Countries visited and share of 195, continents, regions, places, first visit
  (`AtlasWorldStats`). Tap for Numbers: the same plus travel numbers from photo days (`AtlasTravelStats`: days abroad,
  longest trip — days abroad in a row with gaps up to 2 days —, trip of the year, farthest place from home, home being
  the unit with most days in Italy), each saying what the data cannot give. Computed on the phone; nothing is sent.
- **Country sheet** (`AtlasCountryDetail`): flag, first/last visit, years, photos, days, units (comuni for Italy) and
  regions with lists, a small flat map drawn from the shapes (`AtlasFlatProjection`, no MapKit), mark/unmark, Open Map.
- **Country map**: the same flat map full screen, pan/pinch, Scratch mode (one finger scratches, two move).
- **Year picker and Replay**: the globe coloured cumulatively year by year (`AtlasFile.through(year:)`), 2048 frames
  drawn one ahead.
- **Scratch reveal**: one place at a time (`AtlasRevealPlan`, up to 40): the globe flies to it, a coating card lies on
  its projected outline, the texture under it already shows it revealed; scratched past 60 % it clears with a
  flourish and the step is saved as seen at once. Reveal / Reveal All buttons.
- **One-time reset**: `atlas-seen.json` carries `version`; files before version 2 are treated as absent, so after the
  v2 IPA every visited place is new exactly once. The manual marks file is untouched.

## v3 (2026-12-26): maps, labels, coating

- **Map Style** (Atlas ⋯ › Map Style, also in the country map's ⋯): **Apple Maps** (default) or **nowfrog**, for the
  flat country map; the 3D globe stays ours. Apple Maps mode is an `MKMapView` (muted, flat, no points of interest):
  Apple's names, roads and zoom, and only our shapes on top (visited units as `MKMultiPolygon` in the accent green at
  ~45 %, thin region borders as `MKMultiPolyline`, faint unit borders and the coating in one tile renderer). No
  geocoding, no search: no coordinate is sent anywhere but Apple's own tile requests.
- **Globe → map**: the globe zooms to ~24° across at most (its 4096 px texture is not sharper than that); a pinch past
  it hands over to the country map under the centre, in the chosen style, framed on what the globe showed. The old
  globe detail level (grey land, squeezed all-caps names) is gone outside the reveal.
- **nowfrog map**: the land comes from the finest layer that is sharp at the zoom (country outline 0.02° → regions
  0.004° → units 0.0008°), each shape filled on its own, so the coast of the land and of the units is the same line
  (v2 drew a 2 km world coastline under 90 m units: sea over land). Rings nest even-odd (`AtlasPolygon`), so holes
  stay holes. Drawn a margin beyond every edge, placed by geography, re-drawn a few times a second while the fingers
  move; zoom down to ~6 m per point. Visited is always green (`AtlasPalette.mapGreen`), never the flag.
- **Names**: their own layers above the map, SF Rounded semibold with a halo, never squeezed or all caps, placed
  greedily without collisions (`AtlasLabelPlacer`) and faded by how well the place fits the name: regions first,
  zoomed in the units' names (comuni, Kreise).
- **Coating**: a metallic foil (banded gradient, brushed grain, speckles, sheen) with a "Scratch me" hint, over the
  whole unexplored land in Scratch mode (one finger scratches, two move); the cursor is a procedural €2 coin (gold
  ring, silver centre, the common side's "2" and stars) that leans with the movement.
- **Globe open**: the last full texture is kept in Caches (`globe-last-light|dark.png`) and shown at once; the new one
  crossfades in in the shader. The cards over the globe are a dark frosted panel instead of Liquid Glass (which lensed
  the stars into blotches).

## v4 (2026-12-26): one world map

What 1.4.0 got wrong, from Andrea's use: two maps of one country (a sheet with a mini map that only spun, then the real
detail behind an expand button), a blurry raster when zooming the globe into Europe (the 4096 px texture magnified), a
smear of green and blue in the toolbar capsule (Liquid Glass lensing the globe), a Play button nobody wanted, and in the
Netherlands reveal red gemeenten, squares left lying around the country and a light diagonal band that looked scratched.

- **One continuous map.** Atlas is a single Apple Maps view of the whole world (`AtlasWorldMapView`): MapKit's own 3D
  globe far out (`MKStandardMapConfiguration(elevationStyle: .realistic, emphasisStyle: .muted)`, no points of
  interest, no pitch or rotation), street level close in, one seamless zoom. Our SceneKit globe, its texture renderer,
  the starfield, the nowfrog flat map, its labels, the Map Style picker, the country sheet and the country screen are
  gone. Opening Atlas shows the whole globe with Italy in the middle (⋯ › Back to Italy).
- **Our shapes on top, by zoom** (`AtlasWorldRenderer`, one `MKOverlayRenderer` for the whole world, drawn tile by
  tile off the main thread): visited countries tinted light green while small on screen (`AtlasWorldMap.countryTint`,
  gone once their units read on their own), regions marked by hand, every visited unit of every country in four shades
  of `AtlasPalette.mapGreen` as soon as it is ~0.6 pt across, the faint borders of every unit of a loaded pack and the
  regions' borders once the country is big enough, the visited units' edges. Only what meets the tile and is big enough
  is drawn, so tens of thousands of units stay smooth. The geometry (`AtlasWorldGeometry`: rings in map points, turned
  outer/holes, continuous across the antimeridian with extra shifts) is built off the main thread and rebuilt only when
  shapes change (a pack loaded); what is visited (`AtlasWorldPaint`: year filter, marks, a reveal step, Scratch mode)
  changes without touching it.
- **Packs on demand**: the country under the centre gets its pack once fewer than 24° of longitude are in view
  (`AtlasWorldMap.wantsPack`), before its units are big enough to tap or scratch.
- **Header**: the world's totals, or the country under the centre once fewer than 32° are in view
  (`AtlasWorldMap.showsCountry`): "6 / 2,864 counties · 1 / 34 provinces" and its dates. Tap for Numbers; a country there
  flies the map to it.
- **Tap a place** (zoomed in: the unit; far out: the country): a small card over the map (`AtlasPlaceCard`: flag, name,
  first and last visit, photos, days, and Photos / Places / Mark / Unmark / Scratch). It never navigates away; ✕ closes.
- **Scratch mode** and the **reveal** happen on this same map: the coating over all unexplored land (per country, the
  layer exact at the zoom: the country, its regions or each unit of its pack, less what is visited); one finger scratches
  a card laid on the place with the map's own conversion, two move the map. The reveal flies the map to each new place
  and lays the card there; under the coating the place's map green, never the globe's Flags style (the red gemeenten).
- **Coating and flakes**: the foil is nearly even (v3's near-white diagonal band read as already scratched); the flakes
  belong to the card, masked to the place, and fade to nothing within their life; the flourish's confetti and shimmer
  are removed by themselves, not by an object that may be gone (v3 left them on the map when the reveal ended first).
  The previews check that the coating comes off exactly where the finger went.
- **Toolbar**: one capsule of Atlas's own dark frosted panel (`sharedBackgroundVisibility(.hidden)`), no Liquid Glass.
  Year, Scratch, ⋯ (Back to Italy, Numbers, Places). The Play (replay by year) button and its code are gone.
- **Privacy** unchanged: MapKit only renders our polygons; no geocoding, no search; nothing in Today, widgets,
  Spotlight or Siri. The globe textures v1–v3 cached are deleted once.
