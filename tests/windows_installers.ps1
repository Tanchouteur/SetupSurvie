# Run with Windows PowerShell 5.1 in CI; all machine mutations are mocked.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
foreach ($path in @((Join-Path $root 'scripts'), $PSScriptRoot)) {
    Get-ChildItem -LiteralPath $path -Filter '*.ps1' | ForEach-Object {
        $tokens = $null; $errors = $null
        $null = [Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$tokens, [ref]$errors)
        if ($errors.Count) { throw ($_.Name + ': ' + (($errors | ForEach-Object { 'line ' + $_.Extent.StartLineNumber + ': ' + $_.Message }) -join '; ')) }
    }
}
. (Join-Path $root 'scripts\prepare-windows.ps1') -Check -CacheDir (Join-Path $env:TEMP ('survie-mock-' + [guid]::NewGuid()))
function Assert($Condition, $Message) { if (-not $Condition) { throw $Message } }
# The duplication button can install just Python from a verified local kit.
& {
    . (Join-Path $root 'scripts\windows-common.ps1')
    $fixture = Join-Path ([IO.Path]::GetTempPath()) ('survie-dupliquer-python-' + [guid]::NewGuid())
    $null = New-Item -ItemType Directory -Path (Join-Path $fixture 'app/deploy'), (Join-Path $fixture 'installateurs-windows') -Force
    $file = 'python-3.13.17-amd64.exe'
    $installer = Join-Path $fixture "installateurs-windows/$file"
    $catalog = Join-Path $fixture 'app/deploy/windows-installers.json'
    $manifest = Join-Path $fixture 'manifest.json'
    $launches = [Collections.Generic.List[object]]::new()
    function Start-Process { param($FilePath, $ArgumentList, [switch]$Wait, [switch]$PassThru)
        $launches.Add(@{Path=$FilePath; Arguments=$ArgumentList})
        return @{ExitCode=0}
    }
    function Update-SurviePath {}
    $existingPython = $false
    function Find-SurviePython { param([switch]$RequireTk)
        if ($RequireTk -or $existingPython) { return @{Path='python.exe'; Prefix=@()} }
    }
    function Invoke-WebRequest { throw 'La duplication hors ligne ne doit pas télécharger.' }
    try {
        [IO.File]::WriteAllText($installer, 'verified test installer')
        @{schema=1; installers=@(@{id='python'; file=$file; sha256=(Get-FileHash -LiteralPath $installer).Hash})} |
            ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $catalog -Encoding UTF8
        @{schema=1; kind='SetupSurvie public pilot kit'; files=@(@{
            path='app/deploy/windows-installers.json'; bytes=(Get-Item -LiteralPath $catalog).Length
            sha256=(Get-FileHash -LiteralPath $catalog).Hash
        })} | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $manifest -Encoding UTF8
        $python = Install-SurvieKitPython $fixture
        Assert ($python.Path -eq 'python.exe') 'Return a Python with Tk'
        Assert ($launches.Count -eq 1 -and $launches[0].Path -eq $installer) 'Only the local Python installer may launch'
        Assert ('Include_tcltk=1' -in $launches[0].Arguments -and 'InstallAllUsers=0' -in $launches[0].Arguments) 'Python must include Tk and install for the current user'
        Assert ('/passive' -in $launches[0].Arguments -and 'Include_test=0' -in $launches[0].Arguments) 'Python must show progress without asking for more choices'
        $existingPython = $true
        $null = Install-SurvieKitPython $fixture
        Assert ($launches.Count -eq 2 -and '/passive' -notin $launches[1].Arguments) 'Keep Python modification interactive if Python already exists'
        [IO.File]::WriteAllText($installer, 'corrupt test installer!')
        $failed = $false
        try { $null = Install-SurvieKitPython $fixture } catch { $failed = $_.Exception.Message -like 'Installateur incomplet ou modifié*' }
        Assert ($failed -and $launches.Count -eq 2) 'Refuse a modified installer before running it'
        [IO.File]::AppendAllText($catalog, ' ')
        $failed = $false
        try { $null = Install-SurvieKitPython $fixture } catch { $failed = $_.Exception.Message -like 'Catalogue Python incomplet*' }
        Assert ($failed -and $launches.Count -eq 2) 'Refuse a modified catalog before running it'
    } finally {
        Remove-Item -LiteralPath $fixture -Recurse -Force
    }
}
# Recovery on a fresh PC uses preparation, then starts Docker, then opens the picker.
& {
    . (Join-Path $root 'scripts\restaurer-donnees-windows.ps1')
    $events = [Collections.Generic.List[string]]::new()
    $testState = @{Docker = ''; Python = $false; Code = 0}
    function Initialize-SurvieTools { $events.Add('paths') }
    function Get-SurvieDockerType { return $testState.Docker }
    function Find-SurvieDockerDesktop { return $null }
    function Find-SurviePython { param([switch]$RequireTk)
        if ($RequireTk -and $testState.Python) { return @{Path='python.exe'; Prefix=@()} }
    }
    function Invoke-SurvieOfflineRestorePreparation([string]$Kit) {
        if ($Kit -ne 'Kit avec espaces') { throw 'The original kit must be passed without splitting its path' }
        $events.Add('prepare')
        if ($testState.Code -eq 0) {
            $testState.Docker = 'linux'
            $testState.Python = $true
        }
        return @{Code=$testState.Code; Details='test error'}
    }
    function Start-SurvieDocker { $events.Add('docker') }
    function Install-SurvieKitPython([string]$Kit) {
        $events.Add('python')
        return @{Path='python.exe'; Prefix=@()}
    }
    $kit = 'Kit avec espaces'
    $python = Initialize-SurvieRestoreRuntime $kit -Confirm { $events.Add('confirm'); $true }
    Assert ($python.Path -eq 'python.exe' -and ($events -join ',') -eq 'paths,confirm,prepare,paths,docker') 'Fresh PC setup must run before Docker opens'
    $events.Clear()
    $python = Initialize-SurvieRestoreRuntime $kit -Installed -Confirm { throw 'Do not ask to install dependencies after restoration' }
    Assert ($python.Path -eq 'python.exe' -and ($events -join ',') -eq 'paths,docker') 'The installed launcher only needs local services'
    $events.Clear()
    $testState.Python = $false
    $python = Initialize-SurvieRestoreRuntime $kit -Confirm { $events.Add('confirm'); $true }
    Assert ($python.Path -eq 'python.exe' -and ($events -join ',') -eq 'paths,confirm,python,docker') 'Prepare only Python when Docker is ready'
    $events.Clear()
    $testState.Docker = ''
    $python = Initialize-SurvieRestoreRuntime $kit -Confirm { $false }
    Assert ($null -eq $python -and ($events -join ',') -eq 'paths') 'Cancel before changing Windows'
    $events.Clear()
    $testState.Code = 3010
    $failed = $false
    try { $null = Initialize-SurvieRestoreRuntime $kit -Confirm { $true } }
    catch { $failed = $_.Exception.Message -like 'Redémarrez Windows*' }
    Assert ($failed -and ($events -join ',') -eq 'paths,prepare') 'A required reboot must stop before the picker and Docker'
}
# Network selection and health checks are isolated from this PC's real network.
& {
    . (Join-Path $root 'scripts\windows-common.ps1')
    function Get-SurviePrivateIPv4 { return @('192.168.50.10') }
    function Read-Host { param($Prompt) return '' }
    Assert ((Select-SurvieLanHost '') -eq '192.168.50.10') 'Enter should select the single trusted network, not silently stay local'
    Assert ((Select-SurvieLanHost 'LOCAL') -eq '') 'Local-only must remain an explicit choice'
    $failed=$false
    try { Select-SurvieLanHost '192.168.90.2' } catch { $failed=$true }
    Assert $failed 'An address outside the detected private networks must be refused'
    function Get-SurviePrivateIPv4 { return @() }
    $failed=$false
    try { Select-SurvieLanHost '' } catch { $failed=$true }
    Assert $failed 'No private network must require an explicit choice'
    function Invoke-RestMethod { param($Uri,$TimeoutSec,$ErrorAction) return @{ok=$true;version='0.1.30'} }
    Test-SurvieLanEndpoint '192.168.50.10' '0.1.30'
    $failed=$false
    try { Test-SurvieLanEndpoint '192.168.50.10' '0.1.29' } catch { $failed=$true }
    Assert $failed 'LAN verification must require the installed version'
}
& {
    . (Join-Path $root 'scripts\windows-common.ps1')
    $fixture=Join-Path $env:TEMP ('survie-firewall-'+[guid]::NewGuid())
    New-Item -ItemType Directory -Path $fixture | Out-Null
    $program=Join-Path $fixture 'ollama.exe'; Set-Content -LiteralPath $program -Value 'fixture only'
    $script:disabled=@()
    function Get-NetFirewallRule { param($Direction,$Action)
        return @([pscustomobject]@{Name='ours';DisplayName='ollama';Profile='Public';Program=$program},
                 [pscustomobject]@{Name='another-install';DisplayName='ollama';Profile='Public';Program='C:\Other\ollama.exe'},
                 [pscustomobject]@{Name='private-rule';DisplayName='ollama';Profile='Private';Program=$program})
    }
    function Get-NetFirewallApplicationFilter { param([Parameter(ValueFromPipeline=$true)]$Rule) process { return @{Program=$Rule.Program} } }
    function Disable-NetFirewallRule { param($Name) $script:disabled+=@($Name) }
    try {
        Disable-SurviePublicOllamaRules $program (Join-Path $fixture 'backup')
        Assert ($script:disabled.Count -eq 1 -and $script:disabled[0] -eq 'ours') 'Only the exact installed public Ollama rule may be disabled'
        Assert (@(Get-ChildItem -LiteralPath (Join-Path $fixture 'backup') -Filter '*.xml').Count -eq 1) 'Keep the old rule for recovery'
    } finally {
        if ((Split-Path $fixture) -ne $env:TEMP) { throw 'Unexpected firewall fixture path' }
        Remove-Item -LiteralPath $fixture -Recurse -Force
    }
}
# Real discovery functions, with a tiny portable-layout fixture and no execution.
& {
    . (Join-Path $root 'scripts\windows-common.ps1')
    $portable = Join-Path $env:TEMP ('survie-tools-' + [guid]::NewGuid())
    function Get-SurvieDockerInstallLocations { return @() }
    $null = New-Item -ItemType Directory -Path (Join-Path $portable 'resources\bin') -Force
    $cli = Join-Path $portable 'resources\bin\docker.exe'
    $desktop = Join-Path $portable 'Docker Desktop.exe'
    Set-Content -LiteralPath $cli -Value 'fixture'
    Set-Content -LiteralPath $desktop -Value 'fixture'
    foreach ($name in @('com.docker.backend.exe','componentsVersion.json')) { Set-Content -LiteralPath (Join-Path $portable ('resources\'+$name)) -Value 'fixture' }
    # A registered folder moved while Docker ran keeps only its locked files: skip it.
    $remnant = Join-Path $portable 'old'
    $null = New-Item -ItemType Directory -Path (Join-Path $remnant 'resources') -Force
    Set-Content -LiteralPath (Join-Path $remnant 'Docker Desktop.exe') -Value 'locked remnant'
    Set-Content -LiteralPath (Join-Path $remnant 'resources\com.docker.backend.exe') -Value 'locked remnant'
    function Get-SurvieDockerInstallLocations { return $remnant }
    function Get-Command { param($Name, $ErrorAction) if ($Name -eq 'docker') { return @{ Source = $cli } }; return $null }
    function Get-Process { param($Name, $ErrorAction) return @() }
    $savedPath = $env:PATH
    $savedProgramFiles = $env:ProgramFiles
    $savedLocalAppData = $env:LOCALAPPDATA
    try {
        $env:ProgramFiles = $portable
        $env:LOCALAPPDATA = $portable
        Assert ((Find-SurvieDockerDesktop) -eq $desktop) 'Docker Desktop must be found next to a portable CLI, not in an incomplete registered folder'
        Assert (-not (Test-SurvieDockerDesktopComplete (Join-Path $remnant 'Docker Desktop.exe'))) 'A moved remnant is incomplete'
        $env:PATH = $portable + ';' + $env:PATH
        Update-SurviePath
        Assert (($env:PATH -split ';') -contains $portable) 'Refreshing PATH must preserve caller portable tools'
    } finally {
        $env:PATH = $savedPath
        $env:ProgramFiles = $savedProgramFiles
        $env:LOCALAPPDATA = $savedLocalAppData
        # $portable is an explicitly created child of TEMP, never an arbitrary path.
        if ((Split-Path $portable) -ne $env:TEMP) { throw 'Unexpected fixture path' }
        Remove-Item -LiteralPath $portable -Recurse -Force
    }
}
& {
    . (Join-Path $root 'scripts\windows-common.ps1')
    $fixture=Join-Path $env:TEMP ('survie-docker-start-'+[guid]::NewGuid())
    New-Item -ItemType Directory -Path $fixture | Out-Null
    try {
        $script:desktopFixture=Join-Path $fixture 'Docker Desktop.exe'
        Set-Content -LiteralPath $script:desktopFixture -Value 'fixture only'
        $script:launches=0; $script:checks=0; $script:registered=$false
        function Find-SurvieDockerDesktop { return $script:desktopFixture }
        function Repair-SurvieDockerRegistration { param($Directory) return $false }
        function Get-SurvieDockerInstallLocations { if ($script:registered) { return (Split-Path $script:desktopFixture) }; return @() }
        function Get-SurvieDockerType { $script:checks++; if ($script:checks -gt 1) { return 'linux' }; return $null }
        function Get-Process { param($Name,$ErrorAction) return @() }
        function Get-CimInstance { param($ClassName) return @{LastBootUpTime=[datetime]'2026-11-01T10:00:00'} }
        function Start-Process { param($FilePath,$WindowStyle) $script:launches++ }
        function Start-Sleep { param($Seconds) }
        $failed=$false
        try { Start-SurvieDocker -Automatic -WorkDir $fixture } catch { $failed=$true }
        Assert ($failed -and $script:launches -eq 0) 'Missing registration must never open the broken GUI'
        $script:registered=$true;$script:checks=0
        Start-SurvieDocker -Automatic -WorkDir $fixture
        Assert ($script:launches -eq 1) 'Registered Docker can be started once'
        $script:checks=0;$failed=$false
        try { Start-SurvieDocker -Automatic -WorkDir $fixture } catch { $failed=$true }
        Assert ($failed -and $script:launches -eq 1) 'A second automatic attempt in the same boot must not open another GUI'
        $script:checks=0
        Start-SurvieDocker -WorkDir $fixture
        Assert ($script:launches -eq 2) 'Explicit manual recovery remains available'
    } finally {
        if ((Split-Path $fixture) -ne $env:TEMP) { throw 'Unexpected Docker fixture path' }
        Remove-Item -LiteralPath $fixture -Recurse -Force
    }
}
# Moved per-user Docker Desktop: its HKCU entry is repointed, never a machine install.
& {
    . (Join-Path $root 'scripts\windows-common.ps1')
    $fixture=Join-Path $env:TEMP ('survie-docker-moved-'+[guid]::NewGuid())
    try {
        foreach ($folder in @('old','new')) { $null=New-Item -ItemType Directory -Path (Join-Path $fixture ($folder+'\resources\bin')) -Force }
        # Same normalization as the repair, which expands short 8.3 names such as RUNNER~1.
        $old=[IO.Path]::GetFullPath((Join-Path $fixture 'old')); $new=[IO.Path]::GetFullPath((Join-Path $fixture 'new'))
        foreach ($folder in @($old,$new)) { Set-Content -LiteralPath (Join-Path $folder 'Docker Desktop.exe') -Value 'fixture' }
        foreach ($name in @('resources\com.docker.backend.exe','resources\componentsVersion.json','resources\bin\docker.exe')) { Set-Content -LiteralPath (Join-Path $new $name) -Value 'fixture' }
        $userKey='HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Docker Desktop'
        $linkKey='HKCU:\Software\Classes\docker-desktop\shell\open\command'
        $script:registry=@{}
        $script:registry[$userKey]=[pscustomobject]@{InstallLocation=$old;DisplayIcon=(Join-Path $old 'Docker Desktop Installer.exe');UninstallString=('"'+$old+'\Docker Desktop Installer.exe" uninstall --installation-dir="'+$old+'"')}
        $script:registry[$linkKey]=[pscustomobject]@{'(default)'=('"'+$old+'\resources\Docker Desktop.exe" "%1"')}
        $script:machine=$false
        function Test-Path { param([string]$LiteralPath,$PathType) if ($LiteralPath -like 'HKLM:*') { return $script:machine }; if ($PathType) { return Microsoft.PowerShell.Management\Test-Path -LiteralPath $LiteralPath -PathType $PathType }; return Microsoft.PowerShell.Management\Test-Path -LiteralPath $LiteralPath }
        function Get-ItemProperty { param([string]$LiteralPath,$ErrorAction) return $script:registry[$LiteralPath] }
        function Set-ItemProperty { param([string]$LiteralPath,[string]$Name,$Value) $script:registry[$LiteralPath].$Name=$Value }
        $script:machine=$true
        Assert (-not (Repair-SurvieDockerRegistration $new)) 'A machine-wide Docker registration must never be changed'
        Assert ($script:registry[$userKey].InstallLocation -eq $old) 'Refused repair leaves the entry intact'
        $script:machine=$false
        Assert (-not (Repair-SurvieDockerRegistration $old)) 'Never register an incomplete folder'
        Assert (Repair-SurvieDockerRegistration $new) 'A moved per-user Docker is repointed to its complete copy'
        $entry=$script:registry[$userKey]
        Assert ($entry.InstallLocation -eq $new -and $entry.UninstallString -notlike ('*'+$old+'\*') -and $entry.DisplayIcon -like ($new+'\*')) 'All entry paths follow the move'
        Assert ($script:registry[$linkKey].'(default)' -like ('"'+$new+'\*')) 'The docker-desktop link follows the move'
        Assert (-not (Repair-SurvieDockerRegistration $new)) 'A working registration is left alone'
    } finally {
        if ((Split-Path $fixture) -ne $env:TEMP) { throw 'Unexpected Docker fixture path' }
        Microsoft.PowerShell.Management\Remove-Item -LiteralPath $fixture -Recurse -Force -ErrorAction SilentlyContinue
    }
}
function Initialize-SurvieTools { }
function Get-SurvieWindowsFacts { return @{ Build = 26100; X64 = $true; Virtualization = $true; Boot = 'fixture' } }
function Test-SurvieWSL { return $true }
function Find-SurviePython { return @{ Path = 'fixture'; Prefix = @() } }
function Find-SurvieDockerDesktop { return 'fixture' }
function Get-SurvieDockerType { return 'linux' }
function Find-SurvieOllama { return 'fixture' }
function Find-SurvieGit { return 'fixture' }
function Get-Command { param($Name, $ErrorAction) return @{ Source = 'mock-nvidia' } }
function mock-nvidia { $global:LASTEXITCODE = 0; return 'Mock GPU, 8192 MiB' }
function Install-SurvieDependency { throw 'Unexpected installation' }
function Invoke-SurvieWSLInstall { throw 'Unexpected WSL modification' }
Assert ((Invoke-SurviePreparation) -eq 0) 'Ready PC must not reinstall or modify dependencies'
function Find-SurvieDockerDesktop { return $null }
Assert ((Invoke-SurviePreparation) -eq 0) 'An accessible Docker engine must not trigger a Desktop reinstall'
function Find-SurvieDockerDesktop { return 'fixture' }
$script:gitPresent = $false
function Find-SurvieGit { if ($script:gitPresent) { return 'fixture' }; return $null }
$failed = $false
try { Invoke-SurviePreparation } catch { $failed = $_.Exception.Message -match 'git manque' }
Assert $failed 'Check must report missing Git without installing it'
$Check = $false
function Install-SurvieDependency($Item, $CacheDir) {
    Assert ($Item.id -eq 'git') 'Only missing Git should be prepared'
    $script:gitPresent = $true
    return 0
}
Assert ((Invoke-SurviePreparation) -eq 0) 'A new Windows installation must prepare missing Git'
$Check = $true
function Find-SurvieGit { return 'fixture' }
function Install-SurvieDependency { throw 'Unexpected installation' }
function Get-SurvieWindowsFacts { return @{ Build = 19045; X64 = $true; Virtualization = $true; Boot = 'fixture' } }
$failed = $false
try { Invoke-SurviePreparation } catch { $failed = $_.Exception.Message -match 'Windows 11' }
Assert $failed 'Unsupported OS must stop before any installation'
function Get-SurvieWindowsFacts { return @{ Build = 26100; X64 = $true; Virtualization = $true; Boot = 'fixture' } }
function Test-SurvieWSL { return $false }
$failed = $false
try { Invoke-SurviePreparation } catch { $failed = $_.Exception.Message -match 'WSL 2' }
Assert $failed 'Check mode must never install WSL'
$Check = $false
$script:wslCalls = 0
function Invoke-SurvieWSLInstall { $script:wslCalls++ }
Assert ((Invoke-SurviePreparation) -eq 3010) 'WSL installation must require an explicit reboot'
Assert ((Invoke-SurviePreparation) -eq 3010) 'Same boot must not repeat WSL installation'
Assert ($script:wslCalls -eq 1) 'WSL must be installed once per boot'
Remove-Item -LiteralPath $CacheDir -Recurse -Force
$file = Join-Path $env:TEMP ('survie-hash-' + [guid]::NewGuid())
try {
    Set-Content -LiteralPath $file -Value 'tiny installer fixture'
    $hash = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash
    Assert-SurvieInstallerHash $file $hash
    $failed = $false
    try { Assert-SurvieInstallerHash $file ('0' * 64) } catch { $failed = $true }
    Assert $failed 'A corrupt installer must never be executed'
} finally { Remove-Item -LiteralPath $file -Force }
# The single entry point must never continue after a failed check or reboot request.
& {
    . (Join-Path $root 'scripts\install-all-windows.ps1') -BaseDir 'D:\test avec espaces' -Resume -NoStartup -NoBrowser
    function Get-SurvieResumeKit($Directory) { return 'E:\kit hors ligne' }
    $script:steps = @()
    $script:preparationCode = 3010
    $script:installationCode = 0
    function Invoke-SurvieInstallerScript($Script, $Arguments) {
        $script:steps += @{ Script = $Script; Arguments = $Arguments }
        if ($Script -eq 'prepare-windows.ps1') { return $script:preparationCode }
        return $script:installationCode
    }
    Assert ((Invoke-SurvieWindowsInstall) -eq 3010) 'Reboot code must be preserved'
    Assert ($script:steps.Count -eq 1) 'No application install before reboot'
    $script:steps = @(); $script:preparationCode = 1
    Assert ((Invoke-SurvieWindowsInstall) -eq 1) 'Preparation errors must be preserved'
    Assert ($script:steps.Count -eq 1) 'No application install after preparation failure'
    $script:steps = @(); $script:preparationCode = 0; $Check = $true
    Assert ((Invoke-SurvieWindowsInstall) -eq 0) 'Check must succeed without installation'
    Assert ($script:steps.Count -eq 1) 'Check mode must not start application installation'
    $script:steps = @(); $Check = $false
    Assert ((Invoke-SurvieWindowsInstall) -eq 0) 'Prepared PC must continue automatically'
    Assert ($script:steps.Count -eq 2) 'Both stages must run'
    Assert ($script:steps[0].Arguments -contains '-Kit' -and $script:steps[0].Arguments -contains 'E:\kit hors ligne') 'The journal kit must select offline preparation'
    Assert ($script:steps[1].Arguments -contains 'E:\kit hors ligne' -and $script:steps[1].Arguments -contains '-SourceChosen') 'The same kit must reach the application installer'
    Assert ($script:steps[1].Arguments -contains 'D:\test avec espaces') 'Paths with spaces must remain one argument'
    Assert ($script:steps[1].Arguments -contains '-Resume') 'Resume must reach the application installer'
    Assert ($script:steps[1].Arguments -contains '-NoStartup') 'Startup choice must be preserved'
    $script:steps = @(); $script:installationCode = 1
    Assert ((Invoke-SurvieWindowsInstall) -eq 1) 'Application installation errors must reach the caller'
}
# Offline preparation uses only installers on the media and preserves the reboot boundary.
& {
    $fixture = Join-Path $env:TEMP ('survie-offline-' + [guid]::NewGuid())
    $null = New-Item -ItemType Directory -Path $fixture
    try {
        $cache = Join-Path $fixture 'local-status'
        . (Join-Path $root 'scripts\prepare-windows.ps1') -Kit $fixture -CacheDir $cache
        '{"schema":1,"kind":"SetupSurvie public pilot kit","files":[]}' |
            Set-Content -LiteralPath (Join-Path $fixture 'manifest.json')
        $script:boot = 'first'
        $script:platform = $false
        $script:wslReady = $false
        $script:missing = 'docker'
        $script:launched = @()
        $script:downloads = @()
        function Initialize-SurvieTools { }
        function Get-SurvieWindowsFacts { return @{ Build = 26100; X64 = $true; Virtualization = $true; Boot = $script:boot } }
        function Test-SurvieWSL { return $script:wslReady }
        function Test-SurvieVirtualMachinePlatform { return $script:platform }
        function Test-SurvieDependencyPresent($Id) { return ($Id -eq 'docker' -and -not $script:missing) -or $Id -ne 'docker' }
        function Invoke-SurvieWSLInstall { throw 'Internet WSL flow attempted' }
        function Get-SurvieInstaller($Item, $CacheDir, [switch]$Offline) {
            Assert ($CacheDir -eq (Join-Path $fixture 'installateurs-windows')) 'Installers must be found in the kit'
            if ($DownloadOnly) {
                Assert (-not $Offline) 'Only the explicit media preparation may download'
                $script:downloads += $Item.id
            } else {
                Assert $Offline 'Installer lookup must stay offline'
                if ($Item.id -eq $script:missing) { throw 'Docker manquant dans la fixture.' }
            }
            return (Join-Path $CacheDir $Item.file)
        }
        function Start-Process($FilePath, $ArgumentList, $Verb, [switch]$Wait, [switch]$PassThru) {
            $script:launched += @{
                Path = $FilePath; Arguments = $ArgumentList; Verb = $Verb
            }
            return @{ ExitCode = 3010 }
        }
        function Get-Command { param($Name, $ErrorAction) return $null }
        $failed = $false
        try { Invoke-SurviePreparation } catch { $failed = $_.Exception.Message -match 'Docker manquant' }
        Assert ($failed -and $script:launched.Count -eq 0) 'All installers needed must be checked before DISM or MSI'
        $script:missing = ''
        Assert ((Invoke-SurviePreparation) -eq 3010) 'Enabling the Windows feature can require reboot'
        Assert ((Invoke-SurviePreparation) -eq 3010 -and $script:launched.Count -eq 1) 'Same boot must not run DISM again'
        Assert ($script:launched[0].Path -like '*dism.exe' -and $script:launched[0].Arguments -match '/LimitAccess' -and $script:launched[0].Verb -eq 'RunAs') 'DISM must use local sources and UAC'
        $script:boot = 'after-platform'
        $script:platform = $true
        Assert ((Invoke-SurviePreparation) -eq 3010) 'Installing the WSL MSI requires an explicit restart'
        Assert ($script:launched.Count -eq 2 -and $script:launched[1].Path -like '*msiexec.exe' -and $script:launched[1].Arguments -match 'installateurs-windows.*\.msi') 'WSL must come from the local MSI'
        $script:boot = 'after-msi'
        $script:wslReady = $true
        Assert ((Invoke-SurviePreparation) -eq 0) 'A disconnected setup can continue without NVIDIA'
        Assert ($script:launched.Count -eq 2) 'Ready machine must not install prerequisites again'
        $DownloadOnly = $true
        Assert ((Invoke-SurviePreparation) -eq 0 -and $script:downloads.Count -eq 5) 'Preloading prepares WSL and four dependencies'
        Assert ($script:launched.Count -eq 2) 'Preloading must not run any installer'
    } finally {
        Remove-Item -LiteralPath $fixture -Recurse -Force
    }
}

& {
    . (Join-Path $root 'scripts\windows-common.ps1')
    function Invoke-WebRequest { throw 'Network was used' }
    $fixture = Join-Path $env:TEMP ('survie-no-network-' + [guid]::NewGuid())
    $item = @{ file = 'fixture.exe'; id = 'fixture'; sha256 = ('0' * 64) }
    $failed = $false
    try { Get-SurvieInstaller $item $fixture -Offline } catch {
        $failed = $_.Exception.Message -match 'Installateur manquant dans le kit'
    }
    Assert ($failed -and -not (Test-Path -LiteralPath $fixture)) 'Offline missing dependency must not download or alter the kit'
}

# A double-click launched inside kit/app must select the media before preparation.
& {
    $fixture = Join-Path $env:TEMP ('survie-kit-entry-' + [guid]::NewGuid())
    $scripts = Join-Path $fixture 'app\scripts'
    $null = New-Item -ItemType Directory -Path $scripts -Force
    try {
        $entry = Join-Path $scripts 'install-all-windows.ps1'
        Copy-Item -LiteralPath (Join-Path $root 'scripts\install-all-windows.ps1') -Destination $entry
        $kitIdentity = [guid]::NewGuid().ToString()
        Set-Content -LiteralPath (Join-Path $fixture 'manifest.json') -Value ('{"id":"' + $kitIdentity + '"}')
        . $entry
        function Read-Host { throw 'An embedded kit should be detected without asking' }
        $actual = Select-SurvieInstallKit $survieInstallerScripts
        Assert $actual 'The double-clicked launcher must find a kit'
        $selectedManifest = Get-Content -LiteralPath (Join-Path $actual 'manifest.json') -Raw | ConvertFrom-Json
        Assert ($selectedManifest.id -eq $kitIdentity) 'The double-clicked launcher must use its own kit'
    } finally {
        Remove-Item -LiteralPath $fixture -Recurse -Force
    }
}

Write-Host 'Windows installer checks passed; no real dependency installed.'
