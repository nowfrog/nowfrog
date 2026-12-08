-- Quello che serve all'app nativa del telefono (nowfrog), e che la pagina
-- web non aveva mai chiesto. Tutto AGGIUNTO: nessuna colonna cambia
-- significato, nessuna riga si riscrive, e la sincronizzazione col
-- Surface non vede niente di nuovo (le due colonne di 'oggetto' qui
-- sotto non stanno in sincronizza.COLONNE, apposta).

-- I CONTATORI DEGLI ID. Prima l'id nuovo era MAX(id) + 1, letto e poi
-- scritto in due momenti: due richieste insieme (il telefono che ritenta
-- mentre la prima e' ancora in volo) prendevano lo stesso numero, e la
-- seconda falliva o — peggio, per le foto — riscriveva su R2 la miniatura
-- della prima. E un id cancellato tornava libero: l'oggetto nuovo
-- ereditava la pietra tombale di quello vecchio, e la sincronizzazione lo
-- seppelliva. Il contatore va solo avanti, e lo fa in una istruzione sola.
--
-- Il punto di partenza e' il piu' alto fra: un milione (lo spazio del
-- cloud, vedi dati.PRIMO_ID_CLOUD), l'id piu' alto gia' presente e quello
-- piu' alto gia' sepolto. 'max' a piu' argomenti in SQLite restituisce
-- NULL se anche uno solo e' NULL, da qui i COALESCE.
CREATE TABLE contatore (
    tabella  TEXT PRIMARY KEY,
    prossimo INTEGER NOT NULL
);

INSERT INTO contatore (tabella, prossimo) VALUES
  ('oggetto', max(1000000,
    COALESCE((SELECT MAX(id) + 1 FROM oggetto), 0),
    COALESCE((SELECT MAX(CAST(riga_id AS INTEGER)) + 1 FROM cancellazione
              WHERE tabella = 'oggetto'), 0))),
  ('annuncio', max(1000000,
    COALESCE((SELECT MAX(id) + 1 FROM annuncio), 0),
    COALESCE((SELECT MAX(CAST(riga_id AS INTEGER)) + 1 FROM cancellazione
              WHERE tabella = 'annuncio'), 0))),
  ('foto', max(1000000,
    COALESCE((SELECT MAX(id) + 1 FROM foto), 0),
    COALESCE((SELECT MAX(CAST(riga_id AS INTEGER)) + 1 FROM cancellazione
              WHERE tabella = 'foto'), 0)));

-- LE RICHIESTE GIA' ESEGUITE. Dal telefono, su rete mobile, la risposta
-- si perde piu' spesso della richiesta: l'app ritenta, e senza questa
-- tabella ogni tentativo creava un articolo in piu'. Il telefono manda
-- un 'rif' scelto da lui; se l'abbiamo gia' visto rispondiamo come la
-- prima volta, senza rifare niente.
CREATE TABLE richiesta (
    rif      TEXT PRIMARY KEY,
    risposta TEXT NOT NULL,
    quando   TEXT NOT NULL
);

-- LE SESSIONI CHIUSE. Il gettone e' firmato e vale da solo fino alla
-- scadenza: "esci" cancellava il cookie dal browser ma lo lasciava
-- valido per chiunque ne avesse una copia (un telefono perso, un backup).
-- Qui si segna il suo numero casuale fino a quando sarebbe scaduto da
-- solo; dopo la riga non serve piu' e si butta.
CREATE TABLE sessione_revocata (
    n     TEXT PRIMARY KEY,
    scade INTEGER NOT NULL
);

-- Quanto e' stato incassato per un oggetto SENZA annuncio (venduto a
-- mano, al mercatino). Con un annuncio l'importo va su
-- annuncio.prezzo_finale e viaggia; senza, finora si perdeva. Resta solo
-- qui finche' il Surface non lo aggiunge alle sue COLONNE.
ALTER TABLE oggetto ADD COLUMN prezzo_finale REAL;

-- Lo stato che l'oggetto aveva prima di entrare nel cestino. Ripristinare
-- lo rimetteva sempre 'in_vendita', anche una cosa che in vendita non era
-- mai stata. Solo del cloud: il Surface ha il suo modo di ricordarlo.
ALTER TABLE oggetto ADD COLUMN stato_prima TEXT;
