# Atlas: credits

Atlas draws the places of Andrea's photos on administrative boundaries from open data. The data is downloaded and
processed on the PC by `tools/photos/nfphotos/boundaries.py`; it is never committed to this repository (only the
scripts are) and the derived, simplified shapes stay private (R2 behind the app token). The app lists the same
sources under Atlas › Places › Sources and Licences and Settings › About › Atlas Map Data (each country's own
source and licence come from `atlas.json`).

## Boundaries

| Data | Source | Licence | Attribution |
| --- | --- | --- | --- |
| Italy: regioni, province / città metropolitane, comuni (1 Jan 2026, generalised) | ISTAT, *Confini delle unità amministrative a fini statistici* — https://www.istat.it | CC BY 4.0 | "Fonte: ISTAT" |
| Other countries: ADM1 and the deepest open level | geoBoundaries gbOpen — https://www.geoboundaries.org | CC BY 4.0 for the database, plus each country's own licence (recorded per country) | Runfola, D. et al. (2020) geoBoundaries: A global database of political administrative boundaries. PLoS ONE 15(4): e0231866 |
| Countries (detection, world layer) | Natural Earth, Admin 0 – Countries 1:10m — https://www.naturalearthdata.com | Public domain | "Made with Natural Earth" |

Examples of per-country geoBoundaries licences (checked by `boundaries.open_licence`; non-open levels are skipped):

| Country | Level | Original source | Licence |
| --- | --- | --- | --- |
| United States | ADM2 | US Census Bureau, MAF/TIGER | Public domain |
| France | ADM5 | OpenStreetMap, data.gouv.fr | Open Data Commons Attribution 1.0 (© OpenStreetMap contributors) |
| Czechia | ADM4 | OpenStreetMap, Wambacher | CC BY-SA 2.0 (© OpenStreetMap contributors) |
| Netherlands | ADM2 | National Georegister | CC0 1.0 |
| Germany | ADM3 | Bundesamt für Kartographie und Geodäsie | Datenlizenz Deutschland – Namensnennung 2.0 (© GeoBasis-DE / BKG) |
| Portugal | ADM3 | geoBoundaries, DG Território | CC0 1.0 |
| Spain | ADM3 | Open Data ESRI, IGN | CC BY 4.0 |
| Poland | ADM3 | OpenStreetMap, Wambacher | CC BY-SA 2.0 (© OpenStreetMap contributors) |
| China | ADM3 | OpenStreetMap | ODbL 1.0 (© OpenStreetMap contributors) |
| United Kingdom | ADM3 | Office for National Statistics | Open Government Licence v3.0 (contains OS data © Crown copyright) |
| Belgium | ADM4 | Statistics Belgium | CC BY 4.0 |
| Greece | ADM3 | geoBoundaries, Wikimedia Commons | CC0 1.0 |
| Ireland | ADM4 | Tailte Éireann | CC BY 4.0 |
| Hungary | ADM3 | OpenStreetMap, Wambacher | ODbL 1.0 (© OpenStreetMap contributors) |

Every country is fetched with its own licence, which is recorded in `atlas.json` and shown in the app.
GADM is never used: its licence does not allow redistribution.

## Flags (the "Flags" map style)

lipis/flag-icons — https://github.com/lipis/flag-icons — MIT License, © 2013 Panayiotis Lipiridis. The 4×3 SVGs
are rendered to 640×480 PNG on the PC (resvg) for the visited countries only.
