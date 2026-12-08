/**
 * L'inventario dal telefono (D53-D56).
 *
 * Un solo Worker: la pagina, le API, le miniature e la sincronizzazione.
 * Niente cartella di file statici, niente framework, niente CORS.
 *
 * **Chiuso di default.** Il router qui sotto e' fatto perche' aggiungere
 * una rotta senza deciderne la protezione sia impossibile: ogni voce
 * della tabella dichiara chi puo' entrarci ('aperta', 'sessione' o
 * 'chiave'), e tutto cio' che non e' in tabella e' un 404 muto. Le
 * scritture sono tutte POST, e le risposte con dati portano
 * 'Cache-Control: private, no-store'.
 *
 * La pagina (GET /) esce sempre uguale e **non contiene un solo dato**
 * dell'inventario: e' un guscio. I dati arrivano dopo, con le fetch, e
 * solo a sessione valida. Nascondere le cose con il CSS non e' una
 * protezione, e qui non c'e' niente da nascondere.
 */
import pagina from "./pagina.html";
import icona192 from "../icone/icona-192.png";
import icona512 from "../icone/icona-512.png";
import iconaMascherata from "../icone/icona-mascherata-512.png";
import iconaApple from "../icone/apple-touch-icon.png";
import { LAVORATORE, MANIFESTO } from "./pwa";
import * as dati from "./dati";
import * as sincronizza from "./sincronizza";
import {
  attendi, chiaveSincronizzazioneGiusta, consumaChiaveLink, cookieDiSessione,
  cookieRinnovato, cookieScaduto, creaGettone, dimenticaTentativi, haSessione,
  indirizzoDi, leggiCookie, NOME_COOKIE, passwordGiusta, revocaGettone,
  ritardoPer, segnaTentativo, tentativiRecenti, TENTATIVI_MASSIMI, type Env,
} from "./sicurezza";

type Protezione = "aperta" | "sessione" | "chiave";

/** Le icone servite per nome: un elenco chiuso, cosi' il percorso non puo'
 *  diventare un modo per chiedere altri file. */
const ICONE: Record<string, ArrayBuffer> = {
  "icona-192.png": icona192,
  "icona-512.png": icona512,
  "icona-mascherata-512.png": iconaMascherata,
  "apple-touch-icon.png": iconaApple,
};

const INTESTAZIONI_BASE: Record<string, string> = {
  "X-Content-Type-Options": "nosniff",
  "X-Frame-Options": "DENY",
  "Referrer-Policy": "no-referrer",
  // niente da eseguire che non sia nostro, e nessuno puo' incorniciarci
  "Content-Security-Policy":
    "default-src 'none'; img-src 'self' data:; style-src 'unsafe-inline';"
    + " script-src 'unsafe-inline'; connect-src 'self'; form-action 'none';"
    + " frame-ancestors 'none'; base-uri 'none';"
    // senza questi due il telefono rifiuta il manifesto e la
    // registrazione del lavoratore di servizio: 'default-src none' vale
    // anche per loro
    + " manifest-src 'self'; worker-src 'self'",
};

function risposta(corpo: unknown, stato = 200, extra: Record<string, string> = {}) {
  return new Response(JSON.stringify(corpo), {
    status: stato,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      // i dati dell'inventario non si tengono da nessuna parte: ne' nei
      // proxy ne' nel disco del telefono
      "Cache-Control": "private, no-store",
      ...INTESTAZIONI_BASE,
      ...extra,
    },
  });
}

/** Nessuna spiegazione, mai: "password sbagliata" e "utente sconosciuto"
 *  raccontano gia' troppo. Fuori esce sempre la stessa cosa. */
function respinto() {
  return risposta({ errore: "non autorizzato" }, 401);
}

function nonTrovato() {
  return new Response("", { status: 404, headers: INTESTAZIONI_BASE });
}

// --------------------------------------------------------------------------
// le rotte
// --------------------------------------------------------------------------

interface Rotta {
  metodo: string;
  schema: RegExp;
  protezione: Protezione;
  gestore: (c: Contesto) => Promise<Response>;
}

interface Contesto {
  richiesta: Request;
  env: Env;
  url: URL;
  parti: RegExpExecArray;
}

async function corpo<T>(richiesta: Request): Promise<T> {
  try {
    return (await richiesta.json()) as T;
  } catch {
    // un Rifiuto e non un Error: "non leggibile" dice a chi chiama cosa
    // correggere, e non racconta niente del server
    throw new dati.Rifiuto("richiesta non leggibile", 400);
  }
}

const ROTTE: Rotta[] = [
  // --- la pagina ---------------------------------------------------------
  // Aperta, ma vuota: e' un guscio HTML senza dati. La sessione serve per
  // avere qualunque cosa da mostrarci dentro.
  { metodo: "GET", schema: /^\/$/, protezione: "aperta", gestore: apriPagina },

  // --- accesso -----------------------------------------------------------
  // --- la PWA ------------------------------------------------------------
  // aperte per forza: il telefono chiede manifesto e icone mentre
  // installa, senza mandare il cookie. Non contengono nulla di privato.
  { metodo: "GET", schema: /^\/manifest\.webmanifest$/, protezione: "aperta",
    gestore: async () => new Response(JSON.stringify(MANIFESTO), {
      headers: { "Content-Type": "application/manifest+json; charset=utf-8",
                 "Cache-Control": "public, max-age=3600", ...INTESTAZIONI_BASE } }) },
  { metodo: "GET", schema: /^\/sw\.js$/, protezione: "aperta",
    gestore: async () => new Response(LAVORATORE, {
      headers: { "Content-Type": "text/javascript; charset=utf-8",
                 // mai tenuto da parte: e' il file che decide cosa si tiene
                 // da parte, e uno vecchio non si schioderebbe piu'
                 "Cache-Control": "no-cache", ...INTESTAZIONI_BASE } }) },
  { metodo: "GET", schema: /^\/icone\/([a-z0-9-]+\.png)$/, protezione: "aperta",
    gestore: async ({ parti }) => {
      const file = ICONE[parti[1]];
      if (!file) return nonTrovato();
      return new Response(file, {
        headers: { "Content-Type": "image/png",
                   "Cache-Control": "public, max-age=604800", ...INTESTAZIONI_BASE } });
    } },
  { metodo: "POST", schema: /^\/api\/accesso$/, protezione: "aperta",
    gestore: accesso },
  { metodo: "POST", schema: /^\/api\/esci$/, protezione: "aperta", gestore: esci },
  // il gettone si rinnova da solo quando gli restano meno di quindici
  // giorni: chi usa l'app tutti i giorni non deve mai ridigitare la
  // password (vedi 'cookieRinnovato')
  { metodo: "GET", schema: /^\/api\/sessione$/, protezione: "sessione",
    gestore: async ({ richiesta, env }) => {
      const nuovo = await cookieRinnovato(richiesta, env);
      return risposta({ dentro: true }, 200, nuovo ? { "Set-Cookie": nuovo } : {});
    } },

  // --- consultazione -----------------------------------------------------
  { metodo: "GET", schema: /^\/api\/stato$/, protezione: "sessione",
    gestore: async ({ env }) => risposta({
      riepilogo: await dati.riepilogo(env),
      recipienti: await dati.recipienti(env),
    }) },
  { metodo: "GET", schema: /^\/api\/stanza$/, protezione: "sessione",
    gestore: async ({ env }) => risposta(await dati.stanza(env)) },
  { metodo: "GET", schema: /^\/api\/cerca$/, protezione: "sessione",
    gestore: async ({ env, url }) => risposta({
      risultati: await dati.cerca(env, url.searchParams.get("q") || ""),
    }) },
  { metodo: "GET", schema: /^\/api\/recipiente\/(\d+)$/, protezione: "sessione",
    gestore: async ({ env, parti }) => risposta({
      risultati: await dati.nelRecipiente(env, Number(parti[1])),
    }) },
  { metodo: "GET", schema: /^\/api\/cestino$/, protezione: "sessione",
    gestore: async ({ env }) => risposta({ risultati: await dati.cestino(env) }) },
  { metodo: "GET", schema: /^\/api\/oggetto\/(\d+)$/, protezione: "sessione",
    gestore: async ({ env, parti }) => {
      const scheda = await dati.scheda(env, Number(parti[1]));
      return scheda ? risposta(scheda) : risposta({ errore: "non trovato" }, 404);
    } },
  // Lo specchio per l'app del telefono, che lavora anche offline: tutto
  // la prima volta, poi solo le novita' dopo '?da=' (vedi
  // sincronizza.specchio). Sola lettura, dietro la sessione come il resto.
  { metodo: "GET", schema: /^\/api\/specchio$/, protezione: "sessione",
    gestore: async ({ env, url }) => risposta(
      await sincronizza.specchio(env, url.searchParams.get("da"))) },

  // --- modifiche (sempre POST) -------------------------------------------
  { metodo: "POST", schema: /^\/api\/oggetto\/(\d+)\/sposta$/, protezione: "sessione",
    gestore: async ({ env, parti, richiesta }) => {
      const c = await corpo<{ recipiente_id: number | null }>(richiesta);
      await dati.sposta(env, Number(parti[1]),
        c.recipiente_id == null ? null : Number(c.recipiente_id));
      return risposta({ fatto: true });
    } },
  // { titolo?, note? }: il vecchio { titolo } della pagina vale ancora.
  // I controlli (titolo vuoto, niente da correggere) stanno in
  // dati.correggi, che li dice con un Rifiuto.
  { metodo: "POST", schema: /^\/api\/oggetto\/(\d+)\/correggi$/, protezione: "sessione",
    gestore: async ({ env, parti, richiesta }) => {
      const c = await corpo<dati.Correzione>(richiesta);
      await dati.correggi(env, Number(parti[1]), c ?? {});
      return risposta({ fatto: true });
    } },
  { metodo: "POST", schema: /^\/api\/oggetto\/(\d+)\/venduto$/, protezione: "sessione",
    gestore: async ({ env, parti, richiesta }) => {
      const c = await corpo<{ importo?: number | null;
                              annuncio_id?: number | null }>(richiesta);
      await dati.segnaVenduto(env, Number(parti[1]), c.importo, c.annuncio_id);
      return risposta({ fatto: true });
    } },
  { metodo: "POST", schema: /^\/api\/oggetto\/(\d+)\/butta$/, protezione: "sessione",
    gestore: async ({ env, parti }) => {
      await dati.butta(env, Number(parti[1]));
      return risposta({ fatto: true });
    } },
  { metodo: "POST", schema: /^\/api\/oggetto\/(\d+)\/ripristina$/, protezione: "sessione",
    gestore: async ({ env, parti }) => {
      await dati.ripristina(env, Number(parti[1]));
      return risposta({ fatto: true });
    } },
  { metodo: "POST", schema: /^\/api\/oggetto\/(\d+)\/elimina$/, protezione: "sessione",
    gestore: async ({ env, parti, richiesta }) => {
      // la doppia conferma di D24 non e' solo nella pagina: il server
      // pretende la parola, o un tocco per sbaglio cancellerebbe davvero
      const c = await corpo<{ conferma?: string }>(richiesta);
      if (c.conferma !== "ELIMINA") {
        return risposta({ errore: "serve la conferma" }, 400);
      }
      await dati.elimina(env, Number(parti[1]));
      return risposta({ fatto: true });
    } },
  // Qui prima c'era un try/catch che rimandava fuori il messaggio di
  // QUALUNQUE errore, compresi quelli di D1 che raccontano com'e' fatto il
  // database. Ora i messaggi per l'utente sono Rifiuto, e passano dal
  // router come tutti gli altri.
  { metodo: "POST", schema: /^\/api\/articolo$/, protezione: "sessione",
    gestore: async ({ env, richiesta }) => risposta(await dati.nuovoArticolo(env,
      await corpo<dati.ArticoloNuovo>(richiesta))) },
  // un annuncio per un oggetto che c'e' gia': { link, rif? }
  { metodo: "POST", schema: /^\/api\/oggetto\/(\d+)\/collega$/, protezione: "sessione",
    gestore: async ({ env, parti, richiesta }) => risposta(await dati.collega(env,
      Number(parti[1]), await corpo<{ link?: unknown; rif?: unknown }>(richiesta))) },
  // il prezzo chiesto nell'inserzione: { prezzo: numero | null }
  { metodo: "POST", schema: /^\/api\/annuncio\/(\d+)\/prezzo$/, protezione: "sessione",
    gestore: async ({ env, parti, richiesta }) => {
      const c = await corpo<{ prezzo?: unknown }>(richiesta);
      await dati.cambiaPrezzo(env, Number(parti[1]), c?.prezzo);
      return risposta({ fatto: true });
    } },
  { metodo: "POST", schema: /^\/api\/oggetto\/(\d+)\/foto$/, protezione: "sessione",
    gestore: async ({ env, parti, richiesta }) => {
      const contenuto = await richiesta.arrayBuffer();
      if (!contenuto.byteLength || contenuto.byteLength > 2_000_000) {
        return risposta({ errore: "foto assente o troppo grande" }, 400);
      }
      return risposta(await dati.aggiungiFoto(env, Number(parti[1]), contenuto));
    } },

  // --- le miniature ------------------------------------------------------
  // Dietro il cookie come tutto il resto: un indirizzo d'immagine che si
  // apre da solo sarebbe una porta di servizio sull'inventario. Niente
  // chiavi nell'indirizzo, per lo stesso motivo.
  { metodo: "GET", schema: /^\/m\/(\d+)\.jpg$/, protezione: "sessione",
    gestore: async ({ env, parti }) => {
      const oggetto = await env.MINIATURE.get(`m/${parti[1]}.jpg`);
      if (!oggetto) return nonTrovato();
      return new Response(oggetto.body, {
        headers: {
          "Content-Type": "image/jpeg",
          "Cache-Control": "private, max-age=86400",
          ...INTESTAZIONI_BASE,
        },
      });
    } },

  // --- la sincronizzazione col Surface -----------------------------------
  // Non usa il cookie ma la chiave, in un'intestazione: e' un programma
  // che parla con un programma, e non c'e' nessun browser da proteggere
  // dal CSRF. La chiave sta in un secret, mai nel codice.
  { metodo: "POST", schema: /^\/sync$/, protezione: "chiave",
    gestore: async ({ env, richiesta }) => risposta(
      await sincronizza.scambia(env, await corpo(richiesta))) },
  { metodo: "PUT", schema: /^\/sync\/miniatura\/(\d+)$/, protezione: "chiave",
    gestore: async ({ env, parti, richiesta }) => {
      const contenuto = await richiesta.arrayBuffer();
      if (!contenuto.byteLength) return risposta({ errore: "vuota" }, 400);
      await env.MINIATURE.put(`m/${parti[1]}.jpg`, contenuto,
        { httpMetadata: { contentType: "image/jpeg" } });
      return risposta({ fatto: true });
    } },
  { metodo: "GET", schema: /^\/sync\/miniatura\/(\d+)$/, protezione: "chiave",
    gestore: async ({ env, parti }) => {
      const oggetto = await env.MINIATURE.get(`m/${parti[1]}.jpg`);
      if (!oggetto) return nonTrovato();
      return new Response(oggetto.body,
        { headers: { "Content-Type": "image/jpeg", ...INTESTAZIONI_BASE } });
    } },
];

// --------------------------------------------------------------------------
// i gestori che hanno bisogno di piu' di due righe
// --------------------------------------------------------------------------

async function apriPagina({ richiesta, env, url }: Contesto): Promise<Response> {
  const intestazioni: Record<string, string> = {
    "Content-Type": "text/html; charset=utf-8",
    "Cache-Control": "private, no-store",
    ...INTESTAZIONI_BASE,
  };
  // la scorciatoia del primo accesso: se la chiave e' giusta e non e'
  // mai stata usata, apre la stessa sessione firmata di una password
  // digitata — non una seconda porta che resta aperta per sempre
  const k = url.searchParams.get("k");
  if (k && !(await haSessione(richiesta, env))) {
    if (await consumaChiaveLink(env, k)) {
      intestazioni["Set-Cookie"] = cookieDiSessione(await creaGettone(env));
    }
  }
  return new Response(pagina, { headers: intestazioni });
}

async function accesso({ richiesta, env }: Contesto): Promise<Response> {
  const ip = indirizzoDi(richiesta);
  const sbagliati = await tentativiRecenti(env, ip);

  if (sbagliati >= TENTATIVI_MASSIMI) {
    // bloccato: non si controlla nemmeno la password, cosi' nemmeno il
    // tempo di risposta racconta se era giusta
    await attendi(ritardoPer(sbagliati));
    return respinto();
  }

  let password = "";
  try {
    password = String((await corpo<{ password?: string }>(richiesta)).password ?? "");
  } catch {
    password = "";
  }

  if (await passwordGiusta(env, password)) {
    await dimenticaTentativi(env, ip);
    return risposta({ dentro: true }, 200,
      { "Set-Cookie": cookieDiSessione(await creaGettone(env)) });
  }

  await segnaTentativo(env, ip);
  await attendi(ritardoPer(sbagliati));
  return respinto();
}

/**
 * Fuori, anche dal lato del server: il gettone presentato non vale piu',
 * nemmeno in una copia (vedi 'revocaGettone'). Resta una rotta aperta:
 * uscire con un gettone gia' scaduto o rotto non e' un errore, e il
 * cookie si cancella comunque. Se la revoca non riesce (tabella non
 * ancora creata) si esce lo stesso, come prima.
 */
async function esci({ richiesta, env }: Contesto): Promise<Response> {
  try {
    await revocaGettone(env, leggiCookie(richiesta, NOME_COOKIE));
  } catch (e) {
    console.error("revoca della sessione non riuscita", e);
  }
  return risposta({ dentro: false }, 200, { "Set-Cookie": cookieScaduto() });
}

// --------------------------------------------------------------------------
// il router
// --------------------------------------------------------------------------

export default {
  async fetch(richiesta: Request, env: Env,
              _contesto: ExecutionContext): Promise<Response> {
    const url = new URL(richiesta.url);

    for (const rotta of ROTTE) {
      if (rotta.metodo !== richiesta.method) continue;
      const parti = rotta.schema.exec(url.pathname);
      if (!parti) continue;

      if (rotta.protezione === "sessione" && !(await haSessione(richiesta, env))) {
        return respinto();
      }
      if (rotta.protezione === "chiave"
          && !chiaveSincronizzazioneGiusta(richiesta, env)) {
        return respinto();
      }

      try {
        return await rotta.gestore({ richiesta, env, url, parti });
      } catch (e) {
        // un Rifiuto e' un messaggio scritto da noi per chi ha chiesto
        // ("oggetto non trovato", "serve un titolo"): esce com'e', col
        // suo codice
        if (e instanceof dati.Rifiuto) {
          return risposta({ errore: e.message }, e.stato);
        }
        // il messaggio vero resta nei log del Worker: fuori non deve
        // uscire niente che descriva com'e' fatto il server
        console.error("rotta fallita", url.pathname, e);
        return risposta({ errore: "richiesta non riuscita" }, 400);
      }
    }
    // tutto il resto non esiste, e non diciamo nemmeno perche'
    return nonTrovato();
  },
} satisfies ExportedHandler<Env>;
