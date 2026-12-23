# VM Setup Suite 1.0.1 — note di release

Prima release stabile dopo la revisione di sicurezza pre-pubblicazione dell'8 dicembre 2026. La versione è ora unica e coerente tra codice, build, installer e nome della release (il tag `v1.0.1` deve coincidere con la versione in `VMSetup.Engine.psm1`, altrimenti la build fallisce).

## Correzioni di sicurezza

- **Win11Debloat verificato**: il passo Debloat non scarica più il branch `master`. Scarica solo l'asset della release pinnata **2026.10.30** (commit `5d88bfe9ef2be5a8a643166a6400eb78a30c46ec`) e ne verifica lo SHA256 (`6830bf501d2740c3317133ac0ecdc2a3ab80ed7f6c83e7f0f20dc66afbf758a7`, coincidente con il `SHA256SUMS` ufficiale) prima di eseguire qualsiasi cosa. Se l'hash non corrisponde, il passo fallisce senza eseguire nulla. Il passo resta disattivato di default.
- **Chiave BitLocker fuori dal disco cifrato**: nessuna cartella predefinita su `C:`. La destinazione deve essere un'unità rimovibile o di rete; un percorso sul disco di sistema richiede una conferma esplicita con avviso bloccante (GUI) o `-BitLockerChiaveDiscoSistema` (CLI).
- **Profili di esempio bloccati**: Ufficio e Produzione sono marcati come esempi (`Esempio: true`) e contengono segnaposto (`\\SERVER`, `gamma.azienda.local`). L'esecuzione viene bloccata con l'elenco dei campi da sostituire finché il profilo non viene personalizzato. Documentato che Produzione attiva Desktop Remoto e disattiva il blocco schermo.
- **CLI sicura**: gli Id dei passi vengono validati (passo inesistente = errore chiaro, uscita 1); prima di applicare viene chiesta conferma (scrivi `SI`), saltabile solo con `-Force` per automazione/RMM; i fallimenti parziali sono riportati come tali con codice di uscita 2; i passi controllano i codici di uscita di `powercfg`, `tzutil`, `printui`, `pnputil` e Windows Update invece di registrare OK a vuoto.
- **Password con scadenza di default**: gli utenti locali non vengono più creati con `-PasswordNeverExpires -AccountNeverExpires` sempre attivi. Senza scadenza solo con `PasswordSenzaScadenza: true` nel profilo (o casella dedicata in GUI).
- **Punto di ripristino obbligatorio se richiesto**: se la creazione fallisce, l'esecuzione si ferma prima delle operazioni distruttive, salvo conferma esplicita a continuare (`-ContinuaSenzaRipristino` in CLI, casella dedicata in GUI). Se il ripristino è richiesto, Prerequisiti viene inserito anche se deselezionato.
- **Rimozione mappature persistenti**: nuovo passo `PuliziaPersistenti` che rimuove le chiavi Run di unità di rete e stampante predefinita (documentato che restano attive a ogni accesso finché non vengono rimosse).

## Altro

- Aggiunto file `LICENSE` (MIT, © 2026 vm technology); rimossa la dicitura «uso interno».
- Test Pester di regressione per validazione profili/segnaposto, validazione passi, codici di uscita, pin Win11Debloat, percorso chiave BitLocker, gate punto di ripristino e coerenza versione.
- README ampliato: requisiti reali, scelta del download, avviso SmartScreen, irreversibilità e rollback.

## Note

- Gli eseguibili **non sono firmati** Authenticode: Windows SmartScreen mostrerà un avviso al primo avvio (vedi README).
- Prima dell'uso su PC di produzione è consigliata una prova su una VM Windows pulita.
- Requisiti: Windows 10/11, privilegi di amministratore, Internet per app/Debloat/Windows Update, TPM pronto e edizione con BitLocker per il passo BitLocker, credenziali con diritti di join per il dominio.

- **Piano dry-run**: CLI `-Piano` e pulsante GUI «Mostra piano» elencano azioni, blocchi e avvisi senza modificare nulla. `-Force` salta solo la conferma CLI.
- **BitLocker stesso disco fisico**: anche un'altra partizione dello stesso SSD/HDD del sistema viene rifiutata senza conferma esplicita.
- **Profilo generico**: «Agente / tentata vendita» rinominato **Portatile**.
- **Verifica finale**: controllo in sola lettura degli oggetti creati; esiti verificabili solo dopo riavvio/accesso dichiarati N/D.
- **SHA256**: ogni asset di release ha il corrispondente file `.sha256`.

> Vetrina/sito: da aggiornare solo dopo prova su VM Windows pulita con snapshot (piano, applicazione profilo generico, riavvio, verifica). La Release GitHub non sostituisce quella prova.
