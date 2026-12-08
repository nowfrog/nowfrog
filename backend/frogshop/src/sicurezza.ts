/**
 * Chi puo' entrare, e come (D54).
 *
 * Tre principi, e nessuno dei tre e' negoziabile:
 *
 * 1. **Il controllo sta sul server, su OGNI rotta.** Non esiste una
 *    schermata nascosta col CSS: la pagina che esce senza sessione non
 *    contiene un solo dato dell'inventario, e ogni indirizzo che
 *    restituisce dati — comprese le miniature — passa di qui prima.
 * 2. **La password non sta sul server.** Ci sta solo la sua impronta
 *    PBKDF2-HMAC-SHA256 con sale casuale e 100.000 giri, in un secret di
 *    Cloudflare. Chi leggesse i secret non avrebbe la password.
 * 3. **Il cookie non contiene la password.** E' un gettone di sessione
 *    firmato (HMAC-SHA256 con un secret DIVERSO da quello della
 *    password) con dentro solo la scadenza e un numero casuale. Cambiare
 *    quel secret revoca all'istante tutte le sessioni.
 */

export interface Env {
  DB: D1Database;
  MINIATURE: R2Bucket;
  /** 'pbkdf2$<giri>$<sale base64>$<impronta base64>', da 'cloud-impronta' */
  PASSWORD_IMPRONTA: string;
  /** firma i gettoni di sessione; cambiarlo butta fuori tutti */
  SEGRETO_SESSIONE: string;
  /** la chiave con cui il Surface si sincronizza (intestazione X-Chiave) */
  CHIAVE_SINCRONIZZAZIONE: string;
  /** facoltativa: la scorciatoia '?k=' del primo accesso, valida UNA volta */
  CHIAVE_LINK?: string;
}

export const NOME_COOKIE = "sessione";
/** trenta giorni: abbastanza da non ridigitare la password ogni volta */
export const DURATA_SESSIONE_MS = 30 * 24 * 60 * 60 * 1000;

/** dopo questi errori dallo stesso indirizzo si smette di rispondere */
export const TENTATIVI_MASSIMI = 5;
export const FINESTRA_TENTATIVI_MS = 15 * 60 * 1000;
/** il ritardo non sale all'infinito: bloccherebbe il Worker, non l'attacco */
export const RITARDO_MASSIMO_MS = 4000;

const codifica = new TextEncoder();

export function adesso(): string {
  // lo stesso formato dei trigger della v11 sul Surface: il confronto
  // "vince il piu' recente" e' fra stringhe
  return new Date().toISOString();
}

// --------------------------------------------------------------------------
// confronti e codifiche
// --------------------------------------------------------------------------

/**
 * Confronto a tempo costante. Un '===' fra stringhe si ferma al primo
 * carattere diverso, e il tempo che ci mette racconta quanti caratteri
 * erano giusti: su un gettone firmato e' abbastanza per ricostruirlo.
 */
export function confrontoCostante(a: string, b: string): boolean {
  const x = codifica.encode(a);
  const y = codifica.encode(b);
  // la lunghezza non e' un segreto, ma il ciclo deve girare comunque
  let diverso = x.length ^ y.length;
  const n = Math.max(x.length, y.length);
  for (let i = 0; i < n; i++) diverso |= (x[i] ?? 0) ^ (y[i] ?? 0);
  return diverso === 0;
}

function base64url(dati: ArrayBuffer | Uint8Array): string {
  const byte = dati instanceof Uint8Array ? dati : new Uint8Array(dati);
  let testo = "";
  for (const b of byte) testo += String.fromCharCode(b);
  return btoa(testo).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function daBase64(testo: string): Uint8Array {
  const normale = testo.replace(/-/g, "+").replace(/_/g, "/");
  const grezzo = atob(normale);
  const byte = new Uint8Array(grezzo.length);
  for (let i = 0; i < grezzo.length; i++) byte[i] = grezzo.charCodeAt(i);
  return byte;
}

// --------------------------------------------------------------------------
// la password
// --------------------------------------------------------------------------

/**
 * Quanti giri di PBKDF2. **Centomila e' il massimo che accetta il
 * runtime di Cloudflare**: chiederne di piu' non rende l'impronta piu'
 * robusta, fa fallire il calcolo con NotSupportedError. L'abbiamo
 * scoperto il 28/09/2026, quando l'accesso rispondeva sempre "no" con
 * qualunque password: in locale il runtime installato era piu' vecchio e
 * il limite non lo applicava, quindi i test erano verdi.
 *
 * La difesa contro chi prova a tentativi non e' comunque questa, e' il
 * blocco dopo cinque errori (TENTATIVI_MASSIMI).
 */
export const GIRI = 100_000;

/**
 * Ricalcola l'impronta della password proposta e la confronta con quella
 * del secret. PBKDF2 a centomila giri costa qualche decina di
 * millisecondi, ed e' il massimo che la piattaforma concede.
 */
export async function passwordGiusta(env: Env, password: string): Promise<boolean> {
  const pezzi = (env.PASSWORD_IMPRONTA || "").split("$");
  if (pezzi.length !== 4 || pezzi[0] !== "pbkdf2") return false;
  const giri = Number(pezzi[1]);
  if (!Number.isFinite(giri) || giri < GIRI) return false;
  if (giri > GIRI) {
    // un'impronta vecchia, fatta quando ne chiedevamo il doppio: senza
    // questo si finirebbe dentro deriveBits, che solleva un errore e fa
    // rispondere 400 a ogni accesso, come se fosse rotta la richiesta.
    // Non e' un segreto: e' una configurazione da rifare, e dirlo nei
    // log fa risparmiare un pomeriggio.
    console.warn(`PASSWORD_IMPRONTA chiede ${giri} giri, il massimo e' ${GIRI}:`
      + " rifai l'impronta con pipeline_bootstrap/password_cloud.py");
    return false;
  }

  const chiave = await crypto.subtle.importKey(
    "raw", codifica.encode(password), "PBKDF2", false, ["deriveBits"]);
  const bit = await crypto.subtle.deriveBits(
    { name: "PBKDF2", hash: "SHA-256", salt: daBase64(pezzi[2]), iterations: giri },
    chiave, 256);

  // entrambe in base64url, cosi' il confronto e' fra stringhe della
  // stessa forma (e resta a tempo costante)
  return confrontoCostante(base64url(bit), base64url(daBase64(pezzi[3])));
}

// --------------------------------------------------------------------------
// il gettone di sessione
// --------------------------------------------------------------------------

async function firma(segreto: string, testo: string): Promise<string> {
  const chiave = await crypto.subtle.importKey(
    "raw", codifica.encode(segreto), { name: "HMAC", hash: "SHA-256" },
    false, ["sign"]);
  return base64url(await crypto.subtle.sign("HMAC", chiave, codifica.encode(testo)));
}

export async function creaGettone(env: Env, durataMs = DURATA_SESSIONE_MS)
    : Promise<string> {
  const casuale = crypto.getRandomValues(new Uint8Array(16));
  const corpo = base64url(codifica.encode(JSON.stringify({
    scade: Date.now() + durataMs,
    n: base64url(casuale),
  })));
  return `v1.${corpo}.${await firma(env.SEGRETO_SESSIONE, corpo)}`;
}

/** Quello che c'e' dentro un gettone buono. */
export interface Gettone {
  scade: number;
  n: string;
}

/**
 * Il contenuto del gettone, solo se e' intero, firmato da noi e non
 * scaduto; altrimenti null. NON guarda le revoche: per quelle c'e'
 * 'gettoneValido', che e' quella da usare per far entrare qualcuno.
 */
export async function leggiGettone(env: Env, gettone: string | null)
    : Promise<Gettone | null> {
  if (!gettone) return null;
  const pezzi = gettone.split(".");
  if (pezzi.length !== 3 || pezzi[0] !== "v1") return null;
  const attesa = await firma(env.SEGRETO_SESSIONE, pezzi[1]);
  if (!confrontoCostante(attesa, pezzi[2])) return null;
  try {
    const corpo = JSON.parse(new TextDecoder().decode(daBase64(pezzi[1])));
    if (typeof corpo.scade !== "number" || corpo.scade <= Date.now()) return null;
    if (typeof corpo.n !== "string") return null;
    return { scade: corpo.scade, n: corpo.n };
  } catch {
    return null;
  }
}

/**
 * Questo gettone e' stato chiuso con "esci"? Se la tabella non c'e'
 * (migrazione 0004 non ancora applicata) la risposta e' no: meglio una
 * sessione chiusa che resta aperta, come prima, che tutti chiusi fuori.
 */
async function revocato(env: Env, n: string): Promise<boolean> {
  try {
    const riga = await env.DB.prepare(
      "SELECT 1 AS si FROM sessione_revocata WHERE n = ?").bind(n).first();
    return riga !== null;
  } catch {
    return false;
  }
}

/** true solo se il gettone e' intero, firmato da noi, non scaduto e non
 *  chiuso con "esci". */
export async function gettoneValido(env: Env, gettone: string | null)
    : Promise<boolean> {
  const g = await leggiGettone(env, gettone);
  if (!g) return false;
  return !(await revocato(env, g.n));
}

/**
 * "Esci" sul serio. Cancellare il cookie dal browser non bastava: il
 * gettone restava valido per trenta giorni per chiunque ne avesse una
 * copia (un telefono perso, un backup, l'app nativa che lo tiene nel
 * portachiavi). Qui si segna il suo numero casuale fino alla sua
 * scadenza naturale; dopo non serve piu', e le righe vecchie si buttano.
 */
export async function revocaGettone(env: Env, gettone: string | null): Promise<void> {
  const g = await leggiGettone(env, gettone);
  if (!g) return;
  await env.DB.batch([
    env.DB.prepare(
      "INSERT OR REPLACE INTO sessione_revocata (n, scade) VALUES (?, ?)")
      .bind(g.n, g.scade),
    env.DB.prepare("DELETE FROM sessione_revocata WHERE scade < ?").bind(Date.now()),
  ]);
}

/**
 * Sotto questa vita residua la sessione si rinnova da sola. Senza, dopo
 * trenta giorni l'app del telefono veniva buttata fuori nel mezzo di un
 * giro in magazzino, anche usandola ogni giorno.
 */
export const RINNOVO_SOTTO_MS = 15 * 24 * 60 * 60 * 1000;

/** Un cookie nuovo se quello presentato sta per scadere, altrimenti null. */
export async function cookieRinnovato(richiesta: Request, env: Env)
    : Promise<string | null> {
  const g = await leggiGettone(env, leggiCookie(richiesta, NOME_COOKIE));
  if (!g || g.scade - Date.now() >= RINNOVO_SOTTO_MS) return null;
  return cookieDiSessione(await creaGettone(env));
}

export function cookieDiSessione(gettone: string): string {
  const durata = Math.floor(DURATA_SESSIONE_MS / 1000);
  // HttpOnly: il JavaScript della pagina non lo vede, quindi nemmeno un
  // eventuale XSS se lo puo' portare via.
  // Secure: solo su https (il Worker risponde sempre in https).
  // SameSite=Lax: una pagina altrui non puo' far partire scritture con il
  // nostro cookie (le scritture sono tutte POST, che Lax non manda).
  return `${NOME_COOKIE}=${gettone}; HttpOnly; Secure; SameSite=Lax; Path=/;`
    + ` Max-Age=${durata}`;
}

export function cookieScaduto(): string {
  return `${NOME_COOKIE}=; HttpOnly; Secure; SameSite=Lax; Path=/; Max-Age=0`;
}

export function leggiCookie(richiesta: Request, nome: string): string | null {
  const intestazione = richiesta.headers.get("Cookie") || "";
  for (const pezzo of intestazione.split(";")) {
    const [chiave, ...resto] = pezzo.trim().split("=");
    if (chiave === nome) return resto.join("=");
  }
  return null;
}

export async function haSessione(richiesta: Request, env: Env): Promise<boolean> {
  return gettoneValido(env, leggiCookie(richiesta, NOME_COOKIE));
}

// --------------------------------------------------------------------------
// i tentativi
// --------------------------------------------------------------------------

export function indirizzoDi(richiesta: Request): string {
  return richiesta.headers.get("CF-Connecting-IP") || "sconosciuto";
}

/** Quanti errori ha gia' fatto questo indirizzo nell'ultimo quarto d'ora. */
export async function tentativiRecenti(env: Env, ip: string): Promise<number> {
  const da = new Date(Date.now() - FINESTRA_TENTATIVI_MS).toISOString();
  const riga = await env.DB
    .prepare("SELECT count(*) AS n FROM tentativo WHERE ip = ? AND quando > ?")
    .bind(ip, da).first<{ n: number }>();
  return riga?.n ?? 0;
}

export async function segnaTentativo(env: Env, ip: string): Promise<void> {
  const da = new Date(Date.now() - FINESTRA_TENTATIVI_MS).toISOString();
  await env.DB.batch([
    env.DB.prepare("INSERT INTO tentativo (ip, quando) VALUES (?, ?)")
      .bind(ip, adesso()),
    // la tabella si pulisce da sola: senza, crescerebbe per sempre
    env.DB.prepare("DELETE FROM tentativo WHERE quando <= ?").bind(da),
  ]);
}

export async function dimenticaTentativi(env: Env, ip: string): Promise<void> {
  await env.DB.prepare("DELETE FROM tentativo WHERE ip = ?").bind(ip).run();
}

/** Il ritardo cresce a ogni errore: 250 ms, 500, 1000, 2000, 4000. */
export function ritardoPer(tentativi: number): number {
  return Math.min(250 * Math.pow(2, Math.max(0, tentativi)), RITARDO_MASSIMO_MS);
}

export function attendi(ms: number): Promise<void> {
  return new Promise((risolvi) => setTimeout(risolvi, ms));
}

// --------------------------------------------------------------------------
// la chiave del primo link
// --------------------------------------------------------------------------

/**
 * La scorciatoia '?k=': comoda per aprire l'app la prima volta senza
 * digitare una password lunga sul telefono, ma **vale una volta sola**.
 * Appena usata si segna in 'stato' e da li' in poi non apre piu' niente:
 * altrimenti sarebbe una seconda porta permanente, e un indirizzo con la
 * chiave dentro finisce nella cronologia, nei messaggi e nei log.
 */
export async function consumaChiaveLink(env: Env, k: string | null): Promise<boolean> {
  if (!k || !env.CHIAVE_LINK) return false;
  if (!confrontoCostante(k, env.CHIAVE_LINK)) return false;
  // in UNA istruzione: prima era "leggi, e se non c'e' scrivi", e due
  // aperture dello stesso link nello stesso istante (l'anteprima di un
  // messaggio e il tocco vero) passavano tutte e due. Vince chi scrive la
  // riga; l'altro trova il posto occupato e non cambia niente.
  const esito = await env.DB.prepare(
    "INSERT INTO stato (chiave, valore) VALUES ('chiave_link_usata', ?)"
    + " ON CONFLICT(chiave) DO NOTHING")
    .bind(adesso()).run();
  return esito.meta.changes === 1;
}

/** La chiave della sincronizzazione, che viaggia in un'intestazione. */
export function chiaveSincronizzazioneGiusta(richiesta: Request, env: Env): boolean {
  const fornita = richiesta.headers.get("X-Chiave") || "";
  if (!env.CHIAVE_SINCRONIZZAZIONE) return false;
  return confrontoCostante(fornita, env.CHIAVE_SINCRONIZZAZIONE);
}
