<!-- header -->
<p align="center"><img src="logo.png" width="96" alt="vm technology"></p>
<h1 align="center">VM Setup Suite</h1>
<p align="center">Prepara un PC Windows appena installato partendo da un profilo JSON: pulizia, app, impostazioni, stampanti, utenti, BitLocker.</p>
<p align="center">
  <a href="https://github.com/Mivenner/vm-setup-suite/actions/workflows/build.yml"><img src="https://github.com/Mivenner/vm-setup-suite/actions/workflows/build.yml/badge.svg" alt="Build"></a>
  <img src="https://img.shields.io/badge/Windows-10%20%7C%2011-0078D4" alt="Windows 10 | 11">
  <img src="https://img.shields.io/badge/PowerShell-5.1%20%7C%207-5391FE" alt="PowerShell 5.1 | 7">
</p>

**Download dell'ultima build (ogni asset ha il corrispondente `.sha256`):** [File singolo .cmd](https://github.com/Mivenner/vm-setup-suite/releases/latest/download/VMSetupSuite_Portable.cmd) · [Zip portable](https://github.com/Mivenner/vm-setup-suite/releases/latest/download/VMSetupSuite_Portable.zip) · [Installer](https://github.com/Mivenner/vm-setup-suite/releases/latest/download/VMSetupSuite_Setup.exe)

Altri strumenti vm technology: [Migration Suite](https://github.com/Mivenner/vm-migration-suite) · [Health Check](https://github.com/Mivenner/vm-health-check) · [Setup Suite](https://github.com/Mivenner/vm-setup-suite) · [Printer Manager](https://github.com/Mivenner/vm-printer-manager)

---

**Versione 1.0.1** — note di release in [`NoteDiRelease-1.0.1.md`](NoteDiRelease-1.0.1.md).

Prepara un PC Windows 10/11 appena installato in base a un **profilo** (Base, Ufficio, Portatile, Produzione, o i tuoi): rimozione app preinstallate, debloat opzionale (Win11Debloat), installazione app con winget, impostazioni Windows per l'utente corrente **e** per gli utenti futuri, energia, stampanti, unità di rete, utenti locali, collegamenti, sfondo, BitLocker, Windows Update, join al dominio.

- GUI: `VMSetupSuite.exe` (o `Avvia-GUI.cmd` dai sorgenti) — wizard in 4 passi.
- CLI: `Avvia-CLI.cmd -Profilo Base -NomePC UFF-01` (`-Lista` per profili e passi). **Dry-run:** `Avvia-CLI.cmd -Profilo Base -Piano` (o pulsante «Mostra piano» in GUI) elenca azioni, blocchi e avvisi **senza modificare nulla**. Prima di applicare chiede conferma (scrivi `SI`); `-Force` salta solo la conferma ed è pensato per automazione/RMM presidiata; continuare senza punto di ripristino richiede `-ContinuaSenzaRipristino`. Codici di uscita: **0** tutto ok, **2** qualche passo fallito (anche parzialmente), **1** errore fatale, di validazione o annullamento. Un Id di passo inesistente è un errore chiaro (uscita 1), non un successo a vuoto.
- Profili: cartella `Profili\` (JSON, vedi `_schema.md`). Copia un profilo, rinominalo e adattalo per sede/cliente. **Ufficio e Produzione sono esempi da personalizzare**: contengono segnaposto (server, stampante, gestionale) e l'esecuzione viene bloccata finché non li sostituisci con i valori reali e non imposti `Esempio` a `false`.
- Log e report: `C:\ProgramData\VMSetup\setup_<data>.log/.json`. A fine esecuzione una **verifica finale** in sola lettura controlla app, stampanti, utenti, collegamenti, sfondo, BitLocker e mappature; ciò che è verificabile solo dopo riavvio/accesso viene dichiarato N/D, non dato per riuscito.

## Requisiti reali

- Windows 10 o 11 (64 bit consigliato), **privilegi di amministratore**: la GUI chiede l'elevazione, la CLI va avviata da una console amministrativa.
- **Internet** per installazione app (winget), Debloat e Windows Update. Senza connessione quei passi non vengono eseguiti e l'esito finale li riporta come errori parziali (uscita 2 in CLI), non come successi.
- **BitLocker**: TPM pronto (`Get-Tpm` → `TpmReady`) ed edizione di Windows con BitLocker completo (Pro/Enterprise/Education); serve inoltre una cartella su unità rimovibile o di rete per la chiave di ripristino.
- **Dominio**: credenziali di un account con diritti di join al dominio Active Directory (chieste all'avvio, mai salvate nei profili).
- Server, stampanti condivise e percorsi indicati nel profilo devono essere raggiungibili dalla rete del PC; spazio sufficiente per il punto di ripristino.

## Quale download scegliere

| Download | Quando usarlo |
|----------|---------------|
| **File singolo `.cmd`** | Chiavetta da tecnico: doppio clic, nessuna installazione (si estrae in `%LOCALAPPDATA%\vmtechnology`). Per profili personalizzati metti una cartella `Profili\` accanto al `.cmd`. |
| **Zip portable** | Vuoi modificare i profili o gli script prima dell'uso: estrai, personalizza `Profili\*.json`, avvia `VMSetupSuite.exe` o `Avvia-GUI.cmd`. |
| **Installer** | PC/strumentazione stabile: installa in Programmi con voce nel menu Start. I profili stanno nella cartella di installazione (modifiche con diritti admin). |

## Avviso SmartScreen

Gli eseguibili **non sono firmati** con un certificato Authenticode: al primo avvio Windows SmartScreen può mostrare «PC protetto da Windows». Scarica solo dalle release ufficiali di questo repository (`github.com/Mivenner/vm-setup-suite`), poi «Ulteriori informazioni» → «Esegui comunque». Se l'avviso compare per un file scaricato da altre fonti, non eseguirlo.

## Cosa fa ogni passo
| Passo | Dettagli |
|------|----------|
| Prerequisiti | Verifica/installa winget, controlla Internet, punto di ripristino |
| Nome PC | `Rename-Computer` (attivo al riavvio) |
| Rimozione app | Appx e pacchetti provisioned elencati nel profilo (Xbox, Solitaire, Clipchamp, News, Copilot…) |
| Debloat | Scarica ed esegue [Win11Debloat](https://github.com/Raphire/Win11Debloat) `-RunDefaults -Silent -Sysprep`, **solo** dalla release pinnata e dopo verifica SHA256 (vedi sotto) |
| App | `winget install` per ogni ID (salta quelle già presenti); app aggiuntive dalla GUI |
| Impostazioni | Esplora file, menu classico, barra, Copilot/widget/suggerimenti, telemetria, RDP, SMB1, avvio rapido… scritte in HKCU e nell'hive `Default` |
| Energia | Piano, timeout schermo/sospensione, pulsante alimentazione |
| Stampanti | Driver (`pnputil`), porte IP, stampanti condivise **per macchina** (`printui /ga`), predefinita per tutti |
| Unità di rete | Script `net use` eseguito a ogni accesso di ogni utente (HKLM Run, persistente: vedi «Mappature persistenti») |
| Pulizia persistenti | Rimuove le chiavi Run di unità di rete e stampante predefinita create dai passi precedenti |
| Utenti | Creazione utenti locali (password dalla GUI); password **con scadenza** di default, senza scadenza solo se il profilo lo chiede (`PasswordSenzaScadenza`) |
| Collegamenti / Sfondo | Desktop pubblico; sfondo in `C:\Windows\Web\Wallpaper\VMTechnology` per utenti correnti e futuri |
| BitLocker | XTS-AES 256 solo spazio usato, TPM + chiave di ripristino salvata **fuori dal disco cifrato** (vedi sotto; anche su Entra ID se joinato) |
| Windows Update | Ricerca/scarica/installa via API Windows Update (COM) |
| Dominio | `Add-Computer` con credenziali richieste all'avvio |

## Punto di ripristino e mappature persistenti

- **Punto di ripristino:** se lo richiedi (default) e la creazione fallisce, l'esecuzione **si ferma prima delle operazioni distruttive** con un avviso evidente nel log. Per continuare consapevolmente senza rete di sicurezza: CLI `-ContinuaSenzaRipristino`, oppure in GUI la casella «Continua anche se il punto di ripristino non viene creato». Con `-NoRestorePoint` (o deselezionando la casella in GUI) il punto non viene richiesto e non c'è alcuno stop. Se il punto è richiesto, il passo Prerequisiti viene inserito anche se deselezionato: il gate non è aggirabile.
- **Mappature persistenti:** i passi Unità di rete e Stampanti creano chiavi `HKLM\...\Run` (`VMSetup-MappaUnita`, `VMSetup-StampantePredefinita`) e lo script `C:\ProgramData\VMSetup\MappaUnita.cmd`, che **restano attivi a ogni accesso di ogni utente** finché non li rimuovi. Per rimuoverli esegui il solo passo di pulizia: GUI «Rimozione mappature persistenti», oppure CLI `.\VMSetup.CLI.ps1 -Profilo Base -Passi PuliziaPersistenti`. Le unità già mappate nella sessione corrente restano fino alla disconnessione.

## Profili di esempio: attenzione

- **Ufficio** e **Produzione** contengono valori di esempio (`\\SERVER\Dati`, `\\SERVER\StampanteUfficio`, `http://gamma.azienda.local`) e sono marcati `"Esempio": true`. Al caricamento, GUI e CLI verificano i segnaposto: se ne trovano, **bloccano l'esecuzione** elencando i campi da sostituire. Personalizza il JSON con server, stampanti e indirizzi reali della sede, poi imposta `Esempio` a `false`.
- **Il profilo Produzione attiva Desktop Remoto** (`DesktopRemoto: true`, con apertura della regola firewall) **e disattiva il blocco schermo** (`DisattivaBlocco: true`): è pensato per postazioni condivise in reparto assistite da remoto, ma aumenta la superficie di attacco e lascia la sessione accessibile a chi passa. Valuta se è adatto alla postazione prima di usarlo; in caso contrario imposta entrambi a `false`.

## Chiave di ripristino BitLocker

La chiave di ripristino **non viene mai salvata in silenzio sul PC**, e non esiste una cartella predefinita su `C:`: se il passo BitLocker è attivo devi indicare una cartella su **unità rimovibile** (chiavetta USB) o **di rete** (es. `E:\ChiaviBitLocker`, `\\server\condivisione`). Una chiave salvata sul disco cifrato è inutile proprio quando serve: se il disco si guasta o Windows non si avvia, non è raggiungibile e i dati cifrati vanno persi.

- GUI: il campo «Salva chiave BitLocker in» parte vuoto; se scegli un percorso sul disco di sistema o su un'altra partizione dello stesso disco fisico compare un avviso bloccante che spiega il rischio e richiede una conferma esplicita.
- CLI: `-BitLockerKeyFolder` è obbligatorio con BitLocker; un percorso sul disco di sistema o su un'altra partizione dello stesso disco fisico viene rifiutato, salvo la conferma esplicita `-BitLockerChiaveDiscoSistema` (in quel caso sposta subito la chiave su un supporto esterno).
- Se il PC è joinato a Entra ID, la chiave viene salvata anche lì, ma questo non sostituisce la copia esterna.

## Win11Debloat: versione pinnata e verificata

Il passo Debloat **non** scarica mai il branch `master`. Scarica solo l'asset della release fissata nel codice (`Get-SsWin11DebloatPin` in `VMSetup.Engine.psm1`) e ne verifica lo SHA256 prima di estrarre o eseguire qualsiasi cosa: se l'hash non corrisponde, l'archivio viene eliminato e il passo fallisce senza eseguire nulla.

- Versione pinnata: **2026.10.30** (commit `5d88bfe9ef2be5a8a643166a6400eb78a30c46ec`)
- URL: `https://github.com/Raphire/Win11Debloat/releases/download/2026.10.30/Win11Debloat.zip`
- SHA256 atteso: `6830bf501d2740c3317133ac0ecdc2a3ab80ed7f6c83e7f0f20dc66afbf758a7` (coincide con il file `SHA256SUMS` pubblicato nella stessa release e con il digest mostrato da GitHub per l'asset)

Per aggiornare il pin: scegli una nuova release su <https://github.com/Raphire/Win11Debloat/releases>, scarica `Win11Debloat.zip` e `SHA256SUMS`, verifica che l'hash calcolato in locale (`Get-FileHash`) coincida con `SHA256SUMS`, poi aggiorna versione, commit, URL e hash nel motore e in questa sezione, e riesegui i test. Lo script viene eseguito con `-ExecutionPolicy Bypass` solo per quel processo e solo dopo la verifica dell'hash; resta comunque codice di terze parti che modifica il sistema: il passo è disattivato di default e va attivato consapevolmente.

## Irreversibilità e rollback

Fai sempre una prova su una VM o un PC di test prima dell'uso in produzione, e un backup dei dati. In sintesi:

- **Punto di ripristino** (default attivo): copre impostazioni e registro, ma non disinstalla le app installate con winget, non annulla BitLocker, rinomina o join al dominio. Se la sua creazione fallisce, l'esecuzione si ferma prima delle operazioni distruttive (salvo conferma esplicita).
- **Rimozione app e Debloat**: le app Appx rimosse sono reinstallabili da Microsoft Store; molte impostazioni del Debloat sono reversibili riaprendo Win11Debloat o a mano. Non è un rollback automatico completo.
- **BitLocker**: disattivabile da «Gestione BitLocker» (decifratura del disco). Senza chiave di ripristino o TPM funzionante i dati cifrati non sono recuperabili: conserva la chiave fuori dal PC.
- **Nome PC e dominio**: rinomina ripetibile; il PC può essere rimosso dal dominio da un amministratore.
- **Utenti creati**: rimovibili da Impostazioni/account locali.
- **Unità di rete e stampante predefinita**: persistono a ogni accesso finché non esegui il passo `PuliziaPersistenti`.
- **Log e report** in `C:\ProgramData\VMSetup\` documentano cosa è stato fatto, passo per passo.

## Build
`.\Build.ps1` (PS2EXE + Inno Setup 6) oppure push su GitHub: il workflow produce exe, zip portable e Setup, e aggiorna la release `latest`. La versione viene dal codice (`$script:Version` in `VMSetup.Engine.psm1`): un tag `v*` diverso dalla versione nel codice fa fallire la build. Le note della release per tag sono in `NoteDiRelease-<versione>.md`.

## Licenza
MIT — vedi [`LICENSE`](LICENSE). Win11Debloat (passo opzionale) è un progetto di terze parti (Raphire) distribuito con licenza MIT; viene scaricato a runtime dalla sua release ufficiale pinnata, non è incluso in questo repository.
