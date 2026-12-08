/**
 * Quello che serve all'app nativa del telefono (nowfrog), e i difetti
 * che l'app avrebbe trovato per prima: id presi due volte, risposte
 * perse e richieste rifatte, "fatto" detto su oggetti che non ci sono,
 * sessioni che non si chiudono. Tutto in aggiunta: la pagina web e la
 * sincronizzazione col Surface restano come sono (le loro prove sono
 * negli altri file, e non sono cambiate).
 */
import { beforeEach, describe, expect, it } from "vitest";
import { env } from "cloudflare:test";

import { chiedi, conChiave, conCookie, entra, magazzino, pulisci } from "./aiuto";
import * as dati from "../src/dati";
import {
  consumaChiaveLink, creaGettone, gettoneValido, RINNOVO_SOTTO_MS,
} from "../src/sicurezza";

let cookie = "";

beforeEach(async () => {
  await pulisci();
  for (const tabella of ["richiesta", "sessione_revocata"]) {
    await env.DB.prepare(`DELETE FROM ${tabella}`).run();
  }
  await env.DB.prepare("UPDATE contatore SET prossimo = 1000000").run();
  await magazzino();
  cookie = await entra();
});

const json = async (percorso: string, opzioni: RequestInit = {}) =>
  (await chiedi(percorso, conCookie(cookie, opzioni))).json<any>();

const posta = (percorso: string, corpo: unknown = {}) =>
  chiedi(percorso, conCookie(cookie, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(corpo),
  }));

const riga = (sql: string, ...valori: unknown[]) =>
  env.DB.prepare(sql).bind(...valori).first<any>();

const JPEG = (n: number) => new Uint8Array([0xff, 0xd8, 0xff, 0xe0, n, n, n]);

const mandaFoto = (oggettoId: number, corpo: Uint8Array) =>
  chiedi(`/api/oggetto/${oggettoId}/foto`, conCookie(cookie, {
    method: "POST", headers: { "Content-Type": "image/jpeg" }, body: corpo,
  }));

const conAnnuncio = async (id = 7, oggettoId = 1) => {
  await env.DB.batch([
    env.DB.prepare("INSERT INTO annuncio (id, piattaforma, id_esterno, url, titolo,"
      + " prezzo, valuta, stato, origine, visto_il, aggiornato_il)"
      + " VALUES (?, 'vinted', ?, ?, 'Tex sul vinted', 4.5, 'EUR', 'attivo', 'browser',"
      + " '2026-09-01', '2026-09-01T10:00:00.000Z')")
      .bind(id, `x${id}`, `https://www.vinted.it/items/${id}`),
    env.DB.prepare("INSERT INTO oggetto_annuncio (oggetto_id, annuncio_id,"
      + " aggiornato_il) VALUES (?, ?, '2026-09-01T10:00:00.000Z')").bind(oggettoId, id),
  ]);
};

// --------------------------------------------------------------------------
// A, B: i contatori degli id
// --------------------------------------------------------------------------

describe("gli id nuovi (contatore)", () => {
  it("la migrazione parte dal piu' alto fra un milione, gli id e le lapidi",
     async () => {
    // si rifa' la semina della migrazione vera su dati preparati apposta
    const migrazione = env.MIGRAZIONI.find((m) => m.name.startsWith("0004"))!;
    const semina = migrazione.queries.find((q) => q.includes("INSERT INTO contatore"))!;
    await env.DB.batch([
      env.DB.prepare("DELETE FROM contatore"),
      env.DB.prepare("INSERT INTO oggetto (id, titolo, stato, creato_il,"
        + " aggiornato_il) VALUES (1000041, 'x', 'in_vendita', 'x', 'x')"),
      env.DB.prepare("INSERT INTO cancellazione (tabella, riga_id, cancellato_il)"
        + " VALUES ('foto', '1000077', 'x')"),
      env.DB.prepare(semina),
    ]);
    const { results } = await env.DB.prepare(
      "SELECT tabella, prossimo FROM contatore ORDER BY tabella").all<any>();
    expect(results).toEqual([
      { tabella: "annuncio", prossimo: 1_000_000 },
      { tabella: "foto", prossimo: 1_000_078 },
      { tabella: "oggetto", prossimo: 1_000_042 },
    ]);
  });

  it("un id cancellato non torna libero", async () => {
    const primo = await (await posta("/api/articolo", { titolo: "Uno" })).json<any>();
    await posta(`/api/oggetto/${primo.oggetto_id}/elimina`, { conferma: "ELIMINA" });
    const secondo = await (await posta("/api/articolo", { titolo: "Due" })).json<any>();
    expect(secondo.oggetto_id).toBe(primo.oggetto_id + 1);
  });

  it("richieste insieme non prendono mai lo stesso id", async () => {
    const ids = await Promise.all(
      Array.from({ length: 8 }, () => dati.nuovoId(env, "foto")));
    expect(new Set(ids).size).toBe(8);
    expect(Math.min(...ids)).toBeGreaterThanOrEqual(dati.PRIMO_ID_CLOUD);
  });

  it("non riusa un id scritto da chi non usava il contatore", async () => {
    // il Worker vecchio, nei minuti fra la migrazione e il deploy
    await env.DB.prepare("INSERT INTO oggetto (id, titolo, stato, creato_il,"
      + " aggiornato_il) VALUES (1000050, 'x', 'in_vendita', 'x', 'x')").run();
    expect(await dati.nuovoId(env, "oggetto")).toBe(1_000_051);
  });

  it("senza la tabella del contatore si torna al metodo vecchio", async () => {
    const finto = {
      ...env,
      DB: new Proxy(env.DB, {
        get(bersaglio, nome) {
          if (nome === "prepare") {
            return (sql: string) => {
              if (sql.includes("contatore")) throw new Error("no such table: contatore");
              return bersaglio.prepare(sql);
            };
          }
          const v = (bersaglio as any)[nome];
          return typeof v === "function" ? v.bind(bersaglio) : v;
        },
      }),
    };
    expect(await dati.nuovoId(finto as any, "oggetto")).toBe(1_000_000);
  });
});

// --------------------------------------------------------------------------
// C, D: i "no" che si capiscono, e gli oggetti che non ci sono
// --------------------------------------------------------------------------

describe("i rifiuti", () => {
  it("un messaggio per l'utente esce con le sue parole", async () => {
    await conAnnuncio(7);
    await conAnnuncio(8);
    const r = await posta("/api/oggetto/1/venduto", { importo: 3 });
    expect(r.status).toBe(400);
    expect((await r.json<any>()).errore).toContain("dimmi su quale annuncio");
  });

  it("un errore qualsiasi resta muto", async () => {
    // un titolo che non e' testo fa saltare '.trim()': e' un guasto, non
    // un messaggio da mostrare
    const r = await posta("/api/articolo", { titolo: 5 });
    expect(r.status).toBe(400);
    expect(await r.json<any>()).toEqual({ errore: "richiesta non riuscita" });
  });

  it("un corpo che non e' JSON lo dice", async () => {
    const r = await chiedi("/api/oggetto/1/correggi", conCookie(cookie, {
      method: "POST", body: "non json",
    }));
    expect(r.status).toBe(400);
    expect((await r.json<any>()).errore).toBe("richiesta non leggibile");
  });

  const suInesistente: [string, unknown][] = [
    ["sposta", { recipiente_id: 1 }],
    ["correggi", { titolo: "x" }],
    ["venduto", {}],
    ["butta", {}],
    ["ripristina", {}],
    ["collega", { link: "https://www.vinted.it/items/123" }],
  ];
  for (const [azione, corpo] of suInesistente) {
    it(`${azione} su un oggetto che non c'e' e' un 404`, async () => {
      const r = await posta(`/api/oggetto/999/${azione}`, corpo);
      expect(r.status).toBe(404);
      expect((await r.json<any>()).errore).toBe("oggetto non trovato");
    });
  }

  it("una foto per un oggetto che non c'e' e' un 404", async () => {
    const r = await mandaFoto(999, JPEG(1));
    expect(r.status).toBe(404);
    expect(await env.DB.prepare("SELECT count(*) AS n FROM foto").first("n")).toBe(1);
  });

  it("spostare in un recipiente che non c'e' si rifiuta", async () => {
    const r = await posta("/api/oggetto/1/sposta", { recipiente_id: 99 });
    expect(r.status).toBe(400);
    expect((await r.json<any>()).errore).toBe("recipiente non trovato");
    expect((await riga("SELECT recipiente_id FROM oggetto WHERE id = 1")).recipiente_id)
      .toBe(1);
  });

  it("eliminare cio' che non c'e' resta un successo muto", async () => {
    // e' gia' come lo si voleva: ritentare un'eliminazione non e' un errore
    const r = await posta("/api/oggetto/999/elimina", { conferma: "ELIMINA" });
    expect(r.status).toBe(200);
  });
});

// --------------------------------------------------------------------------
// E: correggere titolo e note
// --------------------------------------------------------------------------

describe("correggere le note", () => {
  it("scrive le note, ripulite", async () => {
    expect((await posta("/api/oggetto/1/correggi", { note: "  manca la copertina " }))
      .status).toBe(200);
    const o = await riga("SELECT titolo, note FROM oggetto WHERE id = 1");
    expect(o.note).toBe("manca la copertina");
    // il titolo non mandato non si tocca
    expect(o.titolo).toContain("Tex");
  });

  it("note vuote o null le cancellano", async () => {
    await posta("/api/oggetto/1/correggi", { note: "qualcosa" });
    await posta("/api/oggetto/1/correggi", { note: "   " });
    expect((await riga("SELECT note FROM oggetto WHERE id = 1")).note).toBeNull();
    await posta("/api/oggetto/1/correggi", { note: "di nuovo" });
    await posta("/api/oggetto/1/correggi", { note: null });
    expect((await riga("SELECT note FROM oggetto WHERE id = 1")).note).toBeNull();
  });

  it("titolo e note insieme", async () => {
    await posta("/api/oggetto/1/correggi", { titolo: " Tex 214 ", note: "ok" });
    const o = await riga("SELECT titolo, note FROM oggetto WHERE id = 1");
    expect([o.titolo, o.note]).toEqual(["Tex 214", "ok"]);
  });

  it("un titolo vuoto si rifiuta anche se ci sono le note", async () => {
    const r = await posta("/api/oggetto/1/correggi", { titolo: " ", note: "x" });
    expect(r.status).toBe(400);
    expect((await r.json<any>()).errore).toBe("serve un titolo");
    expect((await riga("SELECT note FROM oggetto WHERE id = 1")).note).toBeNull();
  });

  it("senza niente da correggere si rifiuta", async () => {
    const r = await posta("/api/oggetto/1/correggi", { quantita: 3 });
    expect(r.status).toBe(400);
    expect((await r.json<any>()).errore).toBe("niente da correggere");
  });
});

// --------------------------------------------------------------------------
// F: venduto, butta, ripristina
// --------------------------------------------------------------------------

describe("il cestino ricorda da dove si veniva", () => {
  it("un oggetto senza annuncio tiene l'incasso", async () => {
    expect((await posta("/api/oggetto/1/venduto", { importo: 7.5 })).status).toBe(200);
    const o = await riga("SELECT stato, prezzo_finale, stato_prima FROM oggetto WHERE id = 1");
    expect(o.stato).toBe("venduto");
    expect(o.prezzo_finale).toBe(7.5);
    expect(o.stato_prima).toBe("in_vendita");
  });

  it("con un annuncio l'incasso va sull'annuncio, come prima", async () => {
    await conAnnuncio(7);
    await posta("/api/oggetto/1/venduto", { importo: 3 });
    expect((await riga("SELECT prezzo_finale FROM annuncio WHERE id = 7")).prezzo_finale)
      .toBe(3);
    expect((await riga("SELECT prezzo_finale FROM oggetto WHERE id = 1")).prezzo_finale)
      .toBeNull();
  });

  it("un importo che non e' un numero si rifiuta", async () => {
    for (const importo of ["tre", -1, 2_000_000]) {
      const r = await posta("/api/oggetto/1/venduto", { importo });
      expect(r.status).toBe(400);
    }
    expect((await riga("SELECT cestinato_il FROM oggetto WHERE id = 1")).cestinato_il)
      .toBeNull();
  });

  it("ripristinare rimette lo stato di prima, non sempre 'in_vendita'", async () => {
    await env.DB.prepare("UPDATE oggetto SET stato = 'non_listato' WHERE id = 1").run();
    await posta("/api/oggetto/1/venduto", { importo: 4 });
    await posta("/api/oggetto/1/ripristina");
    const o = await riga("SELECT stato, stato_prima, cestinato_il, prezzo_finale"
      + " FROM oggetto WHERE id = 1");
    expect(o.stato).toBe("non_listato");
    expect(o.stato_prima).toBeNull();
    expect(o.cestinato_il).toBeNull();
    // l'incasso e' un fatto della vendita: ripristinare non lo cancella
    expect(o.prezzo_finale).toBe(4);
  });

  it("buttato e poi venduto: si torna a prima di buttarlo", async () => {
    await env.DB.prepare("UPDATE oggetto SET stato = 'riservato' WHERE id = 1").run();
    await posta("/api/oggetto/1/butta");
    expect((await riga("SELECT stato_prima FROM oggetto WHERE id = 1")).stato_prima)
      .toBe("riservato");
    await posta("/api/oggetto/1/venduto");
    expect((await riga("SELECT stato_prima FROM oggetto WHERE id = 1")).stato_prima)
      .toBe("riservato");
    await posta("/api/oggetto/1/ripristina");
    expect((await riga("SELECT stato FROM oggetto WHERE id = 1")).stato).toBe("riservato");
  });

  it("il doppio tocco su venduto non sporca lo stato di prima", async () => {
    await posta("/api/oggetto/1/venduto");
    await posta("/api/oggetto/1/venduto");
    expect((await riga("SELECT stato_prima FROM oggetto WHERE id = 1")).stato_prima)
      .toBe("in_vendita");
  });

  it("cestinato altrove (senza stato di prima) torna 'in_vendita' come prima",
     async () => {
    await env.DB.prepare("UPDATE oggetto SET stato = 'venduto',"
      + " cestinato_il = '2026-09-05T00:00:00.000Z' WHERE id = 1").run();
    await posta("/api/oggetto/1/ripristina");
    expect((await riga("SELECT stato FROM oggetto WHERE id = 1")).stato).toBe("in_vendita");
  });
});

// --------------------------------------------------------------------------
// G: rif, le richieste che non si fanno due volte
// --------------------------------------------------------------------------

describe("ritentare non crea doppioni", () => {
  it("lo stesso rif restituisce lo stesso articolo", async () => {
    const corpo = { titolo: "Tazza blu", rif: "a1b2c3",
                    link: "https://www.vinted.it/items/555-tazza" };
    const prima = await (await posta("/api/articolo", corpo)).json<any>();
    const r = await posta("/api/articolo", corpo);
    expect(r.status).toBe(200);
    expect(await r.json<any>()).toEqual(prima);
    expect(await env.DB.prepare(
      "SELECT count(*) AS n FROM oggetto WHERE titolo = 'Tazza blu'").first("n")).toBe(1);
  });

  it("anche se i due tentativi arrivano insieme", async () => {
    const corpo = { titolo: "Tazza rossa", rif: "insieme" };
    const [a, b] = await Promise.all([posta("/api/articolo", corpo),
                                      posta("/api/articolo", corpo)]);
    const [ja, jb] = [await a.json<any>(), await b.json<any>()];
    expect(ja.oggetto_id).toBe(jb.oggetto_id);
    expect(await env.DB.prepare(
      "SELECT count(*) AS n FROM oggetto WHERE titolo = 'Tazza rossa'").first("n")).toBe(1);
  });

  it("rif diversi sono articoli diversi, e senza rif come sempre", async () => {
    const a = await (await posta("/api/articolo", { titolo: "x", rif: "uno" })).json<any>();
    const b = await (await posta("/api/articolo", { titolo: "x", rif: "due" })).json<any>();
    const c = await (await posta("/api/articolo", { titolo: "x" })).json<any>();
    expect(new Set([a.oggetto_id, b.oggetto_id, c.oggetto_id]).size).toBe(3);
  });

  it("un rif troppo lungo o non testo si rifiuta", async () => {
    expect((await posta("/api/articolo", { titolo: "x", rif: "r".repeat(65) })).status)
      .toBe(400);
    expect((await posta("/api/articolo", { titolo: "x", rif: 12 })).status).toBe(400);
    expect(await env.DB.prepare(
      "SELECT count(*) AS n FROM oggetto WHERE titolo = 'x'").first("n")).toBe(0);
  });

  it("un tentativo fallito non si ricorda", async () => {
    const r = await posta("/api/articolo", { titolo: " ", rif: "vuoto" });
    expect(r.status).toBe(400);
    expect(await riga("SELECT rif FROM richiesta WHERE rif = 'vuoto'")).toBeNull();
  });
});

// --------------------------------------------------------------------------
// H: le foto
// --------------------------------------------------------------------------

describe("le foto dal telefono", () => {
  it("quello che non e' un JPEG si rifiuta", async () => {
    const png = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 1, 2, 3]);
    const r = await mandaFoto(1, png);
    expect(r.status).toBe(400);
    expect((await r.json<any>()).errore).toBe("non e' una foto jpeg");
  });

  it("la stessa foto sullo stesso oggetto non si duplica", async () => {
    const prima = await (await mandaFoto(1, JPEG(5))).json<any>();
    const r = await mandaFoto(1, JPEG(5));
    expect(r.status).toBe(200);
    expect((await r.json<any>()).foto_id).toBe(prima.foto_id);
    expect(await env.DB.prepare(
      "SELECT count(*) AS n FROM foto WHERE oggetto_id = 1").first("n")).toBe(2);
  });

  it("la stessa foto su un altro oggetto dice dove sta gia'", async () => {
    await mandaFoto(1, JPEG(6));
    const r = await mandaFoto(2, JPEG(6));
    expect(r.status).toBe(409);
    expect((await r.json<any>()).errore).toContain("Tex n.213");
  });

  it("le foto nuove vanno in coda, con id dal contatore", async () => {
    const a = await (await mandaFoto(1, JPEG(7))).json<any>();
    const b = await (await mandaFoto(1, JPEG(8))).json<any>();
    expect(b.foto_id).toBe(a.foto_id + 1);
    const { results } = await env.DB.prepare(
      "SELECT id, ordine FROM foto WHERE oggetto_id = 1 ORDER BY ordine").all<any>();
    // la 11 del magazzino ha ordine 0
    expect(results.map((f: any) => f.ordine)).toEqual([0, 1, 2]);
  });

  it("se R2 non prende il file, la riga in D1 se ne va", async () => {
    const finto = {
      ...env,
      MINIATURE: { put: async () => { throw new Error("R2 giu'"); } },
    };
    await expect(dati.aggiungiFoto(finto as any, 1, JPEG(9).buffer as ArrayBuffer))
      .rejects.toThrow("R2 giu'");
    expect(await env.DB.prepare(
      "SELECT count(*) AS n FROM foto WHERE oggetto_id = 1").first("n")).toBe(1);
  });
});

// --------------------------------------------------------------------------
// I, J: prezzo e collegamento degli annunci
// --------------------------------------------------------------------------

describe("il prezzo di un annuncio", () => {
  it("si cambia, al centesimo, e la modifica viaggia", async () => {
    await conAnnuncio(7);
    const r = await posta("/api/annuncio/7/prezzo", { prezzo: 12.346 });
    expect(await r.json<any>()).toEqual({ fatto: true });
    const a = await riga("SELECT prezzo, aggiornato_il FROM annuncio WHERE id = 7");
    expect(a.prezzo).toBe(12.35);
    expect(a.aggiornato_il > "2026-09-01T10:00:00.000Z").toBe(true);
  });

  it("null lo toglie", async () => {
    await conAnnuncio(7);
    await posta("/api/annuncio/7/prezzo", { prezzo: null });
    expect((await riga("SELECT prezzo FROM annuncio WHERE id = 7")).prezzo).toBeNull();
  });

  it("un prezzo assurdo si rifiuta", async () => {
    await conAnnuncio(7);
    for (const prezzo of [-1, 1_000_001, "5", undefined]) {
      expect((await posta("/api/annuncio/7/prezzo", { prezzo })).status).toBe(400);
    }
    expect((await riga("SELECT prezzo FROM annuncio WHERE id = 7")).prezzo).toBe(4.5);
  });

  it("un annuncio che non c'e' e' un 404", async () => {
    const r = await posta("/api/annuncio/999/prezzo", { prezzo: 3 });
    expect(r.status).toBe(404);
    expect((await r.json<any>()).errore).toBe("annuncio non trovato");
  });
});

describe("collegare un annuncio a un oggetto che c'e' gia'", () => {
  it("crea l'annuncio manuale col titolo dell'oggetto", async () => {
    const r = await posta("/api/oggetto/1/collega",
      { link: "https://www.ebay.it/itm/123456789?hash=x" });
    expect(r.status).toBe(200);
    const { annuncio_id } = await r.json<any>();
    expect(annuncio_id).toBeGreaterThanOrEqual(1_000_000);
    const a = await riga("SELECT * FROM annuncio WHERE id = ?", annuncio_id);
    expect(a).toMatchObject({
      piattaforma: "ebay", id_esterno: "123456789", url: "https://www.ebay.it/itm/123456789",
      titolo: "Tex n.213 il ponte sul fiume", valuta: "EUR", stato: "attivo",
      origine: "manuale",
    });
    expect(a.visto_il).toBeTruthy();
    const scheda = await json("/api/oggetto/1");
    expect(scheda.annunci.map((x: any) => x.id)).toContain(annuncio_id);
  });

  it("un link gia' usato si rifiuta dicendo da chi", async () => {
    await conAnnuncio(7, 2);
    const r = await posta("/api/oggetto/1/collega",
      { link: "https://www.vinted.it/items/7" });
    expect(r.status).toBe(400);
    expect((await r.json<any>()).errore).toContain("gia' collegato a «Tex sul vinted»");
  });

  it("un link non riconosciuto si rifiuta a parole", async () => {
    const r = await posta("/api/oggetto/1/collega", { link: "https://www.subito.it/1" });
    expect(r.status).toBe(400);
    expect((await r.json<any>()).errore).toContain("non riconosciuto");
  });

  it("con lo stesso rif non crea due annunci", async () => {
    const corpo = { link: "https://www.vinted.it/items/4242-x", rif: "lega-1" };
    const a = await (await posta("/api/oggetto/1/collega", corpo)).json<any>();
    const r = await posta("/api/oggetto/1/collega", corpo);
    // senza rif questo sarebbe "gia' collegato": col rif e' la stessa risposta
    expect(r.status).toBe(200);
    expect(await r.json<any>()).toEqual(a);
  });
});

// --------------------------------------------------------------------------
// K, L: lo specchio del telefono
// --------------------------------------------------------------------------

describe("lo specchio", () => {
  const VECCHIO = "2026-09-02T00:00:00.000Z";

  it("la prima volta e' completo, con le colonne giuste", async () => {
    await env.DB.prepare("UPDATE oggetto SET prezzo_finale = 2 WHERE id = 1").run();
    const s = await json("/api/specchio");
    expect(s.completo).toBe(true);
    expect(s.adesso).toMatch(/^\d{4}-\d{2}-\d{2}T.*Z$/);
    expect(s.righe.oggetto).toHaveLength(2);
    expect(s.righe.recipiente).toHaveLength(2);
    expect(s.righe.annuncio).toEqual([]);
    expect(s.righe.oggetto_annuncio).toEqual([]);
    expect(s.cancellazioni).toEqual([]);
    const o = s.righe.oggetto.find((x: any) => x.id === 1);
    expect(o.prezzo_finale).toBe(2);
    expect(o).not.toHaveProperty("quantita");
    expect(o).not.toHaveProperty("stato_prima");
    expect(Object.keys(s.righe.foto[0]).sort()).toEqual(
      ["aggiornato_il", "annuncio_id", "id", "oggetto_id", "ordine", "recipiente_id"]);
    expect(s.righe.recipiente[0]).toHaveProperty("pos_x");
  });

  it("un 'da' che non si capisce vale come nessun 'da'", async () => {
    const s = await json("/api/specchio?da=ieri");
    expect(s.completo).toBe(true);
    expect(s.righe.oggetto).toHaveLength(2);
  });

  it("dopo 'da' solo le novita', e le lapidi", async () => {
    await posta("/api/oggetto/1/correggi", { titolo: "Tex nuovo" });
    await posta("/api/oggetto/2/elimina", { conferma: "ELIMINA" });
    const s = await json("/api/specchio?da=" + encodeURIComponent(VECCHIO));
    expect(s.completo).toBe(false);
    expect(s.righe.oggetto.map((o: any) => o.titolo)).toEqual(["Tex nuovo"]);
    expect(s.righe.recipiente).toEqual([]);
    expect(s.cancellazioni.map((c: any) => `${c.tabella}:${c.riga_id}`))
      .toContain("oggetto:2");
  });

  it("dopo un giro col Surface che ha scritto, si rifa' tutto", async () => {
    // la riga del Surface tiene il SUO istante, piu' vecchio del 'da' del
    // telefono: senza 'ultimo_scambio' il telefono non la vedrebbe mai
    await chiedi("/sync", conChiave({ method: "POST", body: JSON.stringify({
      da: null,
      righe: { oggetto: [{ id: 3, titolo: "dal Surface", recipiente_id: 1,
        stato: "in_vendita", lotti: 1, e_lego: 0, creato_il: "2026-01-01",
        stato_manuale: 0, aggiornato_il: "2026-09-01T12:00:00.000Z" }] },
    }) })).then((r) => r.json());
    const ultimo = await riga("SELECT valore FROM stato WHERE chiave = 'ultimo_scambio'");
    expect(ultimo.valore > VECCHIO).toBe(true);

    const s = await json("/api/specchio?da=" + encodeURIComponent(VECCHIO));
    expect(s.completo).toBe(true);
    expect(s.righe.oggetto.map((o: any) => o.id)).toContain(3);
  });

  it("un giro col Surface che non cambia niente non forza il completo", async () => {
    await chiedi("/sync", conChiave({ method: "POST",
      body: JSON.stringify({ da: VECCHIO }) })).then((r) => r.json());
    expect(await riga("SELECT valore FROM stato WHERE chiave = 'ultimo_scambio'"))
      .toBeNull();
    const s = await json("/api/specchio?da=" + encodeURIComponent(VECCHIO));
    expect(s.completo).toBe(false);
  });

  it("senza sessione non esce niente", async () => {
    expect((await chiedi("/api/specchio")).status).toBe(401);
  });
});

// --------------------------------------------------------------------------
// M: la ricerca prende alla lettera
// --------------------------------------------------------------------------

describe("cercare caratteri speciali", () => {
  beforeEach(async () => {
    await env.DB.batch([
      env.DB.prepare("INSERT INTO oggetto (id, titolo, stato, creato_il,"
        + " aggiornato_il) VALUES (5, 'Sconto 100% vero', 'in_vendita', 'x', 'x')"),
      env.DB.prepare("INSERT INTO oggetto (id, titolo, stato, creato_il,"
        + " aggiornato_il) VALUES (6, 'set_lego', 'in_vendita', 'x', 'x')"),
      env.DB.prepare("INSERT INTO oggetto (id, titolo, stato, creato_il,"
        + " aggiornato_il) VALUES (7, 'setxlego', 'in_vendita', 'x', 'x')"),
    ]);
  });

  it("'%' non e' un jolly", async () => {
    expect((await json("/api/cerca?q=%25")).risultati.map((r: any) => r.id)).toEqual([5]);
  });

  it("'_' non e' un jolly", async () => {
    expect((await json("/api/cerca?q=set_lego")).risultati.map((r: any) => r.id))
      .toEqual([6]);
  });

  it("e la ricerca normale resta quella", async () => {
    expect((await json("/api/cerca?q=ponte")).risultati).toHaveLength(1);
  });
});

// --------------------------------------------------------------------------
// N, O: le sessioni
// --------------------------------------------------------------------------

describe("uscire sul serio", () => {
  it("il gettone presentato a 'esci' non apre piu' niente", async () => {
    const altro = await entra();
    const r = await chiedi("/api/esci", conCookie(cookie, { method: "POST" }));
    expect(r.headers.get("Set-Cookie")).toContain("Max-Age=0");
    expect((await chiedi("/api/stato", conCookie(cookie))).status).toBe(401);
    // le altre sessioni (l'altro telefono) restano aperte
    expect((await chiedi("/api/stato", conCookie(altro))).status).toBe(200);
  });

  it("le revoche scadute si buttano", async () => {
    await env.DB.prepare("INSERT INTO sessione_revocata (n, scade) VALUES ('vecchia', 1)")
      .run();
    await chiedi("/api/esci", conCookie(cookie, { method: "POST" }));
    expect(await riga("SELECT n FROM sessione_revocata WHERE n = 'vecchia'")).toBeNull();
    expect(await env.DB.prepare("SELECT count(*) AS n FROM sessione_revocata")
      .first("n")).toBe(1);
  });

  it("uscire senza cookie va bene lo stesso", async () => {
    expect((await chiedi("/api/esci", { method: "POST" })).status).toBe(200);
  });

  it("senza la tabella delle revoche si entra come prima", async () => {
    const gettone = await creaGettone(env);
    const finto = {
      ...env,
      DB: { prepare: () => { throw new Error("no such table: sessione_revocata"); } },
    };
    expect(await gettoneValido(finto as any, gettone)).toBe(true);
  });
});

describe("la sessione si rinnova da sola", () => {
  it("vicina alla scadenza, /api/sessione da' un cookie nuovo", async () => {
    const corto = await creaGettone(env, RINNOVO_SOTTO_MS - 60_000);
    const r = await chiedi("/api/sessione", conCookie(`sessione=${corto}`));
    expect(await r.json<any>()).toEqual({ dentro: true });
    const nuovo = r.headers.get("Set-Cookie") || "";
    expect(nuovo).toContain("sessione=v1.");
    expect(nuovo).toContain("HttpOnly");
    expect((await chiedi("/api/stato", conCookie(nuovo.split(";")[0]))).status).toBe(200);
  });

  it("con tanto tempo davanti non cambia niente", async () => {
    const r = await chiedi("/api/sessione", conCookie(cookie));
    expect(r.status).toBe(200);
    expect(r.headers.get("Set-Cookie")).toBeNull();
  });
});

describe("la chiave del link, due volte insieme", () => {
  it("apre una sessione sola", async () => {
    const esiti = await Promise.all([consumaChiaveLink(env, "link-di-prova"),
                                     consumaChiaveLink(env, "link-di-prova")]);
    expect(esiti.filter(Boolean)).toHaveLength(1);
  });
});

// --------------------------------------------------------------------------
// Q: le colonne solo del cloud sopravvivono alla sincronizzazione
// --------------------------------------------------------------------------

describe("una riga del Surface sopra una del cloud", () => {
  const dalSurface = (righe: Record<string, unknown[]>) =>
    chiedi("/sync", conChiave({ method: "POST",
      body: JSON.stringify({ da: null, righe }) })).then((r) => r.json<any>());

  const oggettoDelSurface = (extra: Record<string, unknown> = {}) => ({
    id: 1, titolo: "Tex corretto sul Surface", recipiente_id: 2,
    stato: "venduto", lotti: 1, e_lego: 0, creato_il: "2026-01-01",
    cestinato_il: "2099-01-01T00:00:00.000Z", stato_manuale: 1,
    aggiornato_il: "2099-01-01T00:00:00.000Z", ...extra,
  });

  it("lascia stare prezzo_finale e stato_prima", async () => {
    // venduto dal telefono senza annuncio: incasso e stato di prima
    // esistono solo qui
    await posta("/api/oggetto/1/venduto", { importo: 9.9 });
    const esito = await dalSurface({ oggetto: [oggettoDelSurface()] });
    expect(esito.applicate.scritte).toBe(1);

    const o = await riga("SELECT * FROM oggetto WHERE id = 1");
    // quello che viaggia e' del Surface, perche' e' piu' recente...
    expect(o.titolo).toBe("Tex corretto sul Surface");
    expect(o.recipiente_id).toBe(2);
    expect(o.aggiornato_il).toBe("2099-01-01T00:00:00.000Z");
    // ...quello che non viaggia resta com'era
    expect(o.prezzo_finale).toBe(9.9);
    expect(o.stato_prima).toBe("in_vendita");
  });

  it("una colonna che viaggia ma manca nel pacco torna al default, come prima",
     async () => {
    await posta("/api/oggetto/1/correggi", { note: "una nota" });
    // il pacco non porta 'note': con INSERT OR REPLACE diventava NULL, e
    // l'upsert deve fare lo stesso (excluded.note e' il default)
    await dalSurface({ oggetto: [oggettoDelSurface()] });
    expect((await riga("SELECT note FROM oggetto WHERE id = 1")).note).toBeNull();
  });

  it("una riga piu' vecchia continua a perdere, e non tocca niente", async () => {
    await posta("/api/oggetto/1/venduto", { importo: 9.9 });
    const esito = await dalSurface({ oggetto: [oggettoDelSurface(
      { aggiornato_il: "2026-01-01T00:00:00.000Z" })] });
    expect(esito.applicate.ignorate).toBe(1);
    const o = await riga("SELECT titolo, prezzo_finale FROM oggetto WHERE id = 1");
    expect(o.titolo).toContain("Tex n.213");
    expect(o.prezzo_finale).toBe(9.9);
  });

  it("il legame oggetto-annuncio si aggiorna sulla sua chiave doppia", async () => {
    await conAnnuncio(7);
    await dalSurface({ oggetto_annuncio: [{ oggetto_id: 1, annuncio_id: 7,
      aggiornato_il: "2099-01-01T00:00:00.000Z" }] });
    const { results } = await env.DB.prepare(
      "SELECT aggiornato_il FROM oggetto_annuncio WHERE oggetto_id = 1").all<any>();
    expect(results).toEqual([{ aggiornato_il: "2099-01-01T00:00:00.000Z" }]);
  });

  it("una riga nuova si inserisce come sempre", async () => {
    await dalSurface({ oggetto: [oggettoDelSurface({ id: 42, titolo: "nuovo" })] });
    const o = await riga("SELECT titolo, prezzo_finale, stato_prima FROM oggetto"
      + " WHERE id = 42");
    expect(o).toEqual({ titolo: "nuovo", prezzo_finale: null, stato_prima: null });
  });
});

// --------------------------------------------------------------------------
// P: la scheda
// --------------------------------------------------------------------------

describe("la scheda per l'app", () => {
  it("gli annunci portano titolo e incasso", async () => {
    await conAnnuncio(7);
    await posta("/api/oggetto/1/venduto", { importo: 3.2 });
    const s = await json("/api/oggetto/1");
    expect(s.annunci[0]).toMatchObject({ id: 7, titolo: "Tex sul vinted",
                                         prezzo: 4.5, prezzo_finale: 3.2 });
    expect(s.oggetto).toHaveProperty("prezzo_finale");
  });
});
