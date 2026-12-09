/**
 * Trimmed copies of the pages and API answers the Presence papers code reads, with made-up people and papers.
 * Structure as served on 2026-12-09 (Google Scholar profile with `&cstart=0&pagesize=100`, Elsevier Scopus Search API).
 */

const scholarRow = (title: string, authors: string, venue: string, year: string, cites: string) =>
  `<tr class="gsc_a_tr"><td class="gsc_a_t"><a href="/citations?view_op=view_citation&amp;hl=en&amp;user=TEST_ID00AAJ&amp;pagesize=100&amp;citation_for_view=TEST_ID00AAJ:x${year}C" class="gsc_a_at">${title}</a><div class="gs_gray">${authors}</div><div class="gs_gray">${venue}${year ? `<span class="gs_oph">, ${year}</span>` : ""}</div></td>` +
  `<td class="gsc_a_c">${cites
    ? `<a href="https://scholar.google.com/scholar?oi=bibs&amp;hl=en&amp;cites=123,456" class="gsc_a_ac gs_ibl">${cites}</a>`
    : `<a href="javascript:void(0)" class="gsc_a_ac gs_ibl gsc_a_acm"></a>`}</td>` +
  `<td class="gsc_a_y"><span class="gsc_a_h gsc_a_hc gs_ibl">${year}</span></td></tr>`;

const scholarTable = `<table id="gsc_rsb_st"><tbody>
<tr><td class="gsc_rsb_sc1"><a class="gsc_rsb_f">Citations</a></td><td class="gsc_rsb_std">57</td><td class="gsc_rsb_std">40</td></tr>
<tr><td class="gsc_rsb_sc1"><a class="gsc_rsb_f">h-index</a></td><td class="gsc_rsb_std">4</td><td class="gsc_rsb_std">3</td></tr>
<tr><td class="gsc_rsb_sc1"><a class="gsc_rsb_f">i10-index</a></td><td class="gsc_rsb_std">2</td><td class="gsc_rsb_std">1</td></tr></tbody></table>`;

const moreButton = (disabled: boolean) =>
  `<div id="gsc_bpf"><button type="button" id="gsc_bpf_more"${disabled ? " disabled" : ""} class="gs_btnPD gs_in_ib gs_btn_flat gs_btn_lrge gs_btn_lsu"><span class="gs_wr"><span class="gs_lbl">Show more</span></span></button></div>`;

const scholarRows = [
  scholarRow("Urban heat islands &amp; mobility: a &quot;case&quot; study", "A Rossi, B Bianchi, C Verdi", "Journal of Urban Studies 12 (3), 45-60", "2021", "31"),
  scholarRow("Planning small towns in Sicily", "A Rossi", "Proceedings of the Planning Conference, 101-110", "2019", "26"),
  scholarRow("Notes on demography", "A Rossi, D Neri, E Gialli, F Blu, G Rosa, H Viola, ...", "", "", ""),
].join("");

export const SCHOLAR_PAGE = `<html><body><div id="gsc_prf_in">A. Rossi</div>${scholarTable}
<form><table id="gsc_a_t"><thead></thead><tbody id="gsc_a_b">${scholarRows}</tbody></table>
<span id="gsc_a_nn">Articles 1&ndash;3</span>${moreButton(true)}</form></body></html>`;

/** A profile with more than 100 papers: the "Show more" button is enabled. */
export const SCHOLAR_PAGE_MORE = SCHOLAR_PAGE.replace(moreButton(true), moreButton(false));

/** A new profile: no citations table and the "no articles" placeholder row. */
export const SCHOLAR_PAGE_EMPTY = `<div id="gsc_prf_in">A. Rossi</div><table id="gsc_a_t"><tbody id="gsc_a_b">
<tr class="gsc_a_tr"><td class="gsc_a_e" colspan="3">There are no articles in this profile.</td></tr></tbody></table>${moreButton(true)}`;

export const SCOPUS_SEARCH = {
  "search-results": {
    "opensearch:totalResults": "2",
    entry: [
      { "dc:title": "Urban heat islands", "dc:creator": "Rossi A.", "prism:publicationName": "Journal of Urban Studies",
        "prism:coverDate": "2021-05-01", "citedby-count": "30", "prism:doi": "10.1000/xyz.2021.1",
        link: [{ "@ref": "self", "@href": "https://api.elsevier.com/x" }, { "@ref": "scopus", "@href": "https://www.scopus.com/record/1" }] },
      { "dc:title": "Planning small towns", "dc:creator": "Rossi A.", "prism:publicationName": "Planning Conference",
        "prism:coverDate": "2019-01-01", "citedby-count": "20" },
    ],
  },
};

export const SCOPUS_SEARCH_EMPTY = { "search-results": { "opensearch:totalResults": "0", entry: [{ "@_fa": "true", error: "Result set was empty" }] } };
