/**
 * L'altra meta' della sincronizzazione a due vie (D53).
 *
 * La regola e' la stessa scritta in inventario/sincronia.py, e va tenuta
 * la stessa da tutte e due le parti: **vince la modifica piu' recente**,
 * e a parita' esatta vince il cloud. Qui "vince il cloud" vuol dire che
 * una riga che arriva dal Surface con lo STESSO 'aggiornato_il' della
 * nostra non si applica.
 *
 * L'ordine dentro un giro conta: si calcola prima cosa mandare indietro
 * (le righe cambiate qui dopo 'da') e poi si applica cio' che e'
 * arrivato, se no si rispedirebbe al mittente quello che ha appena
 * mandato lui.
 */
import { adesso, type Env } from "./sicurezza";

export const TABELLE = ["recipiente", "annuncio", "oggetto",
                        "oggetto_annuncio", "foto"] as const;
export type Tabella = typeof TABELLE[number];

/** Le colonne che viaggiano. Identiche a sincronia.COLONNE sul Surface. */
export const COLONNE: Record<Tabella, string[]> = {
  // pos_* e dim_* sono la stanza (metri): la scena sul telefono si
  // disegna da qui. NULL per chi nella stanza non ci sta.
  recipiente: ["id", "numero", "nome", "descrizione", "tipo", "gruppo",
               "pos_x", "pos_y", "pos_z", "dim_x", "dim_y", "dim_z",
               "forma", "aggiornato_il"],
  annuncio: ["id", "piattaforma", "id_esterno", "url", "titolo", "prezzo",
             "prezzo_finale", "valuta", "stato", "origine", "visto_il",
             "venduto_il", "sparita_il", "aggiornato_il"],
  // 'quantita' NON viaggia piu' (D58): la quantita' non esiste piu', e
  // un Surface con la versione vecchia che la manda la vede ignorata.
  oggetto: ["id", "titolo", "recipiente_id", "stato", "lotti",
            "e_lego", "note", "creato_il", "assorbito_il", "cestinato_il",
            "stato_manuale", "aggiornato_il"],
  oggetto_annuncio: ["oggetto_id", "annuncio_id", "aggiornato_il"],
  foto: ["id", "tipo", "percorso", "hash", "annuncio_id", "recipiente_id",
         "oggetto_id", "ordine", "aggiornato_il"],
};

const CHIAVI: Partial<Record<Tabella, string[]>> = {
  oggetto_annuncio: ["oggetto_id", "annuncio_id"],
};

function chiaviDi(tabella: Tabella): string[] {
  return CHIAVI[tabella] ?? ["id"];
}

function chiaveDi(tabella: Tabella, riga: Record<string, unknown>): string {
  return chiaviDi(tabella).map((c) => String(riga[c])).join("-");
}

export interface Pacco {
  da?: string | null;
  righe?: Partial<Record<Tabella, Record<string, unknown>[]>>;
  cancellazioni?: { tabella: string; riga_id: string; cancellato_il: string }[];
}

export async function scambia(env: Env, pacco: Pacco) {
  const ora = adesso();
  const da = pacco.da ?? null;

  // 1. cosa mandiamo indietro: calcolato PRIMA di applicare, o
  //    rispediremmo al Surface le righe che ha appena mandato lui
  const righe: Record<string, unknown[]> = {};
  for (const tabella of TABELLE) {
    const colonne = COLONNE[tabella].join(", ");
    const query = da
      ? env.DB.prepare(`SELECT ${colonne} FROM ${tabella} WHERE aggiornato_il > ?`)
          .bind(da)
      : env.DB.prepare(`SELECT ${colonne} FROM ${tabella}`);
    righe[tabella] = (await query.all()).results;
  }
  const tombe = da
    ? await env.DB.prepare(
        "SELECT tabella, riga_id, cancellato_il FROM cancellazione"
        + " WHERE cancellato_il > ?").bind(da).all()
    : await env.DB.prepare(
        "SELECT tabella, riga_id, cancellato_il FROM cancellazione").all();

  // 2. cosa applichiamo
  let conteggi: Awaited<ReturnType<typeof applica>>;
  try {
    conteggi = await applica(env, pacco);
  } catch (e) {
    // un giro fallito a meta' puo' aver gia' applicato dei blocchi (vedi
    // 'applica'), e al giro dopo quelle righe risulterebbero "ignorate":
    // per lo specchio del telefono vanno segnate adesso, o non le vedra'
    // mai. Se anche questo fallisce, conta l'errore vero.
    await segnaScambio(env).catch(() => {});
    throw e;
  }
  if (conteggi.scritte + conteggi.cancellate > 0) await segnaScambio(env);

  return {
    adesso: ora,
    righe,
    cancellazioni: tombe.results,
    applicate: conteggi,
  };
}

/**
 * L'ultimo giro col Surface che ha cambiato qualcosa.
 *
 * Le righe che arrivano dal Surface tengono il LORO 'aggiornato_il' (e'
 * la regola della fusione), che spesso e' piu' vecchio del punto a cui
 * e' arrivato il telefono: con il solo "aggiornato_il > da" lo specchio
 * del telefono non le vedrebbe mai. Quindi, dopo un giro che ha scritto
 * o cancellato, il prossimo specchio si rifa' tutto da capo.
 *
 * L'istante si prende DOPO aver applicato, non all'inizio del giro: uno
 * specchio letto mentre il giro era ancora in corso ha un 'adesso' piu'
 * vecchio di questo, e quindi al prossimo giro ricomincia da capo.
 */
async function segnaScambio(env: Env): Promise<void> {
  await env.DB.prepare(
    "INSERT OR REPLACE INTO stato (chiave, valore) VALUES ('ultimo_scambio', ?)")
    .bind(adesso()).run();
}

// --------------------------------------------------------------------------
// lo specchio del telefono
// --------------------------------------------------------------------------

/**
 * Le colonne che il telefono si tiene in tasca. Quelle della
 * sincronizzazione, piu' l'incasso delle vendite senza annuncio; delle
 * foto solo quanto serve a mostrarle (le chiede poi a /m/<id>.jpg):
 * 'percorso' e 'hash' parlano del disco del Surface, e al telefono non
 * dicono niente.
 */
export const COLONNE_SPECCHIO: Record<Tabella, string[]> = {
  recipiente: COLONNE.recipiente,
  oggetto: [...COLONNE.oggetto, "prezzo_finale"],
  annuncio: COLONNE.annuncio,
  oggetto_annuncio: COLONNE.oggetto_annuncio,
  foto: ["id", "annuncio_id", "recipiente_id", "oggetto_id", "ordine",
         "aggiornato_il"],
};

/**
 * Lo specchio per l'app del telefono, che lavora anche senza rete: tutto
 * la prima volta, poi solo cio' che e' cambiato dopo 'da'.
 *
 * 'da' e' l'"adesso" della risposta precedente, che il telefono
 * rimanda indietro. Se manca, non si capisce, o c'e' stato un giro col
 * Surface dopo di lui (vedi 'segnaScambio'), si rimanda tutto e
 * 'completo' dice al telefono di buttare quello che ha e ripartire.
 *
 * 'adesso' si prende PRIMA di leggere: una riga scritta durante la
 * lettura ha un istante successivo e arrivera' al giro dopo, invece di
 * cadere nel mezzo. Resta un caso solo: una scrittura che ha preso il
 * suo istante prima di questo 'adesso' ma e' finita dopo la lettura.
 * Dura qualche millisecondo; il telefono lo copre chiedendo da un po'
 * prima (qualche minuto) dell'ultimo 'adesso' — rileggere una riga gia'
 * vista non costa niente, perderne una si'.
 */
export async function specchio(env: Env, daTesto: string | null) {
  const ora = adesso();
  const istante = daTesto ? Date.parse(daTesto) : NaN;
  // il confronto e' fra stringhe: un "2026-09-01" senza ore ordinerebbe
  // diverso da "2026-09-01T00:00:00.000Z", quindi si riscrive sempre
  // nello stesso formato di 'adesso'
  let da: string | null = Number.isFinite(istante)
    ? new Date(istante).toISOString() : null;
  if (da) {
    const ultimo = await env.DB.prepare(
      "SELECT valore FROM stato WHERE chiave = 'ultimo_scambio'")
      .first<{ valore: string }>();
    if (ultimo && ultimo.valore > da) da = null;
  }

  // una lettura sola per tutte le tabelle: un batch e' un viaggio
  const letture = TABELLE.map((tabella) => {
    const colonne = COLONNE_SPECCHIO[tabella].join(", ");
    return da
      ? env.DB.prepare(`SELECT ${colonne} FROM ${tabella} WHERE aggiornato_il > ?`)
          .bind(da)
      : env.DB.prepare(`SELECT ${colonne} FROM ${tabella}`);
  });
  if (da) {
    letture.push(env.DB.prepare(
      "SELECT tabella, riga_id, cancellato_il FROM cancellazione"
      + " WHERE cancellato_il > ?").bind(da));
  }
  const esiti = await env.DB.batch(letture);

  const righe = {} as Record<Tabella, unknown[]>;
  TABELLE.forEach((tabella, i) => { righe[tabella] = esiti[i].results; });
  return {
    adesso: ora,
    completo: da === null,
    righe,
    // da capo le lapidi non servono: quello che manca, manca
    cancellazioni: da ? esiti[TABELLE.length].results : [],
  };
}

/**
 * Quando e' stata toccata l'ultima volta ogni riga, e ogni lapide.
 *
 * Si legge tutto in blocco PRIMA del ciclo, una query per tabella, e non
 * una coppia di query per ogni riga in arrivo: Cloudflare conta ogni
 * query D1 come sottorichiesta e ne concede un migliaio per invocazione,
 * mentre il primo giro porta quasi ventimila righe. Le risposte sono due
 * sole colonne per riga, quindi in memoria ci stanno comode.
 *
 * Non cambia il comportamento: anche prima le letture vedevano lo stato
 * di partenza, perche' le scritture di questo giro finiscono tutte nei
 * 'passi', eseguiti in fondo.
 */
async function statoDiPartenza(env: Env, pacco: Pacco) {
  const lapidi = new Map<string, string>();
  const tombe = await env.DB.prepare(
    "SELECT tabella, riga_id, cancellato_il FROM cancellazione").all<
      { tabella: string; riga_id: string; cancellato_il: string }>();
  for (const t of tombe.results) lapidi.set(`${t.tabella}|${t.riga_id}`, t.cancellato_il);

  // solo le tabelle che questo giro tocca davvero: se il pacco porta
  // soltanto foto non c'e' motivo di rileggere tutti gli annunci
  const toccate = new Set<Tabella>();
  for (const tabella of TABELLE) {
    if ((pacco.righe?.[tabella] ?? []).length) toccate.add(tabella);
  }
  for (const tomba of pacco.cancellazioni ?? []) {
    if (TABELLE.includes(tomba.tabella as Tabella)) toccate.add(tomba.tabella as Tabella);
  }

  const quando = new Map<string, string>();
  for (const tabella of toccate) {
    const chiavi = chiaviDi(tabella);
    const righe = await env.DB.prepare(
      `SELECT ${chiavi.join(", ")}, aggiornato_il FROM ${tabella}`)
      .all<Record<string, unknown>>();
    for (const riga of righe.results) {
      quando.set(`${tabella}|${chiaveDi(tabella, riga)}`,
                 String(riga.aggiornato_il ?? ""));
    }
  }
  return { lapidi, quando };
}

/**
 * Come si scrive una riga che arriva dal Surface sopra quella che c'e'.
 *
 * Prima era INSERT OR REPLACE, che in SQLite vuol dire "cancella la riga
 * e rifalla": le colonne che NON viaggiano (quelle solo del cloud,
 * come oggetto.prezzo_finale e oggetto.stato_prima) tornavano NULL
 * appena il Surface mandava una versione piu' recente dell'oggetto, e
 * l'incasso di una vendita senza annuncio spariva senza lasciare
 * traccia.
 *
 * Ora si aggiornano solo le colonne di COLONNE, e tutte: anche quelle
 * che il pacco non porta prendono 'excluded.<col>', cioe' il valore che
 * avrebbe avuto la riga nuova (il default), esattamente come prima. Per
 * cio' che viaggia non cambia niente; quello che non viaggia resta.
 */
function sopraLaVecchia(tabella: Tabella): string {
  const chiavi = chiaviDi(tabella);
  const altre = COLONNE[tabella].filter((c) => !chiavi.includes(c));
  return ` ON CONFLICT(${chiavi.join(", ")}) DO UPDATE SET `
    + altre.map((c) => `${c} = excluded.${c}`).join(", ");
}

export async function applica(env: Env, pacco: Pacco) {
  const conteggi = { scritte: 0, ignorate: 0, cancellate: 0 };
  const passi: D1PreparedStatement[] = [];
  const { lapidi, quando } = await statoDiPartenza(env, pacco);

  // prima le cancellazioni: una riga cancellata di la' e rifatta di qua
  // dopo deve poter sopravvivere, e il modo piu' semplice e' cancellare
  // per primo e lasciare che la riga piu' recente si reinserisca
  const miniature_da_togliere: string[] = [];
  for (const tomba of pacco.cancellazioni ?? []) {
    const tabella = tomba.tabella as Tabella;
    if (!TABELLE.includes(tabella)) continue;
    const colonne = chiaviDi(tabella);
    const valori = colonne.length > 1
      ? String(tomba.riga_id).split("-") : [String(tomba.riga_id)];
    const dove = colonne.map((c) => `${c} = ?`).join(" AND ");
    const nostra = quando.get(`${tabella}|${String(tomba.riga_id)}`);
    if (nostra !== undefined && nostra > tomba.cancellato_il) {
      conteggi.ignorate++;
      continue;   // qui e' stata toccata dopo: vince la modifica piu' recente
    }
    if (nostra !== undefined) {
      passi.push(env.DB.prepare(`DELETE FROM ${tabella} WHERE ${dove}`)
        .bind(...valori));
      conteggi.cancellate++;
      /* e il file, non solo la riga. La miniatura di una foto vive nel
         magazzino, non nel database: cancellando solo la riga resterebbe
         li' per sempre, senza piu' niente che la nomini e senza modo di
         accorgersene. Succede quando si elimina per sempre dal cestino
         sul Surface: qui arriva solo la lapide. */
      if (tabella === "foto") miniature_da_togliere.push(String(valori[0]));
    }
    passi.push(env.DB.prepare(
      "INSERT OR REPLACE INTO cancellazione (tabella, riga_id, cancellato_il)"
      + " VALUES (?, ?, ?)").bind(tabella, String(tomba.riga_id),
                                  tomba.cancellato_il));
  }

  for (const tabella of TABELLE) {
    for (const riga of pacco.righe?.[tabella] ?? []) {
      const suo = String(riga.aggiornato_il ?? "");
      const chiave = chiaveDi(tabella, riga);

      const sepolta = lapidi.get(`${tabella}|${chiave}`);
      if (sepolta !== undefined && sepolta > suo) {
        conteggi.ignorate++;    // cancellata qui dopo: non deve risorgere
        continue;
      }

      const nostra = quando.get(`${tabella}|${chiave}`);
      // '>=' e non '>': a parita' esatta vince il cloud, cioe' noi
      if (nostra !== undefined && nostra >= suo) {
        conteggi.ignorate++;
        continue;
      }

      const presenti = COLONNE[tabella].filter((c) => c in riga);
      passi.push(env.DB.prepare(
        `INSERT INTO ${tabella} (${presenti.join(", ")})`
        + ` VALUES (${presenti.map(() => "?").join(", ")})`
        + sopraLaVecchia(tabella))
        .bind(...presenti.map((c) => riga[c] ?? null)));
      passi.push(env.DB.prepare(
        "DELETE FROM cancellazione WHERE tabella = ? AND riga_id = ?")
        .bind(tabella, chiave));
      conteggi.scritte++;
    }
  }

  // D1 esegue ogni batch come una transazione, ma il piano gratuito ne
  // accetta al massimo 1.000 istruzioni per volta: il primo giro ne ha
  // decine di migliaia, quindi si spezza. Se un blocco non passa, quelli
  // prima restano applicati — ed e' innocuo, perche' il Surface fa
  // avanzare il suo punto di partenza solo a giro finito e al giro dopo
  // rimanda tutto: riapplicare le stesse righe da' lo stesso risultato.
  for (let i = 0; i < passi.length; i += 500) {
    await env.DB.batch(passi.slice(i, i + 500));
  }
  /* Le miniature delle foto cancellate: via anche dal magazzino, dopo
     che le righe se ne sono andate davvero. Se una di queste fallisce
     non e' un motivo per far fallire il giro — il file resta li' e lo
     si ritrovera', mentre i dati sono gia' a posto. */
  for (const id of miniature_da_togliere) {
    try { await env.MINIATURE.delete(`m/${id}.jpg`); } catch (e) { /* al prossimo giro */ }
  }
  return conteggi;
}
