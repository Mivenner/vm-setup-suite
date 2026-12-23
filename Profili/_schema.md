# Profili VM Setup Suite

Un profilo e' un file JSON in questa cartella (i file che iniziano con `_` vengono ignorati). Tutte le sezioni sono facoltative.

**Profili di esempio e segnaposto:** se un profilo contiene `"Esempio": true` oppure valori segnaposto noti (server `\\SERVER`, dominio `azienda.local`, `TODO`, `DA SOSTITUIRE`, valori tra `<...>`) l'esecuzione viene **bloccata** con l'elenco dei campi da sostituire. Per renderlo eseguibile: sostituisci tutti i valori con quelli reali della sede e imposta `Esempio` a `false` (o rimuovi il campo). I profili `Ufficio.json` e `Produzione.json` forniti sono esempi da personalizzare.

```json
{
  "Nome": "Ufficio", "Descrizione": "PC amministrazione", "Esempio": false,   // true = esempio da personalizzare: blocca l'esecuzione
  "Apps": ["Google.Chrome", "7zip.7zip", {"Id": "Microsoft.Office", "Override": "/configure config.xml"}],   // ID winget (winget search <nome>)
  "RimuoviApp": ["Microsoft.XboxApp", "Clipchamp.Clipchamp"],        // nomi pacchetti Appx (Get-AppxPackage)
  "DebloatNuoviUtenti": true,                                          // Win11Debloat con -Sysprep (solo se il passo Debloat e' attivo)
  "Impostazioni": { "FusoOrario": "W. Europe Standard Time", "EstensioniFile": true, "FileNascosti": false, "EsploraFileSuQuestoPC": true,
                    "MenuContestualeClassico": true, "BarraSinistra": true, "RicercaBarra": 1, "NoWidget": true, "NoCopilot": true,
                    "NoSuggerimenti": true, "Telemetria": 1, "DesktopRemoto": false, "SMB1": false, "AvvioRapido": false, "Ibernazione": false,
                    "IndividuazioneRete": true, "DisattivaBlocco": false },
  "Energia": { "Piano": "Bilanciato|Prestazioni|Risparmio", "SpegnimentoSchermoMin": {"AC": 15, "DC": 5}, "SospensioneMin": {"AC": 0, "DC": 30}, "NoSospensioneDisco": true, "PulsanteAlimentazioneSpegne": true },
  "Stampanti": [ {"Nome": "HP Ufficio", "IP": "192.168.1.50", "Driver": "HP Universal Printing PCL 6", "InfPath": "\\\\server\\driver\\hpcu.inf", "Predefinita": true},
                 {"Condivisa": "\\\\SERVER\\Magazzino"} ],
  "Unita": [ {"Lettera": "S", "Percorso": "\\\\server\\dati"} ],
  "Utenti": [ {"Nome": "ufficio", "NomeCompleto": "Postazione ufficio", "Admin": false, "PasswordSenzaScadenza": false, "AccountSenzaScadenza": false, "Password": "lascia vuoto e inseriscila nella GUI"} ],   // default: password CON scadenza; senza scadenza solo con PasswordSenzaScadenza: true (sconsigliato)
  "Collegamenti": [ {"Nome": "Gestionale", "Url": "https://gestionale.azienda.it"}, {"Nome": "Documenti", "Percorso": "S:\\Documenti"} ],
  "Sfondo": "sfondo-aziendale.jpg"       // relativo alla cartella Profili o percorso assoluto
}
```
Per trovare gli ID: `winget search chrome`. Per i pacchetti Appx: `Get-AppxPackage | Select Name`.
Le password nel JSON sono sconsigliate: la GUI chiede quella del nuovo utente.
