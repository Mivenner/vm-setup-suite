#Requires -Version 5.1
<#
.SYNOPSIS
    VM Setup Suite - Motore v1.0.1: prepara un PC Windows 10/11 appena installato in base a un profilo JSON.
.DESCRIPTION
    Passi idempotenti (rieseguibili senza danni), ognuno isolato e loggato:
      Prerequisiti (winget, punto di ripristino) - Nome PC - Rimozione app preinstallate - Debloat (Win11Debloat di Raphire,
      opzionale) - Installazione app (winget) - Impostazioni Windows (correnti + utente predefinito) - Energia - Stampanti
      (driver, porte IP, condivise per-macchina) - Unita' di rete (per tutti gli utenti) - Utenti locali - Collegamenti -
      Sfondo - BitLocker - Windows Update - Dominio (opzionale) - Riavvio.
    I profili stanno in Profili\*.json (vedi Profili\_schema.md). Log e report in C:\ProgramData\VMSetup\.
.NOTES
    (c) 2026 vm technology - distribuito con licenza MIT (vedi file LICENSE). Richiede privilegi di amministratore.
#>
Set-StrictMode -Version 2.0
$script:Version = '1.0.1'
$script:LogCallback = $null; $script:ProgCallback = $null; $script:CancelRef = $null
$script:LogDir = Join-Path $(if ($env:ProgramData) { $env:ProgramData } elseif ($env:TEMP) { $env:TEMP } else { [IO.Path]::GetTempPath() }) 'VMSetup'
$script:LogFile = $null
$script:RebootNeeded = $false
$script:Internet = $false
$script:HasWinget = $false
$script:DefaultPrinter = $null
$script:RestorePointFailed = $false

function Initialize-SsCallbacks { param([scriptblock]$OnLog, [scriptblock]$OnProgress, [ref]$Cancel) $script:LogCallback = $OnLog; $script:ProgCallback = $OnProgress; $script:CancelRef = $Cancel }
function Write-SsLog {
    param([string]$Message, [ValidateSet('INFO','OK','WARN','ERROR','STEP')][string]$Level = 'INFO')
    $line = "{0} [{1,-5}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    if ($script:LogFile) { try { Add-Content -LiteralPath $script:LogFile -Value $line -Encoding UTF8 } catch {} }
    if ($script:LogCallback) { try { & $script:LogCallback $Level $Message } catch {} }
}
function Write-SsProgress { param([double]$Percent, [string]$Status) if ($script:ProgCallback) { try { & $script:ProgCallback $Percent $Status } catch {} } }
function Test-SsCancelled { if ($script:CancelRef -and $script:CancelRef.Value) { throw [System.OperationCanceledException]::new('Annullato dall''utente.') } }
function Test-SsAdmin { ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) }
function Test-SsInternet { try { return [bool](Test-Connection -ComputerName 1.1.1.1 -Count 1 -Quiet -ErrorAction SilentlyContinue) } catch { return $false } }

# ------------------------------------------------------------------------------
#  PROFILI
# ------------------------------------------------------------------------------
function Get-SsProfiles {
    <# Legge Profili\*.json (esclusi quelli che iniziano con _). Ritorna oggetti con Nome, Descrizione, File, Dati. #>
    param([string]$Folder)
    $list = @()
    foreach ($f in Get-ChildItem -LiteralPath $Folder -Filter *.json -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike '_*' }) {
        try { $d = Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json; $list += [pscustomobject]@{ Nome = $(if ($d.PSObject.Properties['Nome']) { $d.Nome } else { $f.BaseName }); Descrizione = $(if ($d.PSObject.Properties['Descrizione']) { $d.Descrizione } else { '' }); File = $f.FullName; Dati = $d } }
        catch { Write-SsLog -Level WARN -Message "Profilo non valido $($f.Name): $($_.Exception.Message)" }
    }
    return $list
}
function Get-SsProp { param($Obj, [string]$Name, $Default = $null) if ($null -ne $Obj -and $Obj.PSObject.Properties[$Name]) { return $Obj.$Name } ; return $Default }
function Get-SsOpt { param($Opt, [string]$Name, $Default = $null) if ($Opt -is [hashtable]) { if ($Opt.ContainsKey($Name)) { return $Opt[$Name] } ; return $Default } ; return Get-SsProp $Opt $Name $Default }

# ------------------------------------------------------------------------------
#  VALIDAZIONE PROFILI: i segnaposto di esempio bloccano l'esecuzione
# ------------------------------------------------------------------------------
$script:PlaceholderPatterns = @(
    [pscustomobject]@{ Pattern = '\\\\SERVER(\b|\\)'; Etichetta = 'server di esempio (\\SERVER)' }
    [pscustomobject]@{ Pattern = 'gamma\.azienda\.local'; Etichetta = 'gestionale di esempio (gamma.azienda.local)' }
    [pscustomobject]@{ Pattern = '\.azienda\.local\b'; Etichetta = 'dominio di esempio (azienda.local)' }
    [pscustomobject]@{ Pattern = '(?i)\b(TODO|DA SOSTITUIRE|SEGNAPOSTO)\b'; Etichetta = 'segnaposto da sostituire' }
    [pscustomobject]@{ Pattern = '<[^<>\s]+>'; Etichetta = 'segnaposto tra parentesi angolari' }
)
function Get-SsProfilePlaceholders {
    <# Scansione ricorsiva dei valori operativi del profilo. Ritorna elenco @{Campo; Valore; Segnaposto}. Nome/Descrizione di radice sono metadati e non vengono scansionati. #>
    param($ProfileData, [string]$Path = '')
    $found = @()
    if ($null -eq $ProfileData) { return $found }
    if ($Path -eq '' -and (Get-SsProp $ProfileData 'Esempio' $false)) {
        $found += [pscustomobject]@{ Campo = 'Esempio'; Valore = 'true'; Segnaposto = 'profilo marcato come esempio da personalizzare' }
    }
    if ($ProfileData -is [string]) {
        foreach ($pp in $script:PlaceholderPatterns) {
            if ($ProfileData -match $pp.Pattern) { $found += [pscustomobject]@{ Campo = $Path; Valore = $ProfileData; Segnaposto = $pp.Etichetta }; break }
        }
        return $found
    }
    if ($ProfileData -is [System.Collections.IEnumerable]) {
        $i = 0
        foreach ($item in $ProfileData) { $found += @(Get-SsProfilePlaceholders -ProfileData $item -Path ("{0}[{1}]" -f $Path, $i)); $i++ }
        return $found
    }
    if ($ProfileData.PSObject -and $ProfileData.PSObject.Properties) {
        foreach ($prop in $ProfileData.PSObject.Properties) {
            if ($Path -eq '' -and $prop.Name -in 'Nome', 'Descrizione', 'Esempio') { continue }
            $child = if ($Path) { "$Path.$($prop.Name)" } else { $prop.Name }
            $found += @(Get-SsProfilePlaceholders -ProfileData $prop.Value -Path $child)
        }
    }
    return $found
}
# ------------------------------------------------------------------------------
#  FALLIMENTI PARZIALI, VALIDAZIONE PASSI E CODICI DI USCITA
#  Un passo che incontra un errore non fatale lo registra con Add-SsStepFailure:
#  l'orchestratore lo riporta come ERRORE (mai OK) e il codice di uscita diventa 2.
# ------------------------------------------------------------------------------
$script:CurrentStepFailures = @()
function Clear-SsStepFailures { $script:CurrentStepFailures = @() }
function Add-SsStepFailure {
    param([Parameter(Mandatory)][string]$Message)
    $script:CurrentStepFailures += $Message
    Write-SsLog -Level WARN -Message $Message
}
function Get-SsStepFailures { return @($script:CurrentStepFailures) }
function Test-SsLastExitCode {
    <# Controlla $LASTEXITCODE dopo un comando nativo: se diverso da 0 registra un fallimento parziale. #>
    param([Parameter(Mandatory)][string]$Descrizione)
    if ($null -eq $LASTEXITCODE) { return $true }
    if ($LASTEXITCODE -ne 0) { Add-SsStepFailure "$Descrizione`: codice di uscita $LASTEXITCODE."; return $false }
    return $true
}
function Get-SsInvalidStepIds {
    param([string[]]$StepIds)
    $valid = @((Get-SsSteps).Id)
    return @($StepIds | Where-Object { $valid -notcontains $_ })
}
function Assert-SsStepIds {
    param([string[]]$StepIds)
    if (-not $StepIds -or $StepIds.Count -eq 0) { throw 'Nessun passo selezionato.' }
    $invalid = @(Get-SsInvalidStepIds -StepIds $StepIds)
    if ($invalid.Count -gt 0) {
        throw ("Passi non validi: {0}. Passi disponibili: {1}." -f ($invalid -join ', '), ((Get-SsSteps).Id -join ', '))
    }
}
function Test-SsRestorePointGate {
    <# $true = bisogna fermarsi: ripristino richiesto ma non creato e nessuna conferma a continuare. #>
    param([bool]$Requested, [bool]$Failed, [bool]$ContinueWithoutRestore)
    return ($Requested -and $Failed -and -not $ContinueWithoutRestore)
}
function Get-SsExitCode {
    <# 0 = tutto ok, 2 = qualche passo fallito (anche parzialmente), 1 = errore fatale. #>
    param([int]$ErrorCount = 0, [switch]$Fatal)
    if ($Fatal) { return 1 }
    if ($ErrorCount -gt 0) { return 2 }
    return 0
}
function Assert-SsProfileValid {
    <# Blocca l'esecuzione se il profilo contiene segnaposto o e' marcato come esempio. #>
    param([Parameter(Mandatory)]$ProfileData, [string]$ProfileName = '')
    $found = @(Get-SsProfilePlaceholders -ProfileData $ProfileData)
    if ($found.Count -gt 0) {
        $elenco = ($found | ForEach-Object { "{0} = '{1}' ({2})" -f $_.Campo, $_.Valore, $_.Segnaposto }) -join '; '
        throw "Profilo '$ProfileName' non eseguibile: contiene segnaposto da sostituire con i valori reali della sede: $elenco. Personalizza il file JSON nella cartella Profili e, dopo aver sostituito tutti i valori, imposta Esempio a false (o rimuovi il campo)."
    }
}
function Get-SsEngineVersion { return $script:Version }

# ------------------------------------------------------------------------------
#  WIN11DEBLOAT: versione pinnata e verificata (mai il branch master)
#  Pin: release ufficiale 2026.10.30 (commit 5d88bfe9ef2be5a8a643166a6400eb78a30c46ec),
#  asset Win11Debloat.zip. L'hash SHA256 qui sotto coincide con il file SHA256SUMS
#  pubblicato nella stessa release e con il digest mostrato da GitHub per l'asset.
#  Per aggiornare: scegliere una nuova release su github.com/Raphire/Win11Debloat/releases,
#  scaricare Win11Debloat.zip e SHA256SUMS, verificare che l'hash calcolato in locale
#  (Get-FileHash) coincida con SHA256SUMS, poi aggiornare versione, commit, URL e hash
#  qui sotto e nel README, e rieseguire i test (Tests\VMSetup.Engine.Tests.ps1).
# ------------------------------------------------------------------------------
$script:Win11DebloatVersion = '2026.10.30'
$script:Win11DebloatCommit = '5d88bfe9ef2be5a8a643166a6400eb78a30c46ec'
$script:Win11DebloatUrl = 'https://github.com/Raphire/Win11Debloat/releases/download/2026.10.30/Win11Debloat.zip'
$script:Win11DebloatSha256 = '6830bf501d2740c3317133ac0ecdc2a3ab80ed7f6c83e7f0f20dc66afbf758a7'
function Get-SsWin11DebloatPin {
    [pscustomobject]@{ Versione = $script:Win11DebloatVersion; Commit = $script:Win11DebloatCommit; Url = $script:Win11DebloatUrl; Sha256 = $script:Win11DebloatSha256 }
}
function Test-SsFileSha256 {
    <# $true solo se il file esiste e il suo SHA256 coincide con quello atteso. #>
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Expected)
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    $actual = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
    return ($actual -eq $Expected.Trim().ToUpperInvariant())
}

# ------------------------------------------------------------------------------
#  CHIAVE BITLOCKER: mai in silenzio sul disco cifrato
# ------------------------------------------------------------------------------
function Test-SsPathOnSystemDrive {
    <# $true se il percorso sta sul disco di sistema. UNC (\\server\share) = rete = fuori dal disco. #>
    param([string]$Path, [string]$SystemDrive = $env:SystemDrive)
    if (-not $Path) { return $false }
    $p = $Path.Trim()
    if ($p -match '^\\\\') { return $false }
    if (-not $SystemDrive) { return $false }
    $sys = $SystemDrive.Trim().TrimEnd('\').ToUpperInvariant()
    if ($sys -notmatch '^[A-Z]:$') { $sys = $sys.TrimEnd(':') + ':' }
    return ($p.ToUpperInvariant().StartsWith($sys + '\') -or $p.ToUpperInvariant() -eq $sys)
}
function Get-SsDriveDiskNumber {
    <# Numero disco fisico di una lettera (C:, D:): $null se non determinabile. #>
    param([string]$Drive)
    if (-not $Drive -or $Drive -notmatch '^[A-Za-z]:') { return $null }
    try { $part = Get-Partition -DriveLetter $Drive.Substring(0,1) -ErrorAction Stop; return [int]$part.DiskNumber } catch { return $null }
}
function Test-SsBitLockerKeyOnSystemDisk {
    <# $true se la cartella sta sul disco fisico di sistema, anche su altra partizione (es. D: sullo stesso SSD di C:). #>
    param([string]$Folder, [string]$SystemDrive = $env:SystemDrive, $KeyDiskNumber = $null, $SystemDiskNumber = $null)
    if (Test-SsPathOnSystemDrive -Path $Folder -SystemDrive $SystemDrive) { return $true }
    if (-not $Folder -or $Folder.Trim() -match '^\\\\') { return $false }
    if ($null -eq $KeyDiskNumber) { $KeyDiskNumber = Get-SsDriveDiskNumber -Drive $Folder.Trim() }
    if ($null -eq $SystemDiskNumber) { $SystemDiskNumber = Get-SsDriveDiskNumber -Drive $SystemDrive }
    return ($null -ne $KeyDiskNumber -and $null -ne $SystemDiskNumber -and [int]$KeyDiskNumber -eq [int]$SystemDiskNumber)
}
function Test-SsBitLockerKeyFolder {
    <#
    Ritorna $null se la cartella per la chiave di ripristino e' accettabile, altrimenti
    il messaggio di errore bloccante. La chiave NON deve stare (in silenzio) sul disco
    cifrato: se il disco si guasta o Windows non si avvia, la chiave li' sopra e' irraggiungibile.
    #>
    param([string]$Folder, [switch]$AllowSystemDrive, [string]$SystemDrive = $env:SystemDrive, $KeyDiskNumber = $null, $SystemDiskNumber = $null)
    if (-not $Folder -or -not $Folder.Trim()) {
        return 'Cartella per la chiave di ripristino BitLocker non indicata: indica un percorso su unita'' rimovibile o di rete (es. chiavetta USB o \\server\condivisione). La chiave non viene mai salvata in automatico sul PC.'
    }
    if ((Test-SsBitLockerKeyOnSystemDisk -Folder $Folder -SystemDrive $SystemDrive -KeyDiskNumber $KeyDiskNumber -SystemDiskNumber $SystemDiskNumber) -and -not $AllowSystemDrive) {
        return "La cartella '$Folder' sta sullo stesso disco fisico del sistema ($SystemDrive), anche se su un'altra partizione: se il disco si guasta o Windows non si avvia, la chiave salvata li' non sara' raggiungibile e i dati andranno persi. Scegli un'unita' rimovibile o di rete, oppure conferma esplicitamente di volerla salvare comunque sullo stesso disco."
    }
    return $null
}

# ------------------------------------------------------------------------------
#  UTILITA' REGISTRO (utente corrente + utente predefinito per i nuovi profili)
# ------------------------------------------------------------------------------
function Set-SsReg {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)]$Value, [string]$Type = 'DWord')
    if (-not (Test-Path -LiteralPath $Path)) { New-Item -Path $Path -Force | Out-Null }
    New-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -PropertyType $Type -Force | Out-Null
}
function Set-SsUserReg {
    <# Scrive la stessa chiave in HKCU e nell'hive dell'utente predefinito (C:\Users\Default\NTUSER.DAT), cosi' vale per gli utenti futuri. #>
    param([Parameter(Mandatory)][string]$RelPath, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)]$Value, [string]$Type = 'DWord')
    Set-SsReg -Path "HKCU:\$RelPath" -Name $Name -Value $Value -Type $Type
    if ($script:DefaultHive) { Set-SsReg -Path "Registry::HKEY_USERS\$($script:DefaultHive)\$RelPath" -Name $Name -Value $Value -Type $Type }
}
$script:DefaultHive = $null
function Mount-SsDefaultHive {
    $dat = Join-Path $env:SystemDrive 'Users\Default\NTUSER.DAT'
    if (-not (Test-Path -LiteralPath $dat)) { return }
    $name = 'VMSETUP_DEFAULT'
    $p = Start-Process reg.exe -ArgumentList @('load', "HKU\$name", "`"$dat`"") -Wait -PassThru -WindowStyle Hidden
    if ($p.ExitCode -eq 0) { $script:DefaultHive = $name } else { Write-SsLog -Level WARN -Message 'Hive utente predefinito non montabile: le impostazioni varranno solo per l''utente corrente.' }
}
function Dismount-SsDefaultHive {
    if (-not $script:DefaultHive) { return }
    [gc]::Collect(); [gc]::WaitForPendingFinalizers()
    for ($i = 1; $i -le 5; $i++) { $p = Start-Process reg.exe -ArgumentList @('unload', "HKU\$($script:DefaultHive)") -Wait -PassThru -WindowStyle Hidden; if ($p.ExitCode -eq 0) { break }; Start-Sleep -Milliseconds (400 * $i) }
    $script:DefaultHive = $null
}

# ------------------------------------------------------------------------------
#  PASSI
# ------------------------------------------------------------------------------
function Step-Prerequisiti {
    param($P, $Opt)
    if (-not (Test-SsAdmin)) { throw 'Servono privilegi di amministratore.' }
    $script:Internet = Test-SsInternet
    Write-SsLog ("Internet: {0}" -f $(if ($script:Internet) { 'disponibile' } else { 'NON disponibile (app, debloat e update verranno saltati)' }))
    $wg = Get-Command winget.exe -ErrorAction SilentlyContinue
    if (-not $wg) {
        Write-SsLog -Level WARN -Message 'winget non trovato: provo a registrare App Installer...'
        try { Add-AppxPackage -RegisterByFamilyName -MainPackage Microsoft.DesktopAppInstaller_8wekyb3d8bbwe -ErrorAction Stop; $wg = Get-Command winget.exe -ErrorAction SilentlyContinue } catch {}
        if (-not $wg -and $script:Internet) {
            try {
                $tmp = Join-Path $env:TEMP 'AppInstaller.msixbundle'
                Invoke-WebRequest -Uri 'https://aka.ms/getwinget' -OutFile $tmp -UseBasicParsing
                Add-AppxPackage -Path $tmp -ErrorAction Stop; $wg = Get-Command winget.exe -ErrorAction SilentlyContinue
            } catch { Write-SsLog -Level WARN -Message "Installazione winget fallita: $($_.Exception.Message)" }
        }
    }
    $script:HasWinget = [bool]$wg
    if ($wg) { $v = (& winget.exe --version 2>$null); Write-SsLog -Level OK -Message "winget $v disponibile" } else { Write-SsLog -Level WARN -Message 'winget non disponibile: le app non verranno installate.' }
    $script:RestorePointFailed = $false
    if ($Opt.PuntoRipristino) {
        try { Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction SilentlyContinue; Checkpoint-Computer -Description 'VM Setup Suite - prima della configurazione' -RestorePointType MODIFY_SETTINGS -ErrorAction Stop; Write-SsLog -Level OK -Message 'Punto di ripristino creato.' }
        catch { $script:RestorePointFailed = $true; Write-SsLog -Level WARN -Message "ATTENZIONE: punto di ripristino NON creato: $($_.Exception.Message) Senza conferma esplicita l'esecuzione si fermera' prima delle operazioni distruttive." }
    }
}

function Step-NomePC {
    param($P, $Opt)
    $nome = $Opt.NomePC
    if (-not $nome) { Write-SsLog 'Nome PC non specificato: invariato.'; return }
    if ($nome -eq $env:COMPUTERNAME) { Write-SsLog "Nome PC gia' $nome."; return }
    if ($nome -notmatch '^[A-Za-z0-9\-]{1,15}$') { throw "Nome PC non valido: '$nome' (max 15 caratteri, lettere/numeri/trattino)." }
    Rename-Computer -NewName $nome -Force -ErrorAction Stop
    $script:RebootNeeded = $true
    Write-SsLog -Level OK -Message "Nome PC impostato a $nome (attivo dopo il riavvio)."
}

function Step-RimuoviApp {
    param($P, $Opt)
    $list = @(Get-SsProp $P 'RimuoviApp' @())
    if ($list.Count -eq 0) { Write-SsLog 'Nessuna app da rimuovere nel profilo.'; return }
    $n = 0
    foreach ($id in $list) {
        Test-SsCancelled
        try {
            $pk = @(Get-AppxPackage -AllUsers -Name $id -ErrorAction SilentlyContinue)
            foreach ($x in $pk) { Remove-AppxPackage -Package $x.PackageFullName -AllUsers -ErrorAction SilentlyContinue }
            $prov = @(Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue | Where-Object DisplayName -like $id)
            foreach ($x in $prov) { Remove-AppxProvisionedPackage -Online -PackageName $x.PackageName -ErrorAction SilentlyContinue | Out-Null }
            if ($pk.Count -or $prov.Count) { $n++; Write-SsLog "Rimossa: $id" }
        } catch { Add-SsStepFailure "Rimozione $id fallita: $($_.Exception.Message)" }
    }
    Write-SsLog -Level $(if (@(Get-SsStepFailures).Count) { 'WARN' } else { 'OK' }) -Message "App preinstallate rimosse: $n."
}

function Step-Debloat {
    <#
    Esegue Win11Debloat (Raphire) con i default + Sysprep (nuovi utenti). Richiede Internet.
    Sicurezza: scarica SOLO l'asset della release pinnata (vedi Get-SsWin11DebloatPin) e ne
    verifica lo SHA256 prima di estrarre/eseguire qualsiasi cosa. Se l'hash non corrisponde
    il passo fallisce e nulla viene eseguito. -ExecutionPolicy Bypass vale solo per quel
    processo e solo su codice il cui hash e' stato verificato.
    #>
    param($P, $Opt)
    if (-not $script:Internet) { throw 'Debloat non eseguito: nessuna connessione Internet.' }
    $pin = Get-SsWin11DebloatPin
    $dir = Join-Path $env:TEMP 'Win11Debloat'
    $zip = Join-Path $env:TEMP 'Win11Debloat.zip'
    Write-SsLog "Download Win11Debloat $($pin.Versione) (commit $($pin.Commit)) da $($pin.Url)"
    Invoke-WebRequest -Uri $pin.Url -OutFile $zip -UseBasicParsing
    if (-not (Test-SsFileSha256 -Path $zip -Expected $pin.Sha256)) {
        $actual = try { (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash } catch { 'non calcolabile' }
        Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue
        throw "Verifica SHA256 di Win11Debloat fallita (atteso $($pin.Sha256), ottenuto $actual): archivio eliminato, nessuna esecuzione."
    }
    Write-SsLog -Level OK -Message "SHA256 di Win11Debloat verificato ($($pin.Sha256))."
    if (Test-Path $dir) { Remove-Item $dir -Recurse -Force }
    Expand-Archive -Path $zip -DestinationPath $dir -Force
    $ps1 = Get-ChildItem -Path $dir -Filter Win11Debloat.ps1 -Recurse | Select-Object -First 1
    if (-not $ps1) { throw 'Win11Debloat.ps1 non trovato nell''archivio verificato.' }
    $psArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$($ps1.FullName)`"", '-RunDefaults', '-Silent')
    if (Get-SsProp $P 'DebloatNuoviUtenti' $true) { $psArgs += '-Sysprep' }
    Write-SsLog "Avvio Win11Debloat $($pin.Versione) ($($ps1.Directory.Name))..."
    $p = Start-Process powershell.exe -ArgumentList $psArgs -Wait -PassThru -WindowStyle Hidden
    if ($p.ExitCode -ne 0) { throw "Win11Debloat terminato con codice di uscita $($p.ExitCode)." }
    Write-SsLog -Level OK -Message "Win11Debloat $($pin.Versione) completato (codice 0)."
}

function Step-InstallaApp {
    param($P, $Opt)
    $apps = @(Get-SsProp $P 'Apps' @())
    if ($Opt.AppsExtra) { $apps += $Opt.AppsExtra }
    if ($apps.Count -eq 0) { Write-SsLog 'Nessuna app nel profilo.'; return }
    if (-not $script:HasWinget -or -not $script:Internet) { Add-SsStepFailure "Installazione app non eseguita (winget: $($script:HasWinget), Internet: $($script:Internet))."; return }
    $i = 0; $ok = 0; $fail = @()
    foreach ($app in $apps) {
        Test-SsCancelled; $i++
        $id = $app; $extra = @()
        if ($app -is [pscustomobject]) { $id = $app.Id; if ($app.PSObject.Properties['Override']) { $extra = @('--override', $app.Override) } }
        Write-SsProgress -Percent -1 -Status ("App {0}/{1}: {2}" -f $i, $apps.Count, $id)
        $listed = & winget.exe list --id $id -e --accept-source-agreements 2>$null | Out-String
        if ($listed -match [regex]::Escape($id)) { Write-SsLog "$id gia' installata."; $ok++; continue }
        $out = & winget.exe install --id $id -e --silent --accept-package-agreements --accept-source-agreements --disable-interactivity @extra 2>&1 | Out-String
        $code = $LASTEXITCODE
        if ($code -eq 0 -or $out -match 'Installazione completata|Successfully installed|already installed|gia'' installat') { $ok++; Write-SsLog -Level OK -Message "$id installata." }
        else { $fail += $id; Write-SsLog -Level WARN -Message ("{0}: codice {1} - {2}" -f $id, $code, (($out -split "`n" | Where-Object { $_ -match '\S' } | Select-Object -Last 1) -join '').Trim()) }
    }
    if ($fail.Count) { Add-SsStepFailure ("App non installate: {0}." -f ($fail -join ', ')) }
    Write-SsLog -Level $(if ($fail.Count) { 'WARN' } else { 'OK' }) -Message ("App: {0} ok, {1} fallite{2}" -f $ok, $fail.Count, $(if ($fail.Count) { ': ' + ($fail -join ', ') } else { '' }))
}

function Step-Impostazioni {
    param($P, $Opt)
    $s = Get-SsProp $P 'Impostazioni'
    if (-not $s) { Write-SsLog 'Nessuna impostazione nel profilo.'; return }
    Mount-SsDefaultHive
    try {
        $tz = Get-SsProp $s 'FusoOrario'; if ($tz) { & tzutil.exe /s "$tz" | Out-Null; if (Test-SsLastExitCode "tzutil /s $tz") { Write-SsLog "Fuso orario: $tz" } }
        if ($null -ne (Get-SsProp $s 'EstensioniFile')) { Set-SsUserReg 'Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'HideFileExt' $(if ($s.EstensioniFile) { 0 } else { 1 }) }
        if ($null -ne (Get-SsProp $s 'FileNascosti')) { Set-SsUserReg 'Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'Hidden' $(if ($s.FileNascosti) { 1 } else { 2 }) }
        if (Get-SsProp $s 'EsploraFileSuQuestoPC') { Set-SsUserReg 'Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'LaunchTo' 1 }
        if (Get-SsProp $s 'MenuContestualeClassico') { Set-SsUserReg 'Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32' '(default)' '' 'String' }
        if (Get-SsProp $s 'BarraSinistra') { Set-SsUserReg 'Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarAl' 0 }
        if ($null -ne (Get-SsProp $s 'RicercaBarra')) { Set-SsUserReg 'Software\Microsoft\Windows\CurrentVersion\Search' 'SearchboxTaskbarMode' ([int]$s.RicercaBarra) }
        if (Get-SsProp $s 'NoWidget') { Set-SsUserReg 'Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarDa' 0; Set-SsReg 'HKLM:\SOFTWARE\Policies\Microsoft\Dsh' 'AllowNewsAndInterests' 0 }
        if (Get-SsProp $s 'NoCopilot') { Set-SsUserReg 'Software\Policies\Microsoft\Windows\WindowsCopilot' 'TurnOffWindowsCopilot' 1; Set-SsReg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot' 'TurnOffWindowsCopilot' 1 }
        if (Get-SsProp $s 'NoSuggerimenti') {
            foreach ($n in 'SubscribedContent-338388Enabled','SubscribedContent-338389Enabled','SubscribedContent-353694Enabled','SubscribedContent-353696Enabled','SubscribedContent-310093Enabled','SilentInstalledAppsEnabled','SystemPaneSuggestionsEnabled','SoftLandingEnabled') { Set-SsUserReg 'Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' $n 0 }
            Set-SsReg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent' 'DisableWindowsConsumerFeatures' 1
        }
        $tel = Get-SsProp $s 'Telemetria'; if ($null -ne $tel) { Set-SsReg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'AllowTelemetry' ([int]$tel) }
        if ($null -ne (Get-SsProp $s 'DesktopRemoto')) { Set-SsReg 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' 'fDenyTSConnections' $(if ($s.DesktopRemoto) { 0 } else { 1 }); if ($s.DesktopRemoto) { Enable-NetFirewallRule -DisplayGroup 'Desktop remoto' -ErrorAction SilentlyContinue; Enable-NetFirewallRule -DisplayGroup 'Remote Desktop' -ErrorAction SilentlyContinue } }
        if ((Get-SsProp $s 'SMB1') -eq $false) { try { Disable-WindowsOptionalFeature -Online -FeatureName SMB1Protocol -NoRestart -ErrorAction Stop | Out-Null; Write-SsLog 'SMB1 disabilitato.' } catch { Add-SsStepFailure "Disabilitazione SMB1 fallita: $($_.Exception.Message)" } }
        if ($null -ne (Get-SsProp $s 'AvvioRapido')) { Set-SsReg 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' 'HiberbootEnabled' $(if ($s.AvvioRapido) { 1 } else { 0 }) }
        if ((Get-SsProp $s 'Ibernazione') -eq $false) { & powercfg.exe /hibernate off | Out-Null; [void](Test-SsLastExitCode 'powercfg /hibernate off') }
        if (Get-SsProp $s 'IndividuazioneRete') { Set-NetConnectionProfile -NetworkCategory Private -ErrorAction SilentlyContinue; Enable-NetFirewallRule -DisplayGroup 'Individuazione rete' -ErrorAction SilentlyContinue; Enable-NetFirewallRule -DisplayGroup 'Network Discovery' -ErrorAction SilentlyContinue; Enable-NetFirewallRule -DisplayGroup 'Condivisione file e stampanti' -ErrorAction SilentlyContinue; Enable-NetFirewallRule -DisplayGroup 'File and Printer Sharing' -ErrorAction SilentlyContinue }
        if (Get-SsProp $s 'NoBloccoAutomaticoAggiornamentoDriver') { Set-SsReg 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DriverSearching' 'SearchOrderConfig' 0 }
        if (Get-SsProp $s 'DisattivaBlocco') { Set-SsReg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Personalization' 'NoLockScreen' 1 }
        Write-SsLog -Level $(if (@(Get-SsStepFailures).Count) { 'WARN' } else { 'OK' }) -Message 'Impostazioni Windows applicate (utente corrente + utente predefinito).'
    } finally { Dismount-SsDefaultHive }
}

function Step-Energia {
    param($P, $Opt)
    $e = Get-SsProp $P 'Energia'
    if (-not $e) { return }
    $piano = Get-SsProp $e 'Piano'
    if ($piano) {
        $guid = switch ($piano) { 'Prestazioni' { '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c' } 'Risparmio' { 'a1841308-3541-4fab-bc81-f71556f20b4a' } default { '381b4222-f694-41f0-9685-ff5bb260df2e' } }
                & powercfg.exe /setactive $guid | Out-Null; if (Test-SsLastExitCode "powercfg /setactive $piano") { Write-SsLog "Piano energetico: $piano" }
    }
    $m = Get-SsProp $e 'SpegnimentoSchermoMin'; if ($m) { & powercfg.exe /change monitor-timeout-ac ([int](Get-SsProp $m 'AC' 15)) | Out-Null; [void](Test-SsLastExitCode 'powercfg monitor-timeout-ac'); & powercfg.exe /change monitor-timeout-dc ([int](Get-SsProp $m 'DC' 5)) | Out-Null; [void](Test-SsLastExitCode 'powercfg monitor-timeout-dc') }
    $s = Get-SsProp $e 'SospensioneMin'; if ($s) { & powercfg.exe /change standby-timeout-ac ([int](Get-SsProp $s 'AC' 0)) | Out-Null; [void](Test-SsLastExitCode 'powercfg standby-timeout-ac'); & powercfg.exe /change standby-timeout-dc ([int](Get-SsProp $s 'DC' 30)) | Out-Null; [void](Test-SsLastExitCode 'powercfg standby-timeout-dc') }
    if (Get-SsProp $e 'NoSospensioneDisco') { & powercfg.exe /change disk-timeout-ac 0 | Out-Null; [void](Test-SsLastExitCode 'powercfg disk-timeout-ac') }
    if (Get-SsProp $e 'PulsanteAlimentazioneSpegne') { & powercfg.exe /setacvalueindex SCHEME_CURRENT 4f971e89-eebd-4455-a8de-9e59040e7347 7648efa3-dd9c-4e3e-b566-50f929386280 3 | Out-Null; [void](Test-SsLastExitCode 'powercfg setacvalueindex pulsante alimentazione'); & powercfg.exe /setactive SCHEME_CURRENT | Out-Null; [void](Test-SsLastExitCode 'powercfg /setactive SCHEME_CURRENT') }
    Write-SsLog -Level $(if (@(Get-SsStepFailures).Count) { 'WARN' } else { 'OK' }) -Message 'Impostazioni energia applicate.'
}

function Step-Stampanti {
    param($P, $Opt)
    $list = @(Get-SsProp $P 'Stampanti' @())
    if ($list.Count -eq 0) { Write-SsLog 'Nessuna stampante nel profilo.'; return }
    foreach ($pr in $list) {
        Test-SsCancelled
        try {
            $cond = Get-SsProp $pr 'Condivisa'
            if ($cond) {
                # connessione PER MACCHINA (tutti gli utenti): /ga. Viene applicata al prossimo accesso/riavvio dello spooler.
                                $o = & rundll32.exe printui.dll,PrintUIEntry /ga /q /n "$cond" 2>&1
                $code = $LASTEXITCODE
                # rundll32 non sempre riporta l'errore di printui nel codice di uscita: controlliamo quello che restituisce e lo dichiariamo nel log.
                if ($code -ne 0) { Add-SsStepFailure "printui /ga per $cond`: codice di uscita $code." } else { Write-SsLog -Level OK -Message "Stampante condivisa $cond aggiunta per tutti gli utenti (printui /ga, codice 0; attiva dal prossimo accesso/riavvio spooler)." }
                if (Get-SsProp $pr 'Predefinita') { $script:DefaultPrinter = $cond }
                continue
            }
            $nome = $pr.Nome; $ip = Get-SsProp $pr 'IP'; $drv = Get-SsProp $pr 'Driver'; $inf = Get-SsProp $pr 'InfPath'
            if ($inf -and (Test-Path -LiteralPath $inf)) { & pnputil.exe /add-driver "$inf" /install 2>&1 | Out-Null; if (Test-SsLastExitCode "pnputil /add-driver $inf") { Write-SsLog "Driver $inf aggiunto al driver store." } }
            if ($drv -and -not (Get-PrinterDriver -Name $drv -ErrorAction SilentlyContinue)) { Add-PrinterDriver -Name $drv -ErrorAction Stop }
            if ($ip) {
                $port = "IP_$ip"
                if (-not (Get-PrinterPort -Name $port -ErrorAction SilentlyContinue)) { Add-PrinterPort -Name $port -PrinterHostAddress $ip -ErrorAction Stop }
                if (-not (Get-Printer -Name $nome -ErrorAction SilentlyContinue)) { Add-Printer -Name $nome -DriverName $drv -PortName $port -ErrorAction Stop }
                Write-SsLog -Level OK -Message "Stampante $nome ($ip) configurata."
            }
            if (Get-SsProp $pr 'Predefinita') { $script:DefaultPrinter = $nome }
        } catch { Add-SsStepFailure "Stampante $($pr | ConvertTo-Json -Compress): $($_.Exception.Message)" }
    }
    if ($script:DefaultPrinter) {
        # predefinita per tutti gli utenti al primo accesso (HKLM Run + script)
        $cmd = "rundll32 printui.dll,PrintUIEntry /y /q /n `"$($script:DefaultPrinter)`""
        Set-SsReg 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run' 'VMSetup-StampantePredefinita' $cmd 'String'
        try { & rundll32.exe printui.dll,PrintUIEntry /y /q /n "$($script:DefaultPrinter)" 2>&1 | Out-Null; [void](Test-SsLastExitCode "printui /y $($script:DefaultPrinter)") } catch { Add-SsStepFailure "Impostazione stampante predefinita $($script:DefaultPrinter) fallita: $($_.Exception.Message)" }
        Write-SsLog "Stampante predefinita: $($script:DefaultPrinter)"
    }
    try { Restart-Service Spooler -ErrorAction Stop } catch { Add-SsStepFailure "Riavvio servizio Spooler fallito: $($_.Exception.Message)" }
}
$script:DefaultPrinter = $null

function Step-Unita {
    param($P, $Opt)
    $list = @(Get-SsProp $P 'Unita' @())
    if ($list.Count -eq 0) { Write-SsLog 'Nessuna unita'' di rete nel profilo.'; return }
    $lines = @('@echo off')
    foreach ($u in $list) { $lines += ('net use {0}: "{1}" /persistent:yes >nul 2>&1' -f $u.Lettera.TrimEnd(':'), $u.Percorso) }
    $dir = $script:LogDir; New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $cmd = Join-Path $dir 'MappaUnita.cmd'
    [System.IO.File]::WriteAllLines($cmd, $lines, (New-Object System.Text.UTF8Encoding($false)))
    # eseguito a ogni accesso di qualsiasi utente (le mappature sono per utente)
    Set-SsReg 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run' 'VMSetup-MappaUnita' "cmd /c `"$cmd`"" 'String'
    try { & cmd.exe /c "`"$cmd`"" | Out-Null; $code = $LASTEXITCODE; if ($code -ne 0) { Add-SsStepFailure "Mappatura immediata delle unita' non riuscita (codice $code): le mappature restano registrate e verranno riprovate a ogni accesso." } } catch { Add-SsStepFailure "Mappatura immediata delle unita' fallita: $($_.Exception.Message)" }
    Write-SsLog -Level $(if (@(Get-SsStepFailures).Count) { 'WARN' } else { 'OK' }) -Message ("Unita' di rete: {0} mappature ({1}) registrate per ogni accesso (chiave Run HKLM, rimovibili con il passo PuliziaPersistenti)." -f $list.Count, (($list | ForEach-Object { "$($_.Lettera): $($_.Percorso)" }) -join ', '))
}

function Get-SsUserExpiryOptions {
    <# Default sicuro: password e account CON scadenza. Senza scadenza solo su richiesta esplicita del profilo. #>
    param($User)
    [pscustomobject]@{
        PasswordSenzaScadenza = [bool](Get-SsProp $User 'PasswordSenzaScadenza' $false)
        AccountSenzaScadenza  = [bool](Get-SsProp $User 'AccountSenzaScadenza' $false)
    }
}
function Step-Utenti {
    param($P, $Opt)
    $users = @(Get-SsProp $P 'Utenti' @())
    if ($Opt.NuovoUtente) { $users += [pscustomobject]@{ Nome = $Opt.NuovoUtente; NomeCompleto = $Opt.NuovoUtenteNomeCompleto; Admin = [bool]$Opt.NuovoUtenteAdmin; Password = $Opt.NuovoUtentePassword; PasswordSenzaScadenza = [bool](Get-SsOpt $Opt 'NuovoUtentePasswordSenzaScadenza' $false) } }
    if ($users.Count -eq 0) { Write-SsLog 'Nessun utente da creare.'; return }
    foreach ($u in $users) {
        try {
            if (Get-LocalUser -Name $u.Nome -ErrorAction SilentlyContinue) { Write-SsLog "Utente $($u.Nome) gia' presente."; continue }
            $pwd = Get-SsProp $u 'Password'
            if (-not $pwd) { Add-SsStepFailure "Utente $($u.Nome) non creato: nessuna password fornita (impostarla nella GUI)."; continue }
            if ($pwd -is [string]) { $pwd = ConvertTo-SecureString $pwd -AsPlainText -Force }
            # Default sicuro: password CON scadenza (criteri di Windows). Senza scadenza solo se il profilo lo chiede esplicitamente.
            $expiry = Get-SsUserExpiryOptions -User $u
            $pwdNever = $expiry.PasswordSenzaScadenza
            $acctNever = $expiry.AccountSenzaScadenza
            $newArgs = @{ Name = $u.Nome; Password = $pwd; FullName = (Get-SsProp $u 'NomeCompleto' $u.Nome); ErrorAction = 'Stop' }
            if ($pwdNever) { $newArgs.PasswordNeverExpires = $true }
            if ($acctNever) { $newArgs.AccountNeverExpires = $true }
            $nu = New-LocalUser @newArgs
            Add-LocalGroupMember -SID 'S-1-5-32-545' -Member $nu -ErrorAction SilentlyContinue
            if (Get-SsProp $u 'Admin') { Add-LocalGroupMember -SID 'S-1-5-32-544' -Member $nu -ErrorAction Stop }
            Write-SsLog -Level OK -Message "Utente $($u.Nome) creato (admin: $([bool](Get-SsProp $u 'Admin')), password senza scadenza: $pwdNever, account senza scadenza: $acctNever)."
        } catch { Add-SsStepFailure "Utente $($u.Nome): $($_.Exception.Message)" }
    }
}

function Step-Collegamenti {
    param($P, $Opt)
    $links = @(Get-SsProp $P 'Collegamenti' @())
    if ($links.Count -eq 0) { return }
    $desk = Join-Path $env:PUBLIC 'Desktop'
    $sh = New-Object -ComObject WScript.Shell
    foreach ($l in $links) {
        try {
            $target = Get-SsProp $l 'Url'; if (-not $target) { $target = Get-SsProp $l 'Percorso' }
            $ext = if ($target -match '^https?://') { '.url' } else { '.lnk' }
            $path = Join-Path $desk ($l.Nome + $ext)
            if ($ext -eq '.url') { Set-Content -LiteralPath $path -Value "[InternetShortcut]`r`nURL=$target" -Encoding ASCII }
            else { $sc = $sh.CreateShortcut($path); $sc.TargetPath = $target; if (Get-SsProp $l 'Icona') { $sc.IconLocation = $l.Icona }; $sc.Save() }
            Write-SsLog "Collegamento: $($l.Nome)"
        } catch { Add-SsStepFailure "Collegamento $($l.Nome): $($_.Exception.Message)" }
    }
    Write-SsLog -Level $(if (@(Get-SsStepFailures).Count) { 'WARN' } else { 'OK' }) -Message "Collegamenti creati sul desktop pubblico: $($links.Count)."
}

function Step-Sfondo {
    param($P, $Opt)
    $src = Get-SsProp $P 'Sfondo'
    if (-not $src) { return }
    if (-not [System.IO.Path]::IsPathRooted($src)) { $src = Join-Path $Opt.ProfileFolder $src }
    if (-not (Test-Path -LiteralPath $src)) { Add-SsStepFailure "Sfondo non impostato: file non trovato: $src"; return }
    $dir = Join-Path $env:SystemRoot 'Web\Wallpaper\VMTechnology'; New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $dst = Join-Path $dir ('sfondo' + [IO.Path]::GetExtension($src)); Copy-Item -LiteralPath $src -Destination $dst -Force
    Mount-SsDefaultHive
    try { Set-SsUserReg 'Control Panel\Desktop' 'Wallpaper' $dst 'String'; Set-SsUserReg 'Control Panel\Desktop' 'WallpaperStyle' '10' 'String' } finally { Dismount-SsDefaultHive }
    & rundll32.exe user32.dll,UpdatePerUserSystemParameters 2>$null; [void](Test-SsLastExitCode 'UpdatePerUserSystemParameters')
    Write-SsLog -Level OK -Message "Sfondo impostato: $dst"
}

function Step-BitLocker {
    param($P, $Opt)
    if (-not $Opt.BitLocker) { Write-SsLog 'BitLocker non richiesto.'; return }
    # Controllo bloccante PRIMA di cifrare: la chiave di ripristino deve avere una
    # destinazione fuori dal disco cifrato, salvo conferma esplicita dell'utente.
    $keyErr = Test-SsBitLockerKeyFolder -Folder $Opt.BitLockerKeyFolder -AllowSystemDrive:([bool](Get-SsOpt $Opt 'BitLockerAllowSystemDriveKey' $false))
    if ($keyErr) { throw $keyErr }
    if (Test-SsBitLockerKeyOnSystemDisk -Folder $Opt.BitLockerKeyFolder) {
        Write-SsLog -Level WARN -Message "ATTENZIONE: per conferma esplicita dell'utente la chiave di ripristino verra' salvata sullo stesso disco fisico di sistema ($($Opt.BitLockerKeyFolder)): spostarla subito su un supporto esterno o in un gestore di password, altrimenti in caso di guasto del disco i dati cifrati saranno irrecuperabili."
    }
    try {
        $tpm = Get-Tpm -ErrorAction Stop
        if (-not $tpm.TpmReady) { throw 'TPM non pronto: BitLocker non attivato.' }
        $v = Get-BitLockerVolume -MountPoint $env:SystemDrive -ErrorAction Stop
        if ($v.ProtectionStatus -eq 'On' -or $v.VolumeStatus -ne 'FullyDecrypted') { Write-SsLog "BitLocker gia' attivo/in corso su $env:SystemDrive ($($v.VolumeStatus))." }
        else {
            Enable-BitLocker -MountPoint $env:SystemDrive -EncryptionMethod XtsAes256 -UsedSpaceOnly -TpmProtector -SkipHardwareTest -ErrorAction Stop | Out-Null
            Add-BitLockerKeyProtector -MountPoint $env:SystemDrive -RecoveryPasswordProtector -ErrorAction Stop | Out-Null
            Write-SsLog -Level OK -Message 'BitLocker attivato (XTS-AES 256, solo spazio usato).'
        }
        $v = Get-BitLockerVolume -MountPoint $env:SystemDrive
        $rp = $v.KeyProtector | Where-Object KeyProtectorType -eq 'RecoveryPassword' | Select-Object -First 1
        if ($rp) {
            $dest = $Opt.BitLockerKeyFolder
            New-Item -ItemType Directory -Path $dest -Force -ErrorAction Stop | Out-Null
            $file = Join-Path $dest ("BitLocker_{0}_{1}.txt" -f $env:COMPUTERNAME, (Get-Date -Format yyyyMMdd))
            "Computer: $env:COMPUTERNAME`r`nData: $(Get-Date)`r`nID protettore: $($rp.KeyProtectorId)`r`nChiave di ripristino: $($rp.RecoveryPassword)`r`n" | Set-Content -LiteralPath $file -Encoding UTF8 -ErrorAction Stop
            Write-SsLog -Level OK -Message "Chiave di ripristino salvata in $file (conservarla in luogo sicuro, fuori da questo PC)."
            try { BackupToAAD-BitLockerKeyProtector -MountPoint $env:SystemDrive -KeyProtectorId $rp.KeyProtectorId -ErrorAction Stop | Out-Null; Write-SsLog 'Chiave salvata anche su Entra ID.' } catch {}
        } else { throw 'Nessun protettore RecoveryPassword trovato: chiave di ripristino non salvata.' }
    } catch { throw "BitLocker: $($_.Exception.Message)" }
}

function Step-WindowsUpdate {
    param($P, $Opt)
    if (-not $Opt.WindowsUpdate) { return }
    if (-not $script:Internet) { Add-SsStepFailure 'Windows Update non eseguito: nessuna connessione Internet.'; return }
    try {
        Write-SsProgress -Percent -1 -Status 'Windows Update: ricerca aggiornamenti...'
        $session = New-Object -ComObject Microsoft.Update.Session
        $searcher = $session.CreateUpdateSearcher()
        $res = $searcher.Search("IsInstalled=0 and IsHidden=0 and Type='Software'")
        $n = $res.Updates.Count
        if ($n -eq 0) { Write-SsLog -Level OK -Message 'Windows Update: nessun aggiornamento disponibile.'; return }
        $coll = New-Object -ComObject Microsoft.Update.UpdateColl
        for ($i = 0; $i -lt $n; $i++) { $u = $res.Updates.Item($i); if (-not $u.EulaAccepted) { $u.AcceptEula() }; [void]$coll.Add($u); Write-SsLog "Aggiornamento: $($u.Title)" }
        Write-SsProgress -Percent -1 -Status "Windows Update: download di $n aggiornamenti..."
        $dl = $session.CreateUpdateDownloader(); $dl.Updates = $coll; $dlr = $dl.Download()
        if ($dlr.ResultCode -ne 2) { Add-SsStepFailure "Windows Update: download terminato con codice risultato $($dlr.ResultCode) (2 = riuscito)." }
        Write-SsProgress -Percent -1 -Status "Windows Update: installazione di $n aggiornamenti..."
        $inst = $session.CreateUpdateInstaller(); $inst.Updates = $coll; $r = $inst.Install()
        if ($r.RebootRequired) { $script:RebootNeeded = $true }
        if ($r.ResultCode -ne 2) { Add-SsStepFailure "Windows Update: installazione terminata con codice risultato $($r.ResultCode) (2 = riuscito, 3 = riuscito con errori, 4 = fallito, 5 = interrotto)." }
        Write-SsLog -Level $(if ($r.ResultCode -eq 2) { 'OK' } else { 'WARN' }) -Message ("Windows Update: {0} aggiornamenti elaborati (codice risultato {1}, riavvio richiesto: {2})." -f $n, $r.ResultCode, $r.RebootRequired)
    } catch { Add-SsStepFailure "Windows Update: $($_.Exception.Message)" }
}

function Step-PuliziaPersistenti {
    <#
    Rimuove le chiavi Run HKLM create dai passi Unita/Stampanti (VMSetup-MappaUnita,
    VMSetup-StampantePredefinita) e lo script MappaUnita.cmd: dal prossimo accesso le
    unita' non verranno rimappate e la stampante predefinita non verra' reimpostata.
    Le mappature gia' attive nella sessione corrente restano fino alla disconnessione.
    #>
    param($P, $Opt)
    $removed = @()
    foreach ($name in 'VMSetup-MappaUnita', 'VMSetup-StampantePredefinita') {
        try {
            if (Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run' -Name $name -ErrorAction SilentlyContinue) {
                Remove-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run' -Name $name -ErrorAction Stop
                $removed += $name
            }
        } catch { Add-SsStepFailure "Rimozione chiave Run $name fallita: $($_.Exception.Message)" }
    }
    $cmd = Join-Path $script:LogDir 'MappaUnita.cmd'
    try { if (Test-Path -LiteralPath $cmd) { Remove-Item -LiteralPath $cmd -Force -ErrorAction Stop; $removed += 'MappaUnita.cmd' } } catch { Add-SsStepFailure "Rimozione $cmd fallita: $($_.Exception.Message)" }
    if ($removed.Count) { Write-SsLog -Level OK -Message ("Mappature persistenti rimosse: {0}. Al prossimo accesso non verranno riapplicate (quelle gia' attive in questa sessione restano fino alla disconnessione)." -f ($removed -join ', ')) }
    else { Write-SsLog 'Nessuna mappatura persistente di VM Setup Suite trovata: nulla da rimuovere.' }
}

function Step-Dominio {
    param($P, $Opt)
    if (-not $Opt.Dominio) { return }
    if ((Get-CimInstance Win32_ComputerSystem).PartOfDomain) { Write-SsLog "PC gia' in dominio."; return }
    if (-not $Opt.DominioCredenziali) { throw 'Credenziali di dominio mancanti.' }
    $joinArgs = @{ DomainName = $Opt.Dominio; Credential = $Opt.DominioCredenziali; Force = $true; ErrorAction = 'Stop' }
    if ($Opt.NomePC -and $Opt.NomePC -ne $env:COMPUTERNAME) { $joinArgs.NewName = $Opt.NomePC }
    if ($Opt.DominioOU) { $joinArgs.OUPath = $Opt.DominioOU }
    Add-Computer @joinArgs
    $script:RebootNeeded = $true
    Write-SsLog -Level OK -Message "PC aggiunto al dominio $($Opt.Dominio) (attivo dopo il riavvio)."
}

# ------------------------------------------------------------------------------
#  ORCHESTRAZIONE
# ------------------------------------------------------------------------------
function Get-SsSteps {
    <# Elenco passi disponibili (Id, Nome, Default). La GUI li mostra come caselle. #>
    @(
        [pscustomobject]@{ Id='Prerequisiti';  Nome='Prerequisiti (winget, punto di ripristino)'; Default=$true;  Fn='Step-Prerequisiti' }
        [pscustomobject]@{ Id='NomePC';        Nome='Nome del PC';                                Default=$true;  Fn='Step-NomePC' }
        [pscustomobject]@{ Id='RimuoviApp';    Nome='Rimozione app preinstallate (profilo)';     Default=$true;  Fn='Step-RimuoviApp' }
        [pscustomobject]@{ Id='Debloat';       Nome='Debloat completo (Win11Debloat, richiede Internet)'; Default=$false; Fn='Step-Debloat' }
        [pscustomobject]@{ Id='InstallaApp';   Nome='Installazione applicazioni (winget)';      Default=$true;  Fn='Step-InstallaApp' }
        [pscustomobject]@{ Id='Impostazioni';  Nome='Impostazioni Windows';                      Default=$true;  Fn='Step-Impostazioni' }
        [pscustomobject]@{ Id='Energia';       Nome='Energia e sospensione';                     Default=$true;  Fn='Step-Energia' }
        [pscustomobject]@{ Id='Stampanti';     Nome='Stampanti';                                 Default=$true;  Fn='Step-Stampanti' }
        [pscustomobject]@{ Id='Unita';         Nome='Unita'' di rete';                           Default=$true;  Fn='Step-Unita' }
        [pscustomobject]@{ Id='Utenti';        Nome='Utenti locali';                             Default=$true;  Fn='Step-Utenti' }
        [pscustomobject]@{ Id='Collegamenti';  Nome='Collegamenti sul desktop';                  Default=$true;  Fn='Step-Collegamenti' }
        [pscustomobject]@{ Id='Sfondo';        Nome='Sfondo aziendale';                          Default=$true;  Fn='Step-Sfondo' }
        [pscustomobject]@{ Id='BitLocker';     Nome='BitLocker sul disco di sistema';            Default=$false; Fn='Step-BitLocker' }
        [pscustomobject]@{ Id='WindowsUpdate'; Nome='Windows Update (puo'' richiedere molto tempo)'; Default=$false; Fn='Step-WindowsUpdate' }
        [pscustomobject]@{ Id='Dominio';       Nome='Join al dominio Active Directory';          Default=$false; Fn='Step-Dominio' }
        [pscustomobject]@{ Id='PuliziaPersistenti'; Nome='Rimozione mappature persistenti (unita'' di rete e stampante predefinita)'; Default=$false; Fn='Step-PuliziaPersistenti' }
    )
}

function Resolve-SsStepIds {
    <# Passi effettivi in ordine canonico. Se il punto di ripristino e' richiesto, Prerequisiti
       viene inserito anche se deselezionato: il gate non e' aggirabile. Eccezione: sola
       PuliziaPersistenti, che non deve creare ripristino ne' toccare winget. #>
    param([string[]]$StepIds, [hashtable]$Options = @{})
    Assert-SsStepIds -StepIds $StepIds
    $ids = @($StepIds)
    $onlyCleanup = ($ids.Count -eq 1 -and $ids[0] -eq 'PuliziaPersistenti')
    if ((Get-SsOpt $Options 'PuntoRipristino' $false) -and -not $onlyCleanup -and $ids -notcontains 'Prerequisiti') { $ids = @('Prerequisiti') + $ids }
    return @((Get-SsSteps | Where-Object { $ids -contains $_.Id }).Id)
}
function Get-SsSetupPlan {
    <#
    .SYNOPSIS Dry-run fedele: elenca azioni, blocchi e avvisi senza modificare nulla
              (niente log, registro, download, installazioni o riavvii).
    #>
    param([Parameter(Mandatory)]$Profile, [string[]]$StepIds, [hashtable]$Options = @{})
    $P = $Profile.Dati
    $resolved = @(Resolve-SsStepIds -StepIds $StepIds -Options $Options)
    $all = Get-SsSteps
    $blocks = @(); $warnings = @(); $planSteps = @()
    $onlyCleanup = ($resolved.Count -eq 1 -and $resolved[0] -eq 'PuliziaPersistenti')
    if (-not $onlyCleanup) {
        foreach ($f in @(Get-SsProfilePlaceholders -ProfileData $P)) { $blocks += "Profilo con segnaposto: $($f.Campo) = '$($f.Valore)' ($($f.Segnaposto))." }
    }
    if ($resolved -contains 'BitLocker') {
        $keyErr = Test-SsBitLockerKeyFolder -Folder (Get-SsOpt $Options 'BitLockerKeyFolder') -AllowSystemDrive:([bool](Get-SsOpt $Options 'BitLockerAllowSystemDriveKey' $false)) -KeyDiskNumber (Get-SsOpt $Options 'BitLockerKeyDiskNumber') -SystemDiskNumber (Get-SsOpt $Options 'BitLockerSystemDiskNumber')
        if ($keyErr) { $blocks += $keyErr }
        elseif (Test-SsBitLockerKeyOnSystemDisk -Folder (Get-SsOpt $Options 'BitLockerKeyFolder')) { $warnings += 'Chiave BitLocker sullo stesso disco fisico di sistema per conferma esplicita: spostarla subito fuori dal PC.' }
    }
    if ((Get-SsOpt $Options 'PuntoRipristino' $false) -and -not $onlyCleanup) {
        if ($StepIds -notcontains 'Prerequisiti') { $warnings += 'Prerequisiti inserito automaticamente: il punto di ripristino richiesto non e'' aggirabile deselezionando il passo.' }
        if (Get-SsOpt $Options 'ContinuaSenzaRipristino' $false) { $warnings += 'Conferma attiva a continuare anche se il punto di ripristino non viene creato.' }
        else { $warnings += 'Se il punto di ripristino non viene creato, esecuzione interrotta prima delle modifiche.' }
    }
    foreach ($id in $resolved) {
        $step = $all | Where-Object Id -eq $id | Select-Object -First 1
        $actions = @()
        switch ($id) {
            'Prerequisiti' {
                $actions += 'Verifica privilegi amministratore e connessione Internet.'
                $actions += 'Verifica winget; se assente prova registrazione App Installer o download da aka.ms/getwinget.'
                if (Get-SsOpt $Options 'PuntoRipristino' $false) { $actions += 'Crea punto di ripristino prima delle modifiche.' } else { $actions += 'Punto di ripristino NON richiesto.' }
            }
            'NomePC' { $n = Get-SsOpt $Options 'NomePC'; $actions += $(if ($n) { "Rinomina PC in '$n' (attivo dopo riavvio)." } else { 'Nome PC invariato.' }) }
            'RimuoviApp' { $list = @(Get-SsProp $P 'RimuoviApp' @()); $actions += $(if ($list.Count) { "Rimuove Appx e provisioned: $($list -join ', ')." } else { 'Nessuna app da rimuovere.' }) }
            'Debloat' { $pin = Get-SsWin11DebloatPin; $actions += "Scarica Win11Debloat $($pin.Versione) da $($pin.Url), verifica SHA256 $($pin.Sha256), poi esegue -RunDefaults -Silent$(if (Get-SsProp $P 'DebloatNuoviUtenti' $true) { ' -Sysprep' })." }
            'InstallaApp' {
                $apps = @(Get-SsProp $P 'Apps' @()); if (Get-SsOpt $Options 'AppsExtra') { $apps += @(Get-SsOpt $Options 'AppsExtra') }
                $ids = @($apps | ForEach-Object { if ($_ -is [string]) { $_ } else { $_.Id } })
                $actions += $(if ($ids.Count) { "Installa con winget (salta gia' presenti): $($ids -join ', ')." } else { 'Nessuna app da installare.' })
            }
            'Impostazioni' { $s = Get-SsProp $P 'Impostazioni'; $actions += $(if ($s) { "Applica impostazioni a utente corrente e Default: $(($s.PSObject.Properties.Name) -join ', ')." } else { 'Nessuna impostazione.' }) }
            'Energia' { $e = Get-SsProp $P 'Energia'; $actions += $(if ($e) { "Applica energia: $(($e.PSObject.Properties | ForEach-Object { "$($_.Name)=$($_.Value | ConvertTo-Json -Compress)" }) -join '; ')." } else { 'Nessuna impostazione energia.' }) }
            'Stampanti' {
                $list = @(Get-SsProp $P 'Stampanti' @())
                if (-not $list.Count) { $actions += 'Nessuna stampante.' }
                foreach ($pr in $list) {
                    if (Get-SsProp $pr 'Condivisa') { $actions += "Aggiunge stampante condivisa per-macchina $(Get-SsProp $pr 'Condivisa') (printui /ga)." }
                    else { $actions += "Configura stampante $(Get-SsProp $pr 'Nome') IP $(Get-SsProp $pr 'IP') driver $(Get-SsProp $pr 'Driver')$(if (Get-SsProp $pr 'InfPath') { " INF $(Get-SsProp $pr 'InfPath')" })." }
                    if (Get-SsProp $pr 'Predefinita') { $actions += 'La imposta predefinita per tutti gli utenti (chiave Run HKLM).' }
                }
                if ($list.Count) { $actions += 'Riavvia servizio Spooler.' }
            }
            'Unita' { $list = @(Get-SsProp $P 'Unita' @()); $actions += $(if ($list.Count) { "Registra mappature persistenti a ogni accesso: $(($list | ForEach-Object { "$($_.Lettera): $($_.Percorso)" }) -join ', ') (HKLM Run + MappaUnita.cmd)." } else { 'Nessuna unita'' di rete.' }) }
            'Utenti' {
                $users = @(Get-SsProp $P 'Utenti' @())
                if (Get-SsOpt $Options 'NuovoUtente') { $users += [pscustomobject]@{ Nome = (Get-SsOpt $Options 'NuovoUtente'); Admin = [bool](Get-SsOpt $Options 'NuovoUtenteAdmin' $false) } }
                if (-not $users.Count) { $actions += 'Nessun utente da creare.' }
                foreach ($u in $users) { $exp = Get-SsUserExpiryOptions -User $u; $actions += "Crea utente locale $($u.Nome) (admin: $([bool](Get-SsProp $u 'Admin')), password senza scadenza: $($exp.PasswordSenzaScadenza)); password mai mostrata nel piano." }
            }
            'Collegamenti' { $list = @(Get-SsProp $P 'Collegamenti' @()); $actions += $(if ($list.Count) { "Crea collegamenti desktop pubblico: $(($list | ForEach-Object { $_.Nome }) -join ', ')." } else { 'Nessun collegamento.' }) }
            'Sfondo' { $src = Get-SsProp $P 'Sfondo'; $actions += $(if ($src) { "Copia e imposta sfondo da $src per utente corrente e Default." } else { 'Nessuno sfondo.' }) }
            'BitLocker' { $actions += "Attiva BitLocker XTS-AES 256 spazio usato su $($env:SystemDrive), TPM + RecoveryPassword; salva chiave in $(Get-SsOpt $Options 'BitLockerKeyFolder')." }
            'WindowsUpdate' { $actions += 'Cerca, scarica e installa aggiornamenti software Windows Update; puo'' richiedere riavvio.' }
            'Dominio' { $actions += "Aggiunge PC al dominio $(Get-SsOpt $Options 'Dominio') con credenziali chieste all'avvio; riavvio necessario." }
            'PuliziaPersistenti' { $actions += 'Rimuove chiavi Run VMSetup-MappaUnita e VMSetup-StampantePredefinita e MappaUnita.cmd.' }
        }
        $planSteps += [pscustomobject]@{ Id = $id; Nome = $step.Nome; Azioni = $actions }
    }
    [pscustomobject]@{ Profilo = $Profile.Nome; Versione = $script:Version; DryRun = $true; ModificheApplicate = $false; Passi = $planSteps; Blocchi = $blocks; Avvisi = $warnings; Eseguibile = ($blocks.Count -eq 0) }
}
function Format-SsSetupPlan {
    param([Parameter(Mandatory)]$Plan)
    $lines = @("PIANO VM Setup Suite v$($Plan.Versione) - profilo '$($Plan.Profilo)' - DRY-RUN: nessuna modifica applicata")
    $i = 0
    foreach ($s in $Plan.Passi) { $i++; $lines += ("{0}. [{1}] {2}" -f $i, $s.Id, $s.Nome); foreach ($a in $s.Azioni) { $lines += "   - $a" } }
    foreach ($w in $Plan.Avvisi) { $lines += "AVVISO: $w" }
    foreach ($b in $Plan.Blocchi) { $lines += "BLOCCO: $b" }
    $lines += $(if ($Plan.Eseguibile) { 'Esito piano: eseguibile (nessun blocco rilevato senza modificare il PC).' } else { 'Esito piano: NON eseguibile finche'' i blocchi sopra non sono risolti.' })
    return ($lines -join "`n")
}
function Invoke-SsFinalVerification {
    <# Verifica finale in sola lettura degli oggetti che i passi selezionati dovevano creare.
       Ritorna @{Fallimenti; Avvisi}: i fallimenti rendono il report ERRORE, gli avvisi sono N/D dichiarati. #>
    param([Parameter(Mandatory)]$Profile, [string[]]$StepIds, [hashtable]$Options = @{})
    $P = $Profile.Dati; $fail = @(); $warn = @()
    try {
        if ($StepIds -contains 'NomePC' -and (Get-SsOpt $Options 'NomePC')) { $warn += "Nome PC '$((Get-SsOpt $Options 'NomePC'))' verificabile solo dopo riavvio (attuale: $env:COMPUTERNAME)." }
        if ($StepIds -contains 'InstallaApp' -and $script:HasWinget) {
            $apps = @(Get-SsProp $P 'Apps' @()); if (Get-SsOpt $Options 'AppsExtra') { $apps += @(Get-SsOpt $Options 'AppsExtra') }
            foreach ($app in $apps) { $id = if ($app -is [string]) { $app } else { $app.Id }; $listed = & winget.exe list --id $id -e --accept-source-agreements 2>$null | Out-String; if ($listed -notmatch [regex]::Escape($id)) { $fail += "Verifica finale: app $id non risulta installata." } }
        }
        if ($StepIds -contains 'Stampanti') {
            foreach ($pr in @(Get-SsProp $P 'Stampanti' @())) {
                if (Get-SsProp $pr 'Condivisa') { $warn += "Stampante condivisa $(Get-SsProp $pr 'Condivisa') per-macchina: presenza verificabile dal prossimo accesso/riavvio spooler." }
                elseif (-not (Get-Printer -Name (Get-SsProp $pr 'Nome') -ErrorAction SilentlyContinue)) { $fail += "Verifica finale: stampante $(Get-SsProp $pr 'Nome') assente." }
            }
        }
        if ($StepIds -contains 'Unita' -and @(Get-SsProp $P 'Unita' @()).Count) {
            if (-not (Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run' -Name 'VMSetup-MappaUnita' -ErrorAction SilentlyContinue)) { $fail += 'Verifica finale: chiave Run mappature unita'' assente.' }
            if (-not (Test-Path -LiteralPath (Join-Path $script:LogDir 'MappaUnita.cmd'))) { $fail += 'Verifica finale: MappaUnita.cmd assente.' }
        }
        if ($StepIds -contains 'Utenti') {
            $users = @(Get-SsProp $P 'Utenti' @()); if (Get-SsOpt $Options 'NuovoUtente') { $users += [pscustomobject]@{ Nome = (Get-SsOpt $Options 'NuovoUtente') } }
            foreach ($u in $users) { if (-not (Get-LocalUser -Name $u.Nome -ErrorAction SilentlyContinue)) { $fail += "Verifica finale: utente $($u.Nome) assente." } }
        }
        if ($StepIds -contains 'Collegamenti') {
            foreach ($l in @(Get-SsProp $P 'Collegamenti' @())) { $target = Get-SsProp $l 'Url'; if (-not $target) { $target = Get-SsProp $l 'Percorso' }; $ext = if ($target -match '^https?://') { '.url' } else { '.lnk' }; if (-not (Test-Path -LiteralPath (Join-Path (Join-Path $env:PUBLIC 'Desktop') ($l.Nome + $ext)))) { $fail += "Verifica finale: collegamento $($l.Nome) assente." } }
        }
        if ($StepIds -contains 'Sfondo' -and (Get-SsProp $P 'Sfondo')) {
            $dst = Join-Path (Join-Path $env:SystemRoot 'Web\Wallpaper\VMTechnology') ('sfondo' + [IO.Path]::GetExtension((Get-SsProp $P 'Sfondo')))
            if (-not (Test-Path -LiteralPath $dst)) { $fail += "Verifica finale: sfondo $dst assente." }
        }
        if ($StepIds -contains 'BitLocker') {
            $v = Get-BitLockerVolume -MountPoint $env:SystemDrive -ErrorAction Stop
            if ($v.ProtectionStatus -ne 'On' -and $v.VolumeStatus -eq 'FullyDecrypted') { $fail += 'Verifica finale: BitLocker non attivo.' }
            $keyFile = Join-Path (Get-SsOpt $Options 'BitLockerKeyFolder') ("BitLocker_{0}_{1}.txt" -f $env:COMPUTERNAME, (Get-Date -Format yyyyMMdd))
            if (-not (Test-Path -LiteralPath $keyFile)) { $fail += "Verifica finale: file chiave BitLocker $keyFile assente." }
        }
        if ($StepIds -contains 'Dominio' -and (Get-SsOpt $Options 'Dominio')) { $warn += 'Join dominio verificabile solo dopo riavvio.' }
        if ($StepIds -contains 'PuliziaPersistenti') {
            foreach ($name in 'VMSetup-MappaUnita', 'VMSetup-StampantePredefinita') { if (Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run' -Name $name -ErrorAction SilentlyContinue) { $fail += "Verifica finale: chiave Run $name ancora presente." } }
        }
    } catch { $fail += "Verifica finale non completata: $($_.Exception.Message)" }
    [pscustomobject]@{ Fallimenti = $fail; Avvisi = $warn }
}

function Start-SsSetup {
    <#
    .SYNOPSIS  Esegue i passi selezionati con il profilo dato. $Options: hashtable con NomePC, PuntoRipristino, ContinuaSenzaRipristino (continua anche senza punto di ripristino),
               BitLocker, BitLockerKeyFolder, BitLockerAllowSystemDriveKey, WindowsUpdate, Dominio, DominioCredenziali, DominioOU, NuovoUtente*, AppsExtra, ProfileFolder.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Profile, [string[]]$StepIds, [hashtable]$Options = @{})
    New-Item -ItemType Directory -Path $script:LogDir -Force | Out-Null
    $script:LogFile = Join-Path $script:LogDir ("setup_{0}.log" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $script:RebootNeeded = $false; $script:DefaultPrinter = $null; $script:RestorePointFailed = $false
    $started = Get-Date
    $all = Get-SsSteps
    if (-not $StepIds) { $StepIds = @($all.Id) }
    $resolvedIds = @(Resolve-SsStepIds -StepIds $StepIds -Options $Options)
    $todo = @($all | Where-Object { $resolvedIds -contains $_.Id })
    if ($todo.Count -eq 0) { throw 'Nessun passo selezionato.' }
    # La sola pulizia delle mappature persistenti deve funzionare anche con un profilo di esempio.
    if (-not ($todo.Count -eq 1 -and $todo[0].Id -eq 'PuliziaPersistenti')) { Assert-SsProfileValid -ProfileData $Profile.Dati -ProfileName $Profile.Nome }
    if ($todo.Id -contains 'BitLocker') {
        $keyErr = Test-SsBitLockerKeyFolder -Folder (Get-SsOpt $Options 'BitLockerKeyFolder') -AllowSystemDrive:([bool](Get-SsOpt $Options 'BitLockerAllowSystemDriveKey' $false))
        if ($keyErr) { throw $keyErr }
    }
    Write-SsLog -Level STEP -Message ("=== VM Setup Suite v{0} - profilo '{1}' - {2} passi - {3} ===" -f $script:Version, $Profile.Nome, $todo.Count, $env:COMPUTERNAME)
    if ($todo.Id -notcontains 'Prerequisiti') { $script:Internet = Test-SsInternet; $script:HasWinget = [bool](Get-Command winget.exe -ErrorAction SilentlyContinue) }
    $results = @(); $i = 0
    foreach ($s in $todo) {
        Test-SsCancelled
        $i++
        Write-SsProgress -Percent (($i - 1) / $todo.Count * 100) -Status ("Passo {0}/{1}: {2}" -f $i, $todo.Count, $s.Nome)
        Write-SsLog -Level STEP -Message "--- $($s.Nome) ---"
        $t0 = Get-Date
        Clear-SsStepFailures
        try {
            & $s.Fn $Profile.Dati $Options
            $partial = @(Get-SsStepFailures)
            if ($partial.Count -gt 0) {
                Write-SsLog -Level ERROR -Message "$($s.Nome): completato con fallimenti parziali: $($partial -join ' ')"
                $results += [pscustomobject]@{ Passo = $s.Nome; Esito = 'ERRORE'; Durata = [int]((Get-Date) - $t0).TotalSeconds; Errore = ($partial -join ' ') }
            } else { $results += [pscustomobject]@{ Passo = $s.Nome; Esito = 'OK'; Durata = [int]((Get-Date) - $t0).TotalSeconds; Errore = '' } }
        }
        catch [System.OperationCanceledException] { throw }
        catch { Write-SsLog -Level ERROR -Message "$($s.Nome): $($_.Exception.Message)"; $results += [pscustomobject]@{ Passo = $s.Nome; Esito = 'ERRORE'; Durata = [int]((Get-Date) - $t0).TotalSeconds; Errore = $_.Exception.Message } }
        if ($s.Id -eq 'Prerequisiti' -and (Test-SsRestorePointGate -Requested ([bool](Get-SsOpt $Options 'PuntoRipristino' $false)) -Failed $script:RestorePointFailed -ContinueWithoutRestore ([bool](Get-SsOpt $Options 'ContinuaSenzaRipristino' $false)))) {
            Write-SsLog -Level ERROR -Message 'Esecuzione interrotta: punto di ripristino richiesto ma non creato, nessuna conferma a continuare senza rete di sicurezza.'
            throw 'Punto di ripristino non creato: esecuzione interrotta prima delle operazioni distruttive. Risolvi la causa (protezione sistema disattivata, spazio, criteri) oppure conferma esplicitamente di continuare senza punto di ripristino (CLI: -ContinuaSenzaRipristino; GUI: casella dedicata).'
        }
    }
    $verify = Invoke-SsFinalVerification -Profile $Profile -StepIds $resolvedIds -Options $Options
    foreach ($w in $verify.Avvisi) { Write-SsLog -Level WARN -Message "Verifica finale N/D: $w" }
    if ($verify.Fallimenti.Count -gt 0) {
        foreach ($f in $verify.Fallimenti) { Write-SsLog -Level ERROR -Message $f }
        $results += [pscustomobject]@{ Passo = 'Verifica finale'; Esito = 'ERRORE'; Durata = 0; Errore = ($verify.Fallimenti -join ' ') }
    } else { $results += [pscustomobject]@{ Passo = 'Verifica finale'; Esito = 'OK'; Durata = 0; Errore = '' }; Write-SsLog -Level OK -Message 'Verifica finale superata per gli oggetti verificabili senza riavvio.' }
    Write-SsProgress -Percent 100 -Status 'Completato'
    $errorCount = @($results | Where-Object Esito -eq 'ERRORE').Count
    $report = [pscustomobject]@{ Computer = $env:COMPUTERNAME; Profilo = $Profile.Nome; Inizio = $started; Durata = ((Get-Date) - $started).ToString(); Passi = $results; VerificaFinaleAvvisi = $verify.Avvisi; RiavvioNecessario = $script:RebootNeeded; Log = $script:LogFile; Errori = $errorCount; CodiceUscita = (Get-SsExitCode -ErrorCount $errorCount) }
    $report | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath ([IO.Path]::ChangeExtension($script:LogFile, '.json')) -Encoding UTF8
    Write-SsLog -Level STEP -Message ("=== {0} in {1:mm\:ss}: {2} passi, {3} con errori. Riavvio necessario: {4} ===" -f $(if ($report.Errori -gt 0) { 'COMPLETATO CON ERRORI PARZIALI' } else { 'COMPLETATO' }), ((Get-Date) - $started), $results.Count, $report.Errori, $script:RebootNeeded)
    return $report
}

Export-ModuleMember -Function *-Ss*, Step-*
