#Requires -Version 5.1
<#
.SYNOPSIS  VM Setup Suite da riga di comando (automazione, RMM, chiavetta).
.EXAMPLE   .\VMSetup.CLI.ps1 -Profilo Base -NomePC UFF-01
.EXAMPLE   .\VMSetup.CLI.ps1 -Profilo Base -Passi Prerequisiti,RimuoviApp,Impostazioni,Energia -NoRestorePoint
.EXAMPLE   .\VMSetup.CLI.ps1 -Profilo Base -Piano
.EXAMPLE   .\VMSetup.CLI.ps1 -Lista
.NOTES     -Piano mostra il dry-run senza modificare nulla. Prima di applicare chiede conferma (scrivi SI). -Force salta solo la conferma (automazione/RMM); per continuare senza punto di ripristino serve -ContinuaSenzaRipristino.
           Codici di uscita: 0 = tutto ok, 2 = qualche passo fallito (anche parzialmente), 1 = errore fatale/validazione/annullamento.
#>
[CmdletBinding()] param([string]$Profilo, [string[]]$Passi, [string]$NomePC, [string]$Dominio, [switch]$BitLocker, [string]$BitLockerKeyFolder, [switch]$BitLockerChiaveDiscoSistema, [switch]$WindowsUpdate, [switch]$NoRestorePoint, [string[]]$AppsExtra, [switch]$Lista, [switch]$Riavvia, [switch]$Force, [switch]$Piano, [switch]$ContinuaSenzaRipristino)
$root = $PSScriptRoot; if (-not $root) { $root = Split-Path -Parent ([System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName) }
$t = [System.IO.File]::ReadAllText((Join-Path $root 'VMSetup.Engine.psm1'), [System.Text.Encoding]::UTF8)
Import-Module (New-Module -Name 'VMSetup.Engine' -ScriptBlock ([scriptblock]::Create($t))) -Force
$profiles = @(Get-SsProfiles -Folder (Join-Path $root 'Profili'))
if ($Lista -or -not $Profilo) {
    Write-Host "`nPROFILI:" -ForegroundColor Cyan; $profiles | ForEach-Object { Write-Host ("  {0,-42} {1}{2}" -f $_.Nome, $_.Descrizione, $(if (@(Get-SsProfilePlaceholders -ProfileData $_.Dati).Count -gt 0) { '  [ESEMPIO: segnaposto da sostituire, non eseguibile]' } else { '' })) }
    Write-Host "`nPASSI (Id - nome [default]):" -ForegroundColor Cyan; Get-SsSteps | ForEach-Object { Write-Host ("  {0,-14} {1}{2}" -f $_.Id, $_.Nome, $(if ($_.Default) { '  [*]' } else { '' })) }
    exit 0
}
$p = $profiles | Where-Object { $_.Nome -eq $Profilo -or ([IO.Path]::GetFileNameWithoutExtension($_.File)) -eq $Profilo } | Select-Object -First 1
if (-not $p) { Write-Host "Profilo '$Profilo' non trovato (usa -Lista)." -ForegroundColor Red; exit 1 }
if (-not $Piano -and -not ($Passi -and $Passi.Count -eq 1 -and $Passi[0] -eq 'PuliziaPersistenti')) {
    try { Assert-SsProfileValid -ProfileData $p.Dati -ProfileName $p.Nome } catch { Write-Host "ERRORE: $($_.Exception.Message)" -ForegroundColor Red; exit 1 }
}
$colors = @{ INFO = 'Gray'; OK = 'Green'; WARN = 'Yellow'; ERROR = 'Red'; STEP = 'Cyan' }
$cancel = [ref]$false
Initialize-SsCallbacks -OnLog { param($l, $m) Write-Host ("[{0,-5}] {1}" -f $l, $m) -ForegroundColor $colors[$l] } -OnProgress { param($pc, $s) if ($pc -ge 0) { Write-Progress -Activity 'VM Setup Suite' -Status $s -PercentComplete $pc } } -Cancel $cancel
if (-not $Passi) { $Passi = @(Get-SsSteps | Where-Object Default | Select-Object -ExpandProperty Id); if ($BitLocker) { $Passi += 'BitLocker' }; if ($WindowsUpdate) { $Passi += 'WindowsUpdate' }; if ($Dominio) { $Passi += 'Dominio' } }
try { Assert-SsStepIds -StepIds $Passi } catch { Write-Host "ERRORE: $($_.Exception.Message)" -ForegroundColor Red; exit 1 }
$opts = @{ NomePC = $NomePC; PuntoRipristino = (-not $NoRestorePoint); ContinuaSenzaRipristino = [bool]$ContinuaSenzaRipristino; BitLocker = ($Passi -contains 'BitLocker'); BitLockerKeyFolder = $BitLockerKeyFolder; BitLockerAllowSystemDriveKey = [bool]$BitLockerChiaveDiscoSistema; WindowsUpdate = ($Passi -contains 'WindowsUpdate'); AppsExtra = $AppsExtra; ProfileFolder = (Join-Path $root 'Profili') }
if ($Piano) {
    try { $plan = Get-SsSetupPlan -Profile $p -StepIds $Passi -Options $opts; Write-Output (Format-SsSetupPlan -Plan $plan); if ($plan.Eseguibile) { exit 0 } else { exit 1 } }
    catch { Write-Host "ERRORE PIANO: $($_.Exception.Message)" -ForegroundColor Red; exit 1 }
}
if ($Passi -contains 'BitLocker') {
    $keyErr = Test-SsBitLockerKeyFolder -Folder $BitLockerKeyFolder -AllowSystemDrive:$BitLockerChiaveDiscoSistema
    if ($keyErr) { Write-Host "ERRORE: $keyErr" -ForegroundColor Red; Write-Host "Esempio: -BitLocker -BitLockerKeyFolder E:\ChiaviBitLocker (unita' rimovibile o di rete). Per salvare comunque sul disco di sistema serve la conferma esplicita -BitLockerChiaveDiscoSistema." -ForegroundColor Yellow; exit 1 }
}
# Conferma prima di applicare: -Force la salta solo per automazione/RMM presidiata.
Write-Host "`nRIEPILOGO" -ForegroundColor Cyan
Write-Host ("  Profilo: {0}" -f $p.Nome)
Write-Host ("  Passi ({0}): {1}" -f $Passi.Count, ($Passi -join ', '))
Write-Host ("  Nome PC: {0} | Punto di ripristino: {1} | Dominio: {2}" -f $(if ($NomePC) { $NomePC } else { '(invariato)' }), $(if ($NoRestorePoint) { 'NO' } else { 'si' }), $(if ($Dominio) { $Dominio } else { '(nessuno)' }))
if ($Passi -contains 'BitLocker') { Write-Host ("  BitLocker: chiave in {0}{1}" -f $BitLockerKeyFolder, $(if ($BitLockerChiaveDiscoSistema) { ' (DISCO DI SISTEMA: conferma esplicita)' } else { '' })) }
Write-Host "  Alcune operazioni non sono reversibili (rimozione app, BitLocker, join dominio)." -ForegroundColor Yellow
if ($Force) { Write-Host "Conferma saltata con -Force (automazione/RMM)." -ForegroundColor Yellow }
else {
    try { $risposta = Read-Host "Scrivi SI per applicare la configurazione a questo PC ($env:COMPUTERNAME)" } catch { Write-Host "ERRORE: conferma interattiva non disponibile in questa sessione. Per l'automazione non interattiva usa -Force consapevolmente." -ForegroundColor Red; exit 1 }
    if ($risposta -notmatch '^(SI|Si|si|sì|Sì)$') { Write-Host "Annullato dall'utente: nessuna modifica applicata." -ForegroundColor Yellow; exit 1 }
}
if ($Dominio) { $opts.Dominio = $Dominio; $opts.DominioCredenziali = Get-Credential -Message "Credenziali dominio $Dominio" }
try {
    $r = Start-SsSetup -Profile $p -StepIds $Passi -Options $opts
    Write-Progress -Activity 'VM Setup Suite' -Completed
    if ($r.Errori -gt 0) {
        Write-Host ("`nCompletato CON ERRORI PARZIALI: {0} passi, {1} con errori. Riavvio necessario: {2}. Log: {3}" -f $r.Passi.Count, $r.Errori, $r.RiavvioNecessario, $r.Log) -ForegroundColor Yellow
        $r.Passi | Where-Object Esito -eq 'ERRORE' | ForEach-Object { Write-Host ("  ERRORE: {0} - {1}" -f $_.Passo, $_.Errore) -ForegroundColor Red }
    } else {
        Write-Host ("`nCompletato: {0} passi, 0 errori. Riavvio necessario: {1}. Log: {2}" -f $r.Passi.Count, $r.RiavvioNecessario, $r.Log) -ForegroundColor Cyan
    }
    if ($Riavvia -and $r.RiavvioNecessario) { Restart-Computer -Force }
    exit (Get-SsExitCode -ErrorCount $r.Errori)
} catch { Write-Host "ERRORE FATALE: $($_.Exception.Message)" -ForegroundColor Red; exit (Get-SsExitCode -Fatal) }
