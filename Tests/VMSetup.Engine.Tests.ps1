<#
Test di regressione per la logica pura di VMSetup.Engine (validazione profili/segnaposto,
validazione passi, codici di uscita, pin Win11Debloat, percorso chiave BitLocker,
gate punto di ripristino, scadenze utente, coerenza versione).
Eseguibili anche fuori da Windows:  Invoke-Pester .\Tests\VMSetup.Engine.Tests.ps1
#>
BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    if (-not $env:TEMP) { $env:TEMP = [IO.Path]::GetTempPath() }
    $t = [IO.File]::ReadAllText((Join-Path $script:Root 'VMSetup.Engine.psm1'), [Text.Encoding]::UTF8)
    Import-Module (New-Module -Name 'VMSetup.Engine' -ScriptBlock ([scriptblock]::Create($t))) -Force
    $script:Profiles = @(Get-SsProfiles -Folder (Join-Path $script:Root 'Profili'))
    function Get-ProfileByFile([string]$Base) { $script:Profiles | Where-Object { [IO.Path]::GetFileNameWithoutExtension($_.File) -eq $Base } | Select-Object -First 1 }
}

Describe 'Validazione profili e segnaposto' {
    It 'Ufficio (esempio) viene bloccato elencando i campi segnaposto' {
        $p = Get-ProfileByFile 'Ufficio'
        $found = @(Get-SsProfilePlaceholders -ProfileData $p.Dati)
        $found.Campo | Should -Contain 'Stampanti[0].Condivisa'
        $found.Campo | Should -Contain 'Unita[0].Percorso'
        $found.Campo | Should -Contain 'Collegamenti[0].Url'
        $found.Campo | Should -Contain 'Esempio'
        { Assert-SsProfileValid -ProfileData $p.Dati -ProfileName $p.Nome } | Should -Throw '*segnaposto da sostituire*'
    }
    It 'Produzione (esempio) viene bloccato' {
        $p = Get-ProfileByFile 'Produzione'
        @(Get-SsProfilePlaceholders -ProfileData $p.Dati).Count | Should -BeGreaterThan 0
        { Assert-SsProfileValid -ProfileData $p.Dati -ProfileName $p.Nome } | Should -Throw '*non eseguibile*'
    }
    It 'Base e Portatile sono eseguibili (nessun segnaposto)' {
        foreach ($b in 'Base', 'Portatile') {
            $p = Get-ProfileByFile $b
            @(Get-SsProfilePlaceholders -ProfileData $p.Dati).Count | Should -Be 0
            { Assert-SsProfileValid -ProfileData $p.Dati -ProfileName $p.Nome } | Should -Not -Throw
        }
    }
    It 'un profilo personalizzato con valori reali passa la validazione' {
        $d = [pscustomobject]@{ Nome = 'Sede'; Esempio = $false; Unita = @([pscustomobject]@{ Lettera = 'S'; Percorso = '\\SRVFILE01\Dati' }); Collegamenti = @([pscustomobject]@{ Nome = 'Gestionale'; Url = 'https://gestionale.sede.it' }) }
        { Assert-SsProfileValid -ProfileData $d -ProfileName 'Sede' } | Should -Not -Throw
    }
    It 'Esempio=true blocca anche senza segnaposto nei valori' {
        $d = [pscustomobject]@{ Nome = 'X'; Esempio = $true; Apps = @('Google.Chrome') }
        @(Get-SsProfilePlaceholders -ProfileData $d).Campo | Should -Contain 'Esempio'
    }
    It 'rileva segnaposto generici TODO e tra parentesi angolari' {
        $d = [pscustomobject]@{ Nome = 'X'; Stampanti = @([pscustomobject]@{ Condivisa = '\\<server>\Stampante' }); Sfondo = 'TODO.jpg' }
        $found = @(Get-SsProfilePlaceholders -ProfileData $d)
        $found.Campo | Should -Contain 'Stampanti[0].Condivisa'
        $found.Campo | Should -Contain 'Sfondo'
    }
    It 'Nome e Descrizione sono metadati e non vengono scansionati' {
        $d = [pscustomobject]@{ Nome = 'X'; Descrizione = 'sostituisci \\SERVER con il server reale'; Apps = @('Google.Chrome') }
        @(Get-SsProfilePlaceholders -ProfileData $d).Count | Should -Be 0
    }
}

Describe 'Validazione passi CLI' {
    It 'accetta Id validi' {
        { Assert-SsStepIds -StepIds @('Prerequisiti', 'Impostazioni', 'PuliziaPersistenti') } | Should -Not -Throw
    }
    It 'un Id inesistente e'' un errore chiaro con l''elenco dei passi validi' {
        { Assert-SsStepIds -StepIds @('Prerequisiti', 'PassoInventato') } | Should -Throw '*Passi non validi: PassoInventato*'
        { Assert-SsStepIds -StepIds @('PassoInventato') } | Should -Throw '*Prerequisiti*'
    }
    It 'nessun passo selezionato e'' un errore' {
        { Assert-SsStepIds -StepIds @() } | Should -Throw '*Nessun passo selezionato*'
    }
    It 'Get-SsInvalidStepIds restituisce solo gli Id sconosciuti' {
        @(Get-SsInvalidStepIds -StepIds @('Energia', 'Foo', 'Bar')) | Should -Be @('Foo', 'Bar')
    }
}

Describe 'Codici di uscita e fallimenti parziali' {
    It '0 senza errori, 2 con errori, 1 fatale' {
        Get-SsExitCode -ErrorCount 0 | Should -Be 0
        Get-SsExitCode -ErrorCount 1 | Should -Be 2
        Get-SsExitCode -ErrorCount 5 | Should -Be 2
        Get-SsExitCode -Fatal | Should -Be 1
        Get-SsExitCode -ErrorCount 3 -Fatal | Should -Be 1
    }
    It 'Add-SsStepFailure registra il fallimento parziale del passo' {
        Clear-SsStepFailures
        @(Get-SsStepFailures).Count | Should -Be 0
        Add-SsStepFailure 'App non installate: X.'
        @(Get-SsStepFailures) | Should -Be @('App non installate: X.')
        Clear-SsStepFailures
        @(Get-SsStepFailures).Count | Should -Be 0
    }
    It 'Start-SsSetup con passo inesistente fallisce subito' {
        $p = Get-ProfileByFile 'Base'
        { Start-SsSetup -Profile $p -StepIds @('PassoInventato') -Options @{} } | Should -Throw '*Passi non validi*'
    }
    It 'Start-SsSetup con profilo di esempio viene bloccato' {
        $p = Get-ProfileByFile 'Ufficio'
        { Start-SsSetup -Profile $p -StepIds @('Impostazioni') -Options @{} } | Should -Throw '*segnaposto*'
    }
    It 'un passo con fallimento parziale produce Errori=1 e CodiceUscita=2' {
        $dati = [pscustomobject]@{ Nome = 'Test'; Sfondo = 'sfondo-inesistente.jpg' }
        $prof = [pscustomobject]@{ Nome = 'Test'; Descrizione = ''; File = ''; Dati = $dati }
        $r = Start-SsSetup -Profile $prof -StepIds @('Sfondo') -Options @{ ProfileFolder = (Join-Path $script:Root 'Profili') }
        $r.Errori | Should -Be 2
        $r.CodiceUscita | Should -Be 2
        $r.Passi[0].Esito | Should -Be 'ERRORE'
        $r.Passi[0].Errore | Should -Match 'Sfondo non impostato'
    }
    It 'la sola PuliziaPersistenti funziona anche con un profilo di esempio' {
        $p = Get-ProfileByFile 'Ufficio'
        $r = Start-SsSetup -Profile $p -StepIds @('PuliziaPersistenti') -Options @{}
        $r.Passi.Count | Should -Be 2  # passo + verifica finale
        $r.CodiceUscita | Should -BeIn @(0, 2)
    }
}

Describe 'Chiave BitLocker: percorso fuori dal disco cifrato' {
    It 'riconosce il disco di sistema' {
        Test-SsPathOnSystemDrive -Path 'C:\ProgramData\VMSetup' -SystemDrive 'C:' | Should -BeTrue
        Test-SsPathOnSystemDrive -Path 'c:\Chiavi' -SystemDrive 'C:' | Should -BeTrue
        Test-SsPathOnSystemDrive -Path 'E:\Chiavi' -SystemDrive 'C:' | Should -BeFalse
        Test-SsPathOnSystemDrive -Path '\\server\condivisione' -SystemDrive 'C:' | Should -BeFalse
        Test-SsPathOnSystemDrive -Path '' -SystemDrive 'C:' | Should -BeFalse
    }
    It 'cartella mancante = errore bloccante' {
        Test-SsBitLockerKeyFolder -Folder '' -SystemDrive 'C:' | Should -Match 'non indicata'
        Test-SsBitLockerKeyFolder -Folder $null -SystemDrive 'C:' | Should -Match 'rimovibile o di rete'
    }
    It 'disco di sistema senza conferma = errore bloccante che spiega il rischio' {
        Test-SsBitLockerKeyFolder -Folder 'C:\Chiavi' -SystemDrive 'C:' | Should -Match 'guasta'
    }
    It 'disco di sistema con conferma esplicita = accettato' {
        Test-SsBitLockerKeyFolder -Folder 'C:\Chiavi' -AllowSystemDrive -SystemDrive 'C:' | Should -BeNullOrEmpty
    }
    It 'altra partizione sullo stesso disco fisico = errore bloccante' {
        Test-SsBitLockerKeyFolder -Folder 'D:\Chiavi' -SystemDrive 'C:' -KeyDiskNumber 0 -SystemDiskNumber 0 | Should -Match 'stesso disco fisico'
        Test-SsBitLockerKeyFolder -Folder 'D:\Chiavi' -AllowSystemDrive -SystemDrive 'C:' -KeyDiskNumber 0 -SystemDiskNumber 0 | Should -BeNullOrEmpty
        Test-SsBitLockerKeyFolder -Folder 'E:\Chiavi' -SystemDrive 'C:' -KeyDiskNumber 1 -SystemDiskNumber 0 | Should -BeNullOrEmpty
    }
    It 'unita'' rimovibile o rete = accettato' {
        Test-SsBitLockerKeyFolder -Folder 'E:\ChiaviBitLocker' -SystemDrive 'C:' | Should -BeNullOrEmpty
        Test-SsBitLockerKeyFolder -Folder '\\SRV\Chiavi' -SystemDrive 'C:' | Should -BeNullOrEmpty
    }
}

Describe 'Win11Debloat pinnato e verificato' {
    It 'il pin punta a una release specifica, mai a master' {
        $pin = Get-SsWin11DebloatPin
        $pin.Versione | Should -Match '^\d{4}\.\d{2}\.\d{2}$'
        $pin.Commit | Should -Match '^[0-9a-f]{40}$'
        $pin.Url | Should -Match ([regex]::Escape($pin.Versione))
        $pin.Url | Should -Not -Match 'master'
        $pin.Sha256 | Should -Match '^[0-9a-f]{64}$'
    }
    It 'Test-SsFileSha256 accetta solo l''hash corretto' {
        $f = Join-Path ([IO.Path]::GetTempPath()) ('vmsetup-hash-' + [guid]::NewGuid().ToString('N') + '.bin')
        try {
            [IO.File]::WriteAllBytes($f, [Text.Encoding]::UTF8.GetBytes('contenuto di prova'))
            $h = (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash
            Test-SsFileSha256 -Path $f -Expected $h | Should -BeTrue
            Test-SsFileSha256 -Path $f -Expected ('0' * 64) | Should -BeFalse
            Test-SsFileSha256 -Path ($f + '.manca') -Expected $h | Should -BeFalse
        } finally { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'Gate punto di ripristino' {
    It 'si ferma solo se richiesto, fallito e senza conferma' {
        Test-SsRestorePointGate -Requested $true -Failed $true -ContinueWithoutRestore $false | Should -BeTrue
        Test-SsRestorePointGate -Requested $true -Failed $true -ContinueWithoutRestore $true | Should -BeFalse
        Test-SsRestorePointGate -Requested $true -Failed $false -ContinueWithoutRestore $false | Should -BeFalse
        Test-SsRestorePointGate -Requested $false -Failed $true -ContinueWithoutRestore $false | Should -BeFalse
    }
}

Describe 'Scadenze utente: default sicuro' {
    It 'senza campi nel profilo password e account hanno scadenza' {
        $o = Get-SsUserExpiryOptions -User ([pscustomobject]@{ Nome = 'ufficio' })
        $o.PasswordSenzaScadenza | Should -BeFalse
        $o.AccountSenzaScadenza | Should -BeFalse
    }
    It 'senza scadenza solo su richiesta esplicita' {
        $o = Get-SsUserExpiryOptions -User ([pscustomobject]@{ Nome = 'kiosk'; PasswordSenzaScadenza = $true })
        $o.PasswordSenzaScadenza | Should -BeTrue
        $o.AccountSenzaScadenza | Should -BeFalse
    }
}

Describe 'Coerenza versione 1.0.1' {
    It 'motore, build, installer, GUI e README dichiarano la stessa versione' {
        $v = Get-SsEngineVersion
        $v | Should -Be '1.0.1'
        (Get-Content (Join-Path $script:Root 'Build.ps1') -Raw) | Should -Match ([regex]::Escape("[string]`$Version = '$v'"))
        (Get-Content (Join-Path $script:Root 'installer.iss') -Raw) | Should -Match ([regex]::Escape("#define MyAppVersion `"$v`""))
        (Get-Content (Join-Path $script:Root 'GUI.xaml') -Raw) | Should -Match ([regex]::Escape("VM Setup Suite v$v"))
        (Get-Content (Join-Path $script:Root 'README.md') -Raw) | Should -Match ([regex]::Escape("Versione $v"))
        Test-Path (Join-Path $script:Root "NoteDiRelease-$v.md") | Should -BeTrue
    }
    It 'la build CI prende la versione dal codice, non dal numero di run' {
        $ci = Get-Content (Join-Path $script:Root '.github\workflows\build.yml') -Raw
        $ci | Should -Not -Match '1\.0\.'' \+ \$env:GITHUB_RUN_NUMBER'
        $ci | Should -Match 'script:Version'
    }
    It 'LICENSE MIT presente e nessuna dicitura uso interno nel motore' {
        (Get-Content (Join-Path $script:Root 'LICENSE') -Raw) | Should -Match 'MIT License'
        (Get-Content (Join-Path $script:Root 'LICENSE') -Raw) | Should -Match 'Copyright \(c\) 2026 vm technology'
        (Get-Content (Join-Path $script:Root 'VMSetup.Engine.psm1') -Raw) | Should -Not -Match 'uso interno'
    }
}

Describe 'Piano dry-run e gate non aggirabile' {
    It 'Resolve-SsStepIds inserisce Prerequisiti se ripristino richiesto' {
        @(Resolve-SsStepIds -StepIds @('Impostazioni') -Options @{ PuntoRipristino = $true }) | Should -Be @('Prerequisiti', 'Impostazioni')
        @(Resolve-SsStepIds -StepIds @('PuliziaPersistenti') -Options @{ PuntoRipristino = $true }) | Should -Be @('PuliziaPersistenti')
        @(Resolve-SsStepIds -StepIds @('Impostazioni') -Options @{ PuntoRipristino = $false }) | Should -Be @('Impostazioni')
    }
    It 'il piano elenca azioni e dichiara nessuna modifica' {
        $p = Get-ProfileByFile 'Base'
        $plan = Get-SsSetupPlan -Profile $p -StepIds @('Impostazioni', 'InstallaApp') -Options @{ PuntoRipristino = $true }
        $plan.DryRun | Should -BeTrue
        $plan.ModificheApplicate | Should -BeFalse
        $plan.Passi.Id | Should -Contain 'Prerequisiti'
        (Format-SsSetupPlan -Plan $plan) | Should -Match 'DRY-RUN: nessuna modifica applicata'
        (Format-SsSetupPlan -Plan $plan) | Should -Match 'Installa con winget'
        # Write-Host non e' catturabile da CI/RMM: il piano CLI deve andare su stdout.
        (Get-Content (Join-Path $script:Root 'VMSetup.CLI.ps1') -Raw) | Should -Match 'Write-Output \(Format-SsSetupPlan -Plan \$plan\)'
    }
    It 'il piano blocca profilo esempio e BitLocker senza chiave esterna' {
        $p = Get-ProfileByFile 'Ufficio'
        $plan = Get-SsSetupPlan -Profile $p -StepIds @('BitLocker') -Options @{ PuntoRipristino = $true; BitLockerKeyFolder = 'C:\Chiavi' }
        $plan.Eseguibile | Should -BeFalse
        ($plan.Blocchi -join ' ') | Should -Match 'segnaposto'
        ($plan.Blocchi -join ' ') | Should -Match 'stesso disco fisico'
        (Format-SsSetupPlan -Plan $plan) | Should -Match 'DRY-RUN: nessuna modifica applicata'
        (Format-SsSetupPlan -Plan $plan) | Should -Match 'BLOCCO:'
        (Format-SsSetupPlan -Plan $plan) | Should -Match 'NON eseguibile'
    }
    It 'CLI e GUI separano Force da ContinuaSenzaRipristino' {
        (Get-Content (Join-Path $script:Root 'VMSetup.CLI.ps1') -Raw) | Should -Match 'ContinuaSenzaRipristino'
        (Get-Content (Join-Path $script:Root 'VMSetup.CLI.ps1') -Raw) | Should -Match '\-Piano'
        (Get-Content (Join-Path $script:Root 'VMSetup.GUI.ps1') -Raw) | Should -Not -Match 'Force = \[bool\]\$ui\.chkContinueNoRestore'
    }
}
