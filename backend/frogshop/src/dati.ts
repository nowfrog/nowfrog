/**
 * Le domande che si fanno dal telefono, e le cinque cose che si possono
 * cambiare (D55): cerca, sposta, correggi, segna venduto, aggiungi.
 *
 * Ogni scrittura aggiorna 'aggiornato_il' con l'istante di adesso: e'
 * quello che la fa vincere alla prossima sincronizzazione, ed e' l'unica
 * ragione per cui il Surface sapra' mai che l'hai toccata.
 */
import { adesso, type Env } from "./sicurezza";

/**
 * Gli id creati QUI partono da un milione. Sul Surface gli oggetti sono
 * tremila e le foto novemila, e crescono di qualche unita' al giorno: uno
 * spazio di numeri separato e' il modo piu' semplice — e senza stato — di
 * essere certi che due righe nate ai due capi non prendano mai lo stesso
 * id, cosa che le farebbe fondere in silenzio alla sincronizzazione.
 */
export const PRIMO_ID_CLOUD = 1_000_000;

/** Le sole tabelle che hanno un contatore (migrazione 0004). Il nome
 *  finisce dentro l'SQL: per questo e' un elenco chiuso e non una stringa. */
export type TabellaConId = "oggetto" | "annuncio" | "foto";

/**
 * Un id nuovo, preso dal contatore in UNA istruzione sola.
 *
 * Il vecchio MAX(id) + 1 leggeva e poi scriveva: due richieste insieme
 * (il telefono che ritenta mentre la prima e' ancora in volo) prendevano
 * lo stesso numero, e per le foto la seconda riscriveva su R2 la
 * miniatura della prima. In piu' un id cancellato tornava libero, e
 * l'oggetto nuovo ereditava la pietra tombale del vecchio: alla prima
 * sincronizzazione il Surface lo seppelliva. Il contatore va solo avanti.
 *
 * Il MAX dentro l'UPDATE non e' una seconda verita': copre i minuti fra
 * la migrazione e il deploy, quando il Worker vecchio crea ancora righe
 * col suo metodo e il contatore non lo sa. Su una chiave primaria costa
 * una discesa nell'indice, non una lettura della tabella.
 *
 * Senza la riga (migrazione non ancora applicata) si torna al metodo
 * vecchio: meglio un id come prima che un articolo che non nasce.
 */
export async function nuovoId(env: Env, tabella: TabellaConId): Promise<number> {
  try {
    const riga = await env.DB.prepare(
      "UPDATE contatore SET prossimo = max(prossimo,"
      + ` (SELECT COALESCE(MAX(id), 0) + 1 FROM ${tabella})) + 1`
      + " WHERE tabella = ? RETURNING prossimo - 1 AS id")
      .bind(tabella).first<{ id: number }>();
    if (riga && typeof riga.id === "number") return riga.id;
  } catch {
    // la tabella 'contatore' non c'e' ancora: si scende al metodo vecchio
  }
  const riga = await env.DB.prepare(
    `SELECT COALESCE(MAX(id), ${PRIMO_ID_CLOUD - 1}) AS massimo FROM ${tabella}`
    + ` WHERE id >= ${PRIMO_ID_CLOUD}`).first<{ massimo: number }>();
  return (riga?.massimo ?? PRIMO_ID_CLOUD - 1) + 1;
}

/**
 * Un "no" da dire a chi ha chiesto, con le sue parole e il suo codice.
 *
 * Il router traduce ogni altro errore in un muto "richiesta non riuscita"
 * (fuori non deve uscire com'e' fatto il server), e cosi' anche i
 * messaggi pensati per l'utente — "serve un titolo", "link non
 * riconosciuto" — sparivano, e un oggetto inesistente sembrava una
 * richiesta rotta. Questi invece escono come sono: li scriviamo noi, e
 * non raccontano niente del server.
 */
export class Rifiuto extends Error {
  stato: number;
  constructor(messaggio: string, stato = 400) {
    super(messaggio);
    this.name = "Rifiuto";
    this.stato = stato;
  }
}

/**
 * L'oggetto c'e'? Se no, 404. Prima un id sbagliato passava in silenzio:
 * l'UPDATE non toccava niente e la risposta diceva "fatto", e il
 * telefono — che lavora anche offline, con id che possono essere vecchi
 * — credeva di aver venduto una cosa che il server non aveva mai visto.
 */
async function deveEsistere(env: Env, id: number) {
  const riga = await env.DB.prepare(
    "SELECT id, titolo, stato, cestinato_il FROM oggetto WHERE id = ?")
    .bind(id).first<{ id: number; titolo: string; stato: string;
                      cestinato_il: string | null }>();
  if (!riga) throw new Rifiuto("oggetto non trovato", 404);
  return riga;
}

/**
 * Un importo in euro come lo accettiamo: un numero vero, non negativo,
 * sotto il milione, arrotondato al centesimo. NaN e Infinity non sono
 * prezzi, e una stringa finita in una colonna REAL ordina a caso.
 */
export function importoValido(valore: unknown, nome = "importo"): number {
  if (typeof valore !== "number" || !Number.isFinite(valore)
      || valore < 0 || valore > 1_000_000) {
    throw new Rifiuto(`${nome} non valido`, 400);
  }
  return Math.round(valore * 100) / 100;
}

export interface Riepilogo {
  oggetti: number;
  recipienti: number;
  cestino: number;
}

export async function riepilogo(env: Env): Promise<Riepilogo> {
  const [oggetti, recipienti, cestino] = await env.DB.batch<{ n: number }>([
    env.DB.prepare("SELECT count(*) AS n FROM oggetto"
      + " WHERE assorbito_il IS NULL AND cestinato_il IS NULL"),
    env.DB.prepare("SELECT count(*) AS n FROM recipiente"),
    env.DB.prepare("SELECT count(*) AS n FROM oggetto WHERE cestinato_il IS NOT NULL"),
  ]);
  return {
    oggetti: oggetti.results[0]?.n ?? 0,
    recipienti: recipienti.results[0]?.n ?? 0,
    cestino: cestino.results[0]?.n ?? 0,
  };
}

export async function recipienti(env: Env) {
  const { results } = await env.DB.prepare(
    // IL NUMERINO CONTA ANCHE IL CESTINO. Una cosa venduta in attesa di
    // spedizione e' ancora dentro la scatola: dire 12 dove ce ne sono 13
    // manda a cercare a vuoto. Il conteggio della merce viva sta nel
    // riepilogo in cima, insieme a quello del cestino. Identico al
    // Surface ('_conteggi' in inventario/stanza.py).
    "SELECT r.id, r.numero, r.nome, r.gruppo,"
    + " (SELECT count(*) FROM oggetto o WHERE o.recipiente_id = r.id"
    + "  AND o.assorbito_il IS NULL) AS quanti"
    + " FROM recipiente r ORDER BY length(r.numero), r.numero").all();
  return results;
}

/**
 * Le misure della stanza, in metri: le stesse di inventario/stanza.py.
 * Sono un fatto fisico del magazzino, non un dato che cambia da solo,
 * quindi stanno scritte e non calcolate dai recipienti (il pavimento si
 * deve vedere anche dove non c'e' niente appoggiato).
 */
export const STANZA = { larghezza: 5.25, altezza: 2.28, profondita: 7.69 };

/**
 * La stanza per il telefono: dove sta ogni contenitore numerato.
 *
 * Solo lettura, e nient'altro: niente foto, niente oggetti dentro. Serve
 * a rispondere alla domanda "il 23 dov'e'?" quando si e' davanti allo
 * scaffale. Chi non ha una posizione (Mansarda, Su ordinazione, ...)
 * esce lo stesso, in fondo, e il telefono lo elenca a parte.
 */
export async function stanza(env: Env) {
  const { results } = await env.DB.prepare(
    "SELECT r.id, r.numero, r.nome, r.gruppo,"
    + " r.pos_x, r.pos_y, r.pos_z, r.dim_x, r.dim_y, r.dim_z, r.forma,"
    // conta anche il cestino, vedi 'recipienti' qui sopra
    + " (SELECT count(*) FROM oggetto o WHERE o.recipiente_id = r.id"
    + "  AND o.assorbito_il IS NULL) AS quanti"
    + " FROM recipiente r"
    + " ORDER BY (r.pos_x IS NULL), length(r.numero), r.numero").all();
  return { misure: STANZA, recipienti: results };
}

/** La riga di un oggetto come la mostra la lista: titolo, dove sta, foto. */
const SELEZIONE_LISTA =
  "SELECT o.id, o.titolo, o.stato, o.cestinato_il,"
  + " r.numero AS recipiente_numero, r.nome AS recipiente_nome,"
  + " (SELECT f.id FROM foto f WHERE f.oggetto_id = o.id"
  + "  ORDER BY f.ordine, f.id LIMIT 1) AS foto_id,"
  + " (SELECT f2.id FROM foto f2 JOIN oggetto_annuncio oa2 ON oa2.annuncio_id = f2.annuncio_id"
  + "  WHERE oa2.oggetto_id = o.id ORDER BY f2.ordine, f2.id LIMIT 1) AS foto_annuncio_id"
  + " FROM oggetto o LEFT JOIN recipiente r ON r.id = o.recipiente_id";

function conMiniatura(righe: Record<string, unknown>[]) {
  return righe.map((r) => {
    const foto = r.foto_id ?? r.foto_annuncio_id;
    delete r.foto_annuncio_id;
    return { ...r, foto_id: foto ?? null };
  });
}

/**
 * La ricerca: la domanda operativa del progetto ("dove sta questo?").
 * Cerca nel titolo dell'oggetto e in quello dei suoi annunci, perche' un
 * articolo si ricorda spesso col nome con cui e' in vendita.
 */
/*
 * CHI E' NEL CESTINO SI VEDE, qui come sul Surface. Finche' non si svuota
 * il cestino la roba sta fisicamente dove stava — venduta e in attesa di
 * spedizione, o buttata e non ancora portata via — e il telefono serve
 * proprio ad andarla a prendere. La riga porta 'cestinato_il', e la
 * pagina lo scrive accanto al titolo: i bottoni, li', sono altri.
 */
export async function cerca(env: Env, testo: string, limite = 40) {
  // '%' e '_' sono jolly per LIKE: "100%" o "set_lego" cercavano
  // tutt'altro, e un '%' da solo restituiva mezzo magazzino. Si
  // proteggono con '\', e si protegge anche '\' stesso.
  const pulito = testo.trim().toLowerCase().replace(/[\\%_]/g, "\\$&");
  const chiave = `%${pulito}%`;
  const { results } = await env.DB.prepare(
    SELEZIONE_LISTA
    + " WHERE o.assorbito_il IS NULL"
    + " AND (lower(o.titolo) LIKE ?1 ESCAPE '\\' OR EXISTS ("
    + "   SELECT 1 FROM oggetto_annuncio oa JOIN annuncio a ON a.id = oa.annuncio_id"
    + "   WHERE oa.oggetto_id = o.id AND lower(a.titolo) LIKE ?1 ESCAPE '\\'))"
    + " ORDER BY (o.recipiente_id IS NULL), o.titolo LIMIT ?2")
    .bind(chiave, limite).all();
  return conMiniatura(results as Record<string, unknown>[]);
}

export async function nelRecipiente(env: Env, recipienteId: number, limite = 200) {
  const { results } = await env.DB.prepare(
    SELEZIONE_LISTA
    + " WHERE o.recipiente_id = ? AND o.assorbito_il IS NULL"
    + " ORDER BY o.titolo LIMIT ?")
    .bind(recipienteId, limite).all();
  return conMiniatura(results as Record<string, unknown>[]);
}

export async function cestino(env: Env) {
  const { results } = await env.DB.prepare(
    SELEZIONE_LISTA + " WHERE o.cestinato_il IS NOT NULL"
    + " ORDER BY o.cestinato_il DESC LIMIT 200").all();
  return conMiniatura(results as Record<string, unknown>[]);
}

export async function scheda(env: Env, id: number) {
  const oggetto = await env.DB.prepare(
    "SELECT o.*, r.numero AS recipiente_numero, r.nome AS recipiente_nome"
    + " FROM oggetto o LEFT JOIN recipiente r ON r.id = o.recipiente_id"
    + " WHERE o.id = ?").bind(id).first();
  if (!oggetto) return null;
  // LA QUANTITA' NON ESISTE PIU' (D58). Un oggetto e' UNA cosa: due
  // pezzi identici sono due oggetti, uno per annuncio. Con un numero
  // sulla stessa riga "venduto" non sapeva quale dei due si era venduto
  // e portava nel cestino anche quello rimasto in casa. La colonna in D1
  // resta, ferma: per i LEGO conteneva i pezzi del lotto.
  delete (oggetto as Record<string, unknown>).quantita;

  const [foto, annunci] = await env.DB.batch([
    // l'ordine conta: la prima foto e' quella che si vede grande, e
    // 'UNION' da solo non promette nessun ordine
    env.DB.prepare(
      "SELECT id FROM ("
      + "  SELECT id, ordine FROM foto WHERE oggetto_id = ?1"
      + "  UNION SELECT f.id, f.ordine FROM foto f JOIN oggetto_annuncio oa"
      + "   ON oa.annuncio_id = f.annuncio_id WHERE oa.oggetto_id = ?1"
      + ") ORDER BY ordine, id LIMIT 12").bind(id),
    // titolo e prezzo_finale servono all'app: il titolo dell'inserzione
    // non e' sempre quello dell'oggetto, e l'incasso va mostrato accanto
    // al prezzo chiesto. La pagina web li riceve e li ignora.
    env.DB.prepare(
      "SELECT a.id, a.piattaforma, a.url, a.titolo, a.prezzo, a.prezzo_finale,"
      + " a.valuta, a.stato"
      + " FROM annuncio a JOIN oggetto_annuncio oa ON oa.annuncio_id = a.id"
      + " WHERE oa.oggetto_id = ?").bind(id),
  ]);
  return { oggetto, foto: foto.results, annunci: annunci.results };
}

// --------------------------------------------------------------------------
// le modifiche
// --------------------------------------------------------------------------

export async function sposta(env: Env, id: number, recipienteId: number | null) {
  await deveEsistere(env, id);
  // un recipiente che non c'e' non e' un posto: senza questo l'oggetto
  // finiva "dentro" un numero che nessuna lista mostra, cioe' sparito
  if (recipienteId !== null) {
    const r = Number.isSafeInteger(recipienteId)
      ? await env.DB.prepare("SELECT id FROM recipiente WHERE id = ?")
          .bind(recipienteId).first()
      : null;
    if (!r) throw new Rifiuto("recipiente non trovato", 400);
  }
  await env.DB.prepare(
    "UPDATE oggetto SET recipiente_id = ?, aggiornato_il = ? WHERE id = ?")
    .bind(recipienteId, adesso(), id).run();
}

/** Quello che si puo' correggere: il nome, le note, o tutti e due. */
export interface Correzione {
  titolo?: unknown;
  note?: unknown;
}

/**
 * Cambia il nome e/o le note. La quantita' non c'e' piu' (vedi 'scheda'):
 * chi la manda la vede ignorata. Una stringa sola e' il vecchio modo di
 * chiamarla, col solo titolo.
 *
 * Le note vuote diventano NULL e non "": per il Surface sono la stessa
 * cosa, ma una stringa vuota sembrerebbe una nota scritta.
 */
export async function correggi(env: Env, id: number, modifiche: Correzione | string) {
  const m: Correzione = typeof modifiche === "string"
    ? { titolo: modifiche } : (modifiche ?? {});
  const campi: string[] = [];
  const valori: unknown[] = [];
  if (m.titolo !== undefined) {
    const titolo = typeof m.titolo === "string" ? m.titolo.trim() : "";
    if (!titolo) throw new Rifiuto("serve un titolo", 400);
    campi.push("titolo = ?");
    valori.push(titolo);
  }
  if (m.note !== undefined) {
    if (m.note !== null && typeof m.note !== "string") {
      throw new Rifiuto("le note devono essere testo", 400);
    }
    campi.push("note = ?");
    valori.push(m.note === null ? null : (m.note.trim() || null));
  }
  if (!campi.length) throw new Rifiuto("niente da correggere", 400);

  const esito = await env.DB.prepare(
    `UPDATE oggetto SET ${campi.join(", ")}, aggiornato_il = ? WHERE id = ?`)
    .bind(...valori, adesso(), id).run();
  if (!esito.meta.changes) throw new Rifiuto("oggetto non trovato", 404);
}

/**
 * "Venduto" non cancella niente: mette l'oggetto nel cestino (D24). La
 * cancellazione definitiva e' un secondo gesto, con doppia conferma —
 * perche' cancellare per sbaglio significa perdere posizione, foto e
 * modello 3D, cose che non si ricostruiscono.
 *
 * 'stato_manuale = 1' e' D24-bis: da qui in poi nessun import sul Surface
 * potra' rimettere questo oggetto in vendita da solo.
 */
export async function segnaVenduto(env: Env, id: number,
                                   importo?: number | null,
                                   annuncioId?: number | null) {
  // CHI E' GIA' VENDUTO NON SI RIVENDE. Il doppio tocco sul bottone
  // succede (il 05/11/2026 due carte sono finite nel diario del Surface
  // due volte a mezzo secondo di distanza, e le statistiche contavano 12
  // vendite su 10 carte). Qui il diario non c'e', ma 'cestinato_il' E'
  // il momento della vendita che la sincronizzazione porta di la':
  // riscriverlo sposterebbe in avanti una vendita gia' annotata. Non e'
  // un errore da mostrare — chi ha cliccato due volte voleva vendere una
  // volta — quindi si torna indietro in silenzio. Dopo un ripristino lo
  // stato non e' piu' 'venduto' e una vendita vera passa di nuovo.
  // Stessa regola di inventario/cestino.py.
  //
  // QUI NON si applica la regola dei recipienti SENZA SCORTA (D62), e non
  // e' una dimenticanza. Sul Surface vendere un "On demand" non lo cestina,
  // perche' nella scatola non c'era un pezzo ma la possibilita' di
  // stamparne uno. Di qua pero' il diario non esiste: la vendita e'
  // raccontata proprio da 'cestinato_il', che la sincronizzazione legge
  // per scrivere l'evento di la'. Non cestinare, qui, vorrebbe dire
  // perdere la vendita per strada. Quindi il telefono cestina sempre, e a
  // rimettere a posto l'oggetto ci pensa 'sincronia._rimetti_se_senza_scorta'
  // dopo aver annotato l'evento. Non "correggere" aggiungendo qui la
  // regola: si perderebbero le vendite fatte dal telefono.
  const gia = await deveEsistere(env, id);
  if (gia.cestinato_il && gia.stato === "venduto") return;

  const ora = adesso();
  const passi: D1PreparedStatement[] = [];
  // l'incasso di una vendita SENZA annuncio (al mercatino, a mano): vedi
  // sotto. NULL = non toccare quello che c'e'.
  let incassoOggetto: number | null = null;

  // L'IMPORTO CONCORDATO (v12). 'prezzo' e' quello chiesto
  // nell'inserzione; questo e' quello spuntato, e lo sa solo chi vende.
  // Finisce su 'annuncio.prezzo_finale', che viaggia: il diario sta solo
  // sul Surface, ma lo scrive 'sincronia.applica' leggendo questo numero.
  if (importo !== undefined && importo !== null) {
    const valore = importoValido(importo);
    const legami = await env.DB.prepare(
      "SELECT annuncio_id FROM oggetto_annuncio WHERE oggetto_id = ?")
      .bind(id).all<{ annuncio_id: number }>();
    const suoi = legami.results.map((l) => l.annuncio_id);
    // con piu' annunci sullo stesso oggetto (lo stesso articolo su due
    // piattaforme) indovinare scriverebbe l'incasso su quello sbagliato
    const scelto = annuncioId ?? (suoi.length === 1 ? suoi[0] : null);
    if (scelto !== null && !suoi.includes(scelto)) {
      throw new Rifiuto("quell'annuncio non e' di questo oggetto", 400);
    }
    if (scelto === null && suoi.length > 1) {
      throw new Rifiuto("dimmi su quale annuncio e' avvenuta la vendita", 400);
    }
    if (scelto !== null) {
      passi.push(env.DB.prepare(
        "UPDATE annuncio SET prezzo_finale = ?, aggiornato_il = ?"
        + " WHERE id = ?").bind(valore, ora, scelto));
    } else {
      // NESSUN ANNUNCIO: prima l'importo si buttava via in silenzio, e
      // la vendita restava senza incasso. Ora sta sull'oggetto. Resta
      // solo qui finche' il Surface non porta 'oggetto.prezzo_finale'
      // fra le sue COLONNE (vedi la migrazione 0004).
      incassoOggetto = valore;
    }
  }

  // 'stato_prima' e' quello da cui 'ripristina' riparte. Si scrive solo
  // entrando nel cestino: chi c'era gia' (buttato, e poi venduto
  // davvero) tiene quello di prima di buttarlo, non 'non_listato'.
  // A destra dell'uguale SQLite legge i valori di PRIMA dell'UPDATE.
  passi.unshift(env.DB.prepare(
    "UPDATE oggetto SET"
    + " stato_prima = CASE WHEN cestinato_il IS NULL THEN stato"
    + "   ELSE stato_prima END,"
    + " stato = 'venduto', stato_manuale = 1,"
    + " prezzo_finale = COALESCE(?, prezzo_finale),"
    + " cestinato_il = ?, aggiornato_il = ? WHERE id = ?")
    .bind(incassoOggetto, ora, ora, id));
  await env.DB.batch(passi);
}

/**
 * Nel cestino senza dire che e' stato venduto.
 *
 * Cancellare non vuol dire vendere: una cosa si puo' semplicemente
 * buttare, o essersi rotta, o non essere mai esistita (un doppione).
 * Segnarla "venduto" per toglierla di mezzo scriverebbe nei dati una
 * vendita che non c'e' stata, e quei dati servono proprio a sapere cosa
 * si e' venduto davvero. Stessa regola di inventario/cestino.py.
 */
export async function butta(env: Env, id: number) {
  // chi e' gia' nel cestino ci resta: stessa difesa di 'segnaVenduto'
  const gia = await deveEsistere(env, id);
  if (gia.cestinato_il) return;

  const ora = adesso();
  await env.DB.prepare(
    "UPDATE oggetto SET stato_prima = stato, stato = 'non_listato',"
    + " stato_manuale = 1, cestinato_il = ?, aggiornato_il = ? WHERE id = ?")
    .bind(ora, ora, id).run();
}

/**
 * Fuori dal cestino, nello stato in cui ci era entrato. Prima tornava
 * sempre 'in_vendita': una cosa buttata per sbaglio che non era mai stata
 * in vendita risultava in vendita, e le statistiche del Surface la
 * contavano. Senza 'stato_prima' (cestinata dal Surface, o prima della
 * migrazione) si fa come prima. 'prezzo_finale' resta: e' un fatto della
 * vendita, e se la vendita si rifa' lo si riscrive.
 */
export async function ripristina(env: Env, id: number) {
  const ora = adesso();
  const esito = await env.DB.prepare(
    "UPDATE oggetto SET stato = COALESCE(stato_prima, 'in_vendita'),"
    + " stato_prima = NULL, cestinato_il = NULL,"
    + " aggiornato_il = ? WHERE id = ?").bind(ora, id).run();
  if (!esito.meta.changes) throw new Rifiuto("oggetto non trovato", 404);
}

/**
 * La cancellazione definitiva. Lascia la pietra tombale, o alla prima
 * sincronizzazione l'oggetto tornerebbe dal Surface come se niente fosse.
 */
export async function elimina(env: Env, id: number) {
  const ora = adesso();
  // lo stato PRIMA di cancellare: dopo non c'e' piu' niente da leggere
  const era = await env.DB.prepare("SELECT stato FROM oggetto WHERE id = ?")
    .bind(id).first<{ stato: string }>();
  const eraVenduto = era?.stato === "venduto";
  const foto = await env.DB.prepare("SELECT id FROM foto WHERE oggetto_id = ?")
    .bind(id).all<{ id: number }>();
  const legami = await env.DB.prepare(
    "SELECT annuncio_id FROM oggetto_annuncio WHERE oggetto_id = ?")
    .bind(id).all<{ annuncio_id: number }>();

  const passi: D1PreparedStatement[] = [
    env.DB.prepare("DELETE FROM oggetto WHERE id = ?").bind(id),
    env.DB.prepare("DELETE FROM foto WHERE oggetto_id = ?").bind(id),
    env.DB.prepare("DELETE FROM oggetto_annuncio WHERE oggetto_id = ?").bind(id),
    env.DB.prepare("INSERT OR REPLACE INTO cancellazione"
      + " (tabella, riga_id, cancellato_il) VALUES ('oggetto', ?, ?)")
      .bind(String(id), ora),
  ];
  for (const f of foto.results) {
    passi.push(env.DB.prepare("INSERT OR REPLACE INTO cancellazione"
      + " (tabella, riga_id, cancellato_il) VALUES ('foto', ?, ?)")
      .bind(String(f.id), ora));
  }
  for (const l of legami.results) {
    passi.push(env.DB.prepare("INSERT OR REPLACE INTO cancellazione"
      + " (tabella, riga_id, cancellato_il) VALUES ('oggetto_annuncio', ?, ?)")
      .bind(`${id}-${l.annuncio_id}`, ora));
  }
  // L'ANNUNCIO SEGUE L'OGGETTO (stessa regola di inventario/cestino.py:
  // se le due divergono, la sincronizzazione fa combaciare dati scritti
  // con criteri diversi). Un annuncio 'attivo' che nessun oggetto
  // colloca torna nella coda di "Dove sta?" sul Surface, e al reimport
  // di una cattura in cui era in vendita gli viene ricreato l'oggetto:
  // la roba eliminata torna in magazzino da sola.
  const fotoAnnunci: number[] = [];
  for (const l of legami.results) {
    const altri = await env.DB.prepare(
      "SELECT count(*) AS n FROM oggetto_annuncio WHERE annuncio_id = ?"
      + " AND oggetto_id <> ?").bind(l.annuncio_id, id).first<{ n: number }>();
    // un annuncio-lotto che tiene ancora altri pezzi non si tocca:
    // chiuderlo spegnerebbe la vendita di quelli
    if ((altri?.n ?? 0) > 0) continue;

    if (eraVenduto) {
      passi.push(env.DB.prepare(
        "UPDATE annuncio SET stato = 'venduto',"
        + " venduto_il = COALESCE(venduto_il, ?), aggiornato_il = ?"
        + " WHERE id = ?").bind(ora, ora, l.annuncio_id));
      continue;
    }
    // buttato non e' venduto: non c'e' nessuna vendita da raccontare
    const sue = await env.DB.prepare(
      "SELECT id FROM foto WHERE annuncio_id = ?")
      .bind(l.annuncio_id).all<{ id: number }>();
    for (const f of sue.results) {
      fotoAnnunci.push(f.id);
      passi.push(env.DB.prepare("INSERT OR REPLACE INTO cancellazione"
        + " (tabella, riga_id, cancellato_il) VALUES ('foto', ?, ?)")
        .bind(String(f.id), ora));
    }
    passi.push(env.DB.prepare("DELETE FROM foto WHERE annuncio_id = ?")
      .bind(l.annuncio_id));
    passi.push(env.DB.prepare("DELETE FROM annuncio WHERE id = ?")
      .bind(l.annuncio_id));
    passi.push(env.DB.prepare("INSERT OR REPLACE INTO cancellazione"
      + " (tabella, riga_id, cancellato_il) VALUES ('annuncio', ?, ?)")
      .bind(String(l.annuncio_id), ora));
  }

  await env.DB.batch(passi);
  // le miniature su R2 se ne vanno con l'oggetto: tenerle costerebbe
  // spazio per niente, e nessuno potrebbe piu' arrivarci
  for (const f of foto.results) await env.MINIATURE.delete(`m/${f.id}.jpg`);
  for (const fid of fotoAnnunci) await env.MINIATURE.delete(`m/${fid}.jpg`);
}

// --------------------------------------------------------------------------
// i link degli annunci
// --------------------------------------------------------------------------

/** Gli indirizzi degli annunci, come li riconosce bozze.riconosci_link (D52). */
const SCHEMI: [string, RegExp][] = [
  ["vinted", /^\/items\/(\d+)/],
  ["wallapop", /^\/item\/[^/]*?-(\w+)$/],
  ["ebay", /^\/itm\/(\d+)/],
];

export function riconosciLink(link: string): { piattaforma: string; idEsterno: string; url: string } {
  let testo = (link || "").trim();
  if (!testo) throw new Rifiuto("incolla il link dell'annuncio pubblicato", 400);
  if (!testo.includes("//")) testo = "https://" + testo;
  let indirizzo: URL;
  try {
    indirizzo = new URL(testo);
  } catch {
    throw new Rifiuto("link non riconosciuto", 400);
  }
  const etichette = indirizzo.hostname.toLowerCase().split(".");
  for (const [piattaforma, schema] of SCHEMI) {
    if (!etichette.includes(piattaforma)) continue;
    const trovato = schema.exec(indirizzo.pathname.replace(/\/$/, ""));
    if (!trovato) {
      throw new Rifiuto(`questo link di ${piattaforma} non e' un annuncio`, 400);
    }
    return {
      piattaforma,
      idEsterno: trovato[1],
      url: `${indirizzo.protocol}//${indirizzo.host}${indirizzo.pathname.replace(/\/$/, "")}`,
    };
  }
  throw new Rifiuto("link non riconosciuto: sono previsti solo vinted, wallapop ed ebay", 400);
}

// --------------------------------------------------------------------------
// le richieste che non si devono fare due volte
// --------------------------------------------------------------------------

/** Quanto si tiene la memoria di una richiesta: il telefono ritenta per
 *  minuti, non per mesi. */
const MEMORIA_RICHIESTE_MS = 30 * 24 * 60 * 60 * 1000;

/**
 * Il 'rif' che manda il telefono, se lo manda. Assente vuol dire "non mi
 * interessa" (la pagina web non lo manda), sbagliato vuol dire 400: un
 * rif troncato o inventato da noi non proteggerebbe piu' niente.
 */
function rifDi(rif: unknown): string | null {
  if (rif === undefined || rif === null) return null;
  if (typeof rif !== "string" || !rif.trim() || rif.length > 64) {
    throw new Rifiuto("rif non valido", 400);
  }
  return rif;
}

async function rispostaGiaData(env: Env, rif: string): Promise<unknown | null> {
  const riga = await env.DB.prepare(
    "SELECT risposta FROM richiesta WHERE rif = ?")
    .bind(rif).first<{ risposta: string }>();
  return riga ? JSON.parse(riga.risposta) : null;
}

/**
 * Esegue i passi e, se c'e' un rif, si ricorda la risposta NELLO STESSO
 * batch: o succedono tutte e due le cose o nessuna. Ricordarla dopo
 * lascerebbe un buco in cui l'articolo esiste ma il rif no, e il
 * tentativo successivo lo creerebbe di nuovo.
 *
 * Se due tentativi con lo stesso rif arrivano insieme, il secondo batch
 * urta la chiave primaria di 'richiesta' e D1 lo annulla tutto: a quel
 * punto la risposta del primo c'e', e si restituisce quella.
 */
async function eseguiRicordando<T>(env: Env, rif: string | null,
                                   passi: D1PreparedStatement[], risposta: T,
                                   ora: string): Promise<T> {
  if (rif) {
    passi.push(env.DB.prepare(
      "INSERT INTO richiesta (rif, risposta, quando) VALUES (?, ?, ?)")
      .bind(rif, JSON.stringify(risposta), ora));
    // la tabella si pulisce da sola, come 'tentativo'
    passi.push(env.DB.prepare("DELETE FROM richiesta WHERE quando < ?")
      .bind(new Date(Date.now() - MEMORIA_RICHIESTE_MS).toISOString()));
  }
  try {
    await env.DB.batch(passi);
  } catch (e) {
    if (rif) {
      const gia = await rispostaGiaData(env, rif);
      if (gia) return gia as T;
    }
    throw e;
  }
  return risposta;
}

// --------------------------------------------------------------------------
// un articolo nuovo, e un annuncio per uno che c'e' gia'
// --------------------------------------------------------------------------

/**
 * L'annuncio che nasce da un link incollato, con la stessa logica di
 * "Messo in vendita" (D52): origine 'manuale', che e' il grado piu' alto,
 * perche' il legame lo dichiara l'utente e nessun import deve poterlo
 * coprire. Restituisce i passi da eseguire, non li esegue: chi chiama li
 * mette nel suo batch.
 */
async function annuncioDaLink(env: Env, link: string, titolo: string,
                              oggettoId: number, ora: string) {
  const { piattaforma, idEsterno, url } = riconosciLink(link);
  const altro = await env.DB.prepare(
    "SELECT id, titolo FROM annuncio WHERE (piattaforma = ? AND id_esterno = ?)"
    + " OR url = ?").bind(piattaforma, idEsterno, url).first<{ titolo: string }>();
  if (altro) {
    throw new Rifiuto(`questo link e' gia' collegato a «${altro.titolo}»`, 400);
  }
  const annuncioId = await nuovoId(env, "annuncio");
  const passi = [
    env.DB.prepare(
      "INSERT INTO annuncio (id, piattaforma, id_esterno, url, titolo, valuta,"
      + " stato, origine, visto_il, aggiornato_il)"
      + " VALUES (?, ?, ?, ?, ?, 'EUR', 'attivo', 'manuale', ?, ?)")
      .bind(annuncioId, piattaforma, idEsterno, url, titolo, ora, ora),
    env.DB.prepare(
      "INSERT INTO oggetto_annuncio (oggetto_id, annuncio_id, aggiornato_il)"
      + " VALUES (?, ?, ?)").bind(oggettoId, annuncioId, ora),
  ];
  return { annuncioId, passi };
}

export interface ArticoloNuovo {
  titolo: string;
  recipiente_id?: number | null;
  link?: string | null;
  /** facoltativo: lo sceglie il telefono, per poter ritentare senza doppioni */
  rif?: string | null;
}

/**
 * Un articolo che nasce qui. Se c'e' il link si crea anche l'annuncio
 * (vedi 'annuncioDaLink').
 */
export async function nuovoArticolo(env: Env, dati: ArticoloNuovo) {
  const rif = rifDi(dati.rif);
  if (rif) {
    const gia = await rispostaGiaData(env, rif);
    if (gia) return gia as { oggetto_id: number; annuncio_id: number | null };
  }
  const titolo = (dati.titolo || "").trim();
  if (!titolo) throw new Rifiuto("serve un titolo", 400);
  const ora = adesso();
  const oggettoId = await nuovoId(env, "oggetto");

  const passi: D1PreparedStatement[] = [
    env.DB.prepare(
      "INSERT INTO oggetto (id, titolo, recipiente_id, stato, lotti,"
      + " e_lego, creato_il, stato_manuale, aggiornato_il)"
      + " VALUES (?, ?, ?, 'in_vendita', 1, 0, ?, 1, ?)")
      .bind(oggettoId, titolo, dati.recipiente_id ?? null, ora, ora),
  ];

  let annuncioId: number | null = null;
  if (dati.link && dati.link.trim()) {
    const nuovo = await annuncioDaLink(env, dati.link, titolo, oggettoId, ora);
    annuncioId = nuovo.annuncioId;
    passi.push(...nuovo.passi);
  }

  return eseguiRicordando(env, rif, passi,
    { oggetto_id: oggettoId, annuncio_id: annuncioId }, ora);
}

/**
 * Un annuncio per un oggetto che c'e' gia': l'hai messo in vendita dopo
 * averlo inventariato. Stesso link, stessi controlli e stesso annuncio di
 * 'nuovoArticolo'; il titolo e' quello dell'oggetto, come li'.
 */
export async function collega(env: Env, oggettoId: number,
                              dati: { link?: unknown; rif?: unknown }) {
  const rif = rifDi(dati.rif);
  if (rif) {
    const gia = await rispostaGiaData(env, rif);
    if (gia) return gia as { annuncio_id: number };
  }
  const oggetto = await deveEsistere(env, oggettoId);
  const ora = adesso();
  const { annuncioId, passi } = await annuncioDaLink(env,
    typeof dati.link === "string" ? dati.link : "", oggetto.titolo, oggettoId, ora);
  return eseguiRicordando(env, rif, passi, { annuncio_id: annuncioId }, ora);
}

/**
 * Il prezzo chiesto nell'inserzione, cambiato dal telefono (un ribasso).
 * NULL vuol dire "non lo so": un annuncio nato da un link incollato
 * nasce senza prezzo. Al centesimo, come lo mostrano le piattaforme.
 */
export async function cambiaPrezzo(env: Env, annuncioId: number, prezzo: unknown) {
  const valore = prezzo === null ? null : importoValido(prezzo, "prezzo");
  const esito = await env.DB.prepare(
    "UPDATE annuncio SET prezzo = ?, aggiornato_il = ? WHERE id = ?")
    .bind(valore, adesso(), annuncioId).run();
  if (!esito.meta.changes) throw new Rifiuto("annuncio non trovato", 404);
}

// --------------------------------------------------------------------------
// le foto
// --------------------------------------------------------------------------

/** I primi tre byte di ogni JPEG (SOI + l'inizio del primo segmento). */
function eJpeg(contenuto: ArrayBuffer): boolean {
  if (contenuto.byteLength < 3) return false;
  const b = new Uint8Array(contenuto, 0, 3);
  return b[0] === 0xff && b[1] === 0xd8 && b[2] === 0xff;
}

/**
 * Una foto scattata col telefono. Il file va su R2 (gia' ridotto a 400 px
 * dal browser: caricare 4 MB da rete mobile per poi rimpicciolirli qui
 * non ha senso), la riga in D1. 'percorso' comincia per 'cloud:' ed e' il
 * segnale che dice al Surface "questa foto ce l'ho solo io, vieni a
 * prendertela" (D50: una foto che sta solo qui e' una foto persa).
 */
export async function aggiungiFoto(env: Env, oggettoId: number,
                                   contenuto: ArrayBuffer) {
  // la miniatura si serve sempre come image/jpeg, e il Surface la salva
  // come .jpg: un PNG o un HEIC del telefono sarebbero un file rotto di
  // la', scoperto solo aprendolo
  if (!eJpeg(contenuto)) throw new Rifiuto("non e' una foto jpeg", 400);
  await deveEsistere(env, oggettoId);

  const impronta = await crypto.subtle.digest("SHA-256", contenuto);
  const esadecimale = [...new Uint8Array(impronta)]
    .map((b) => b.toString(16).padStart(2, "0")).join("");

  // LA STESSA FOTO DUE VOLTE. Il telefono che ritenta un caricamento la
  // cui risposta si e' persa la rimanda identica: sullo stesso oggetto e'
  // gia' fatto, e si risponde con la foto che c'e'. Su un ALTRO oggetto e'
  // quasi sempre la foto sbagliata, e lo si dice con il nome di quello.
  const doppia = await env.DB.prepare(
    "SELECT f.id,"
    + " (f.oggetto_id = ?2 OR EXISTS (SELECT 1 FROM oggetto_annuncio oa"
    + "   WHERE oa.annuncio_id = f.annuncio_id AND oa.oggetto_id = ?2)) AS suo,"
    + " COALESCE(o.titolo,"
    + "   (SELECT o2.titolo FROM oggetto_annuncio oa2 JOIN oggetto o2"
    + "     ON o2.id = oa2.oggetto_id WHERE oa2.annuncio_id = f.annuncio_id LIMIT 1),"
    + "   a.titolo, 'un altro articolo') AS titolo"
    + " FROM foto f LEFT JOIN oggetto o ON o.id = f.oggetto_id"
    + " LEFT JOIN annuncio a ON a.id = f.annuncio_id"
    + " WHERE f.hash = ?1 ORDER BY suo DESC, f.id LIMIT 1")
    .bind(esadecimale, oggettoId)
    .first<{ id: number; suo: number | null; titolo: string }>();
  if (doppia) {
    if (doppia.suo) return { foto_id: doppia.id };
    throw new Rifiuto(`questa foto e' gia' su «${doppia.titolo}»`, 409);
  }

  const fotoId = await nuovoId(env, "foto");
  const ora = adesso();
  const chiave = `m/${fotoId}.jpg`;

  // PRIMA LA RIGA, POI IL FILE. Al contrario, se D1 falliva restava su R2
  // un file che nessuna riga nomina, e nessuno l'avrebbe piu' trovato. Una
  // riga senza file invece si toglie subito qui sotto. L'ordine si calcola
  // dentro l'INSERT: due foto insieme non prendono lo stesso posto.
  await env.DB.prepare(
    "INSERT INTO foto (id, tipo, percorso, hash, oggetto_id, ordine, aggiornato_il)"
    + " VALUES (?1, 'annuncio', ?2, ?3, ?4,"
    + "  (SELECT COALESCE(MAX(ordine), -1) + 1 FROM foto WHERE oggetto_id = ?4), ?5)")
    .bind(fotoId, `cloud:${chiave}`, esadecimale, oggettoId, ora).run();
  try {
    await env.MINIATURE.put(chiave, contenuto,
      { httpMetadata: { contentType: "image/jpeg" } });
  } catch (e) {
    await env.DB.prepare("DELETE FROM foto WHERE id = ?").bind(fotoId).run();
    throw e;
  }
  return { foto_id: fotoId };
}
