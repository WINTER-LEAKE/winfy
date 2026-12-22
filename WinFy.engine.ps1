#requires -version 5.1
<#
  WinFy engine - headless installer / repair engine for Spotify + Spicetify + ad-block.
  Used by WinFy.ps1 (WPF GUI). Can also be run manually:
    powershell -NoProfile -ExecutionPolicy Bypass -File WinFy.engine.ps1 -Action Status -Json
    powershell -NoProfile -ExecutionPolicy Bypass -File WinFy.engine.ps1 -Action Setup -NoAds
    powershell -NoProfile -ExecutionPolicy Bypass -File WinFy.engine.ps1 -Action Install -NoAds
  Exit codes: 0 = OK | 11 = Spotify Desktop missing | 12 = Store Spotify blocks install | 20 = failed
#>

[CmdletBinding()]
param(
    [ValidateSet('Status', 'Setup', 'Install', 'Repair', 'Uninstall', 'Launch')]
    [string]$Action = 'Status',
    [string]$LogPath = '',
    [switch]$NoAds,
    [switch]$RemoveStore,
    [switch]$Json
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# ---------------------------------------------------------------- constants
$script:AdblockName = 'adblock.js'
$script:AdblockUrl = 'https://raw.githubusercontent.com/rxri/spicetify-extensions/5da6cf1bb723f9efd0177f5fa4f4673b9e0c0936/adblock/adblock.js'
$script:AdblockUrlFallback = 'https://raw.githubusercontent.com/rxri/spicetify-extensions/main/adblock/adblock.js'
$script:AdblockSha256 = '329F8B18B70027C456399EE4C6809BF9244735F2640888845E4971E983E889F8'
$script:SpicetifyInstallUrl = 'https://raw.githubusercontent.com/spicetify/spicetify-cli/master/install.ps1'
$script:SpicetifyInstallSha256 = 'E65D1651DC6E3EACBCB58A56F2979F75AD1AF16423B114D78D411312C0A8E22E'
$script:CacheDir = Join-Path $env:LOCALAPPDATA 'WinFy\cache'
$script:SpicetifyConfig = Join-Path $env:APPDATA 'spicetify\config-xpui.ini'
$script:SpicetifyExtensions = Join-Path $env:APPDATA 'spicetify\Extensions'
$script:DesktopDir = Join-Path $env:APPDATA 'Spotify'
$script:DesktopExe = Join-Path $script:DesktopDir 'Spotify.exe'
$script:DesktopPrefs = Join-Path $script:DesktopDir 'prefs'
$script:Root = $PSScriptRoot
if (-not $script:Root) { $script:Root = Split-Path -Parent $MyInvocation.MyCommand.Path }
$script:BrandExtension = 'winfy-brand.js'
$script:BrandIcon = Join-Path $script:Root 'assets\winfy.ico'
$script:SetupExe = Join-Path $script:Root 'WinFy.exe'
$script:SetupShortcutName = 'WinFy Setup.lnk'
$script:LogWriter = $null

# ---------------------------------------------------------------- logging
function Write-Log {
    param([string]$Message, [string]$Level = 'info')
    $line = '[' + (Get-Date -Format 'HH:mm:ss') + '] ' + $Message
    if ($script:LogWriter) { try { $script:LogWriter.WriteLine($line) } catch { } }
    $color = 'Gray'
    if ($Level -eq 'warn') { $color = 'Yellow' }
    elseif ($Level -eq 'error') { $color = 'Red' }
    elseif ($Level -eq 'ok') { $color = 'Green' }
    elseif ($Level -eq 'step') { $color = 'Cyan' }
    try { Write-Host $line -ForegroundColor $color } catch { }
}

function Initialize-Log {
    if ([string]::IsNullOrWhiteSpace($LogPath)) { return }
    $dir = Split-Path -Parent $LogPath
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $enc = New-Object System.Text.UTF8Encoding($false)
    $script:LogWriter = New-Object System.IO.StreamWriter($LogPath, $false, $enc)
    $script:LogWriter.AutoFlush = $true
}

function Convert-LogLine {
    param($Value)
    $text = ($Value | Out-String).TrimEnd()
    return ($text -replace '\x1b\[[0-9;]*[A-Za-z]', '')
}

# ---------------------------------------------------------------- helpers
function Test-IsAdmin {
    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal -ArgumentList $identity
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function Get-IniValue {
    param([string]$Path, [string]$Section, [string]$Key)
    if (-not (Test-Path -LiteralPath $Path)) { return '' }
    $current = ''
    foreach ($line in (Get-Content -LiteralPath $Path -Encoding UTF8)) {
        if ($line -match '^\s*\[(.+?)\]\s*$') { $current = $Matches[1]; continue }
        if ($current -eq $Section -and $line -match ('^\s*' + [regex]::Escape($Key) + '\s*=\s*(.*)$')) {
            return $Matches[1].Trim()
        }
    }
    return ''
}

function Set-IniValue {
    param([string]$Path, [string]$Section, [string]$Key, [string]$Value)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $lines = @()
    if (Test-Path -LiteralPath $Path) { $lines = @(Get-Content -LiteralPath $Path -Encoding UTF8) }
    $output = New-Object System.Collections.Generic.List[string]
    $inSection = $false
    $done = $false
    $sectionFound = $false
    foreach ($line in $lines) {
        if ($line -match '^\s*\[(.+?)\]\s*$') {
            $sectionName = $Matches[1]
            if ($inSection -and -not $done) { $output.Add($Key + ' = ' + $Value); $done = $true }
            $inSection = ($sectionName -eq $Section)
            if ($inSection) { $sectionFound = $true }
            $output.Add($line)
            continue
        }
        if ($inSection -and -not $done -and $line -match ('^\s*' + [regex]::Escape($Key) + '\s*=')) {
            $output.Add($Key + ' = ' + $Value)
            $done = $true
            continue
        }
        $output.Add($line)
    }
    if ($inSection -and -not $done) { $output.Add($Key + ' = ' + $Value); $done = $true }
    if (-not $sectionFound) {
        $output.Add('[' + $Section + ']')
        $output.Add($Key + ' = ' + $Value)
    }
    [IO.File]::WriteAllLines($Path, $output.ToArray(), (New-Object System.Text.UTF8Encoding($false)))
}

function Set-ExtensionList {
    param([string]$Name, [switch]$Add, [switch]$Remove)
    $current = Get-IniValue -Path $script:SpicetifyConfig -Section 'AdditionalOptions' -Key 'extensions'
    $items = @()
    if ($current) {
        $items = @($current -split '\|' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    }
    $items = @($items | Where-Object { $_.ToLowerInvariant() -ne $Name.ToLowerInvariant() })
    if ($Add) { $items += $Name }
    Set-IniValue -Path $script:SpicetifyConfig -Section 'AdditionalOptions' -Key 'extensions' -Value ($items -join '|')
}

function Invoke-Download {
    param([string]$Uri, [string]$OutFile)
    $tmp = $OutFile + '.part'
    $headers = @{ 'User-Agent' = 'WinFy/1.0' }
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try {
            Write-Log ('Downloading: ' + $Uri) 'step'
            Invoke-WebRequest -Uri $Uri -OutFile $tmp -UseBasicParsing -Headers $headers -TimeoutSec 180
            Move-Item -LiteralPath $tmp -Destination $OutFile -Force
            return
        } catch {
            if ($attempt -eq 3) { throw }
            Write-Log ('Download failed, retrying: ' + $_.Exception.Message) 'warn'
            Start-Sleep -Seconds 2
        }
    }
}

function Invoke-Native {
    param([string]$FilePath, [string[]]$Arguments, [string]$Label)
    Write-Log ($Label + ' ...') 'step'
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $code = 0
    try {
        & $FilePath @Arguments 2>&1 | ForEach-Object {
            $line = Convert-LogLine $_
            if ($line) { Write-Log ('  ' + $line) }
        }
        $code = $LASTEXITCODE
        if ($null -eq $code) { $code = 0 }
    } catch {
        Write-Log ('  ' + $_.Exception.Message) 'warn'
        try { $code = $LASTEXITCODE } catch { }
        if ($null -eq $code) { $code = 1 }
    } finally {
        $ErrorActionPreference = $previous
    }
    return [int]$code
}

function Invoke-SpicetifyPatch {
    param([string]$Spicetify)
    $spa = Join-Path $env:APPDATA 'Spotify\Apps\xpui.spa'
    if (Test-Path -LiteralPath $spa) {
        $code = Invoke-Native -FilePath $Spicetify -Arguments @('backup', 'apply', '-n') -Label 'spicetify backup apply'
        if ($code -eq 0) { return $code }
        Write-Log ('backup apply failed (exit ' + $code + ') — trying restore backup apply') 'warn'
    } else {
        Write-Log 'Spotify is already patched (no xpui.spa) — applying directly'
    }
    $code = Invoke-Native -FilePath $Spicetify -Arguments @('apply', '-n') -Label 'spicetify apply'
    if ($code -eq 0) { return $code }
    Write-Log ('apply failed (exit ' + $code + ') — trying restore backup apply') 'warn'
    return (Invoke-Native -FilePath $Spicetify -Arguments @('restore', 'backup', 'apply', '-n') -Label 'spicetify restore backup apply')
}

function Stop-SpotifyApp {
    $procs = @(Get-Process -Name 'Spotify' -ErrorAction SilentlyContinue)
    if ($procs.Count -eq 0) { return }
    Write-Log ('Closing Spotify (' + $procs.Count + ' process)...') 'step'
    $procs | Stop-Process -Force -ErrorAction SilentlyContinue
    for ($i = 0; $i -lt 24; $i++) {
        if (-not (Get-Process -Name 'Spotify' -ErrorAction SilentlyContinue)) { return }
        Start-Sleep -Milliseconds 250
    }
}

function Start-SpotifyApp {
    if (Test-Path -LiteralPath $script:DesktopExe) {
        Start-Process -FilePath $script:DesktopExe | Out-Null
        Write-Log 'Opening Spotify Desktop' 'ok'
        return
    }
    try {
        $pkg = Get-StorePackage
        if ($pkg) {
            $app = Get-StartApps | Where-Object { $_.AppID -like '*Spotify*' -or $_.Name -like '*Spotify*' } | Select-Object -First 1
            if ($app) {
                Start-Process ('shell:AppsFolder\' + $app.AppID) | Out-Null
                Write-Log 'Opening Spotify (Microsoft Store)' 'ok'
                return
            }
        }
    } catch { }
    Write-Log 'No launchable Spotify found' 'warn'
}

# ---------------------------------------------------------------- legacy branding cleanup
function Stop-BrandHelper {
    try {
        Get-Process -Name 'WinFyBrand' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        $running = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.CommandLine -and $_.CommandLine -like '*WinFy.branding.ps1*' }
        foreach ($proc in @($running)) {
            Stop-Process -Id $proc.ProcessId -Force -ErrorAction SilentlyContinue
        }
    } catch { }
}

function Remove-BrandStartup {
    try {
        $startup = [Environment]::GetFolderPath('Startup')
        if (-not $startup) { return }
        $lnkPath = Join-Path $startup 'WinFy Brand.lnk'
        if (Test-Path -LiteralPath $lnkPath) { Remove-Item -LiteralPath $lnkPath -Force }
    } catch { }
}

function Install-GuardStartup {
    $vbs = Join-Path $script:Root 'scripts\spicetify-guard.vbs'
    if (-not (Test-Path -LiteralPath $vbs)) {
        Write-Log 'Spicetify guard script is missing — skipped' 'warn'
        return
    }
    try {
        $startup = [Environment]::GetFolderPath('Startup')
        if (-not $startup) { return }
        $lnkPath = Join-Path $startup 'WinFy Guard.lnk'
        $shell = New-Object -ComObject WScript.Shell
        $lnk = $shell.CreateShortcut($lnkPath)
        $lnk.TargetPath = Join-Path $env:SystemRoot 'System32\wscript.exe'
        $lnk.Arguments = '//B "' + $vbs + '"'
        $lnk.WorkingDirectory = $script:Root
        $lnk.WindowStyle = 7
        $lnk.IconLocation = $script:BrandIcon + ',0'
        $lnk.Description = 'Re-applies Spicetify after Spotify updates'
        $lnk.Save()
        Write-Log 'Spicetify guard will run automatically at sign-in' 'ok'
    } catch {
        Write-Log ('Could not create the Spicetify guard startup shortcut: ' + $_.Exception.Message) 'warn'
    }
}

function Remove-GuardStartup {
    try {
        $startup = [Environment]::GetFolderPath('Startup')
        if (-not $startup) { return }
        $lnkPath = Join-Path $startup 'WinFy Guard.lnk'
        if (Test-Path -LiteralPath $lnkPath) { Remove-Item -LiteralPath $lnkPath -Force }
    } catch { }
}

function Restore-SpotifyShortcutBranding {
    try {
        $shell = New-Object -ComObject WScript.Shell
        $userStart = Join-Path ([Environment]::GetFolderPath('StartMenu')) 'Programs'
        $commonStart = Join-Path ([Environment]::GetFolderPath('CommonStartMenu')) 'Programs'
        $userDesktop = [Environment]::GetFolderPath('Desktop')
        $commonDesktop = [Environment]::GetFolderPath('CommonDesktopDirectory')

        foreach ($dir in @($userStart, $commonStart, $userDesktop, $commonDesktop)) {
            if (-not $dir -or -not (Test-Path -LiteralPath $dir)) { continue }
            $branded = Join-Path $dir 'WinFy.lnk'
            if (Test-Path -LiteralPath $branded) {
                $lnk = $shell.CreateShortcut($branded)
                if ($lnk.TargetPath -like '*Spotify.exe') {
                    $lnk.IconLocation = $lnk.TargetPath + ',0'
                    $lnk.Description = 'Spotify'
                    $lnk.Save()
                    $plain = Join-Path $dir 'Spotify.lnk'
                    if (-not (Test-Path -LiteralPath $plain)) { Move-Item -LiteralPath $branded -Destination $plain -Force }
                }
            }
            # A Spotify.lnk that still wears the WinFy icon goes back to the Spotify icon.
            $plain = Join-Path $dir 'Spotify.lnk'
            if (Test-Path -LiteralPath $plain) {
                $lnk = $shell.CreateShortcut($plain)
                if ($lnk.TargetPath -like '*Spotify.exe' -and $lnk.IconLocation -ne ($lnk.TargetPath + ',0')) {
                    $lnk.IconLocation = $lnk.TargetPath + ',0'
                    $lnk.Description = 'Spotify'
                    $lnk.Save()
                }
            }
        }

        try {
            Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class WinFyShellNotify2 {
    [DllImport("shell32.dll")] public static extern void SHChangeNotify(int eventId, uint flags, IntPtr item1, IntPtr item2);
}
"@
        } catch { }
        try { [WinFyShellNotify2]::SHChangeNotify(0x08000000, 0, [IntPtr]::Zero, [IntPtr]::Zero) } catch { }
    } catch { }
}

function Install-SetupShortcut {
    if (-not (Test-Path -LiteralPath $script:SetupExe)) { return }
    try {
        $shell = New-Object -ComObject WScript.Shell
        $userStart = Join-Path ([Environment]::GetFolderPath('StartMenu')) 'Programs'
        $commonStart = Join-Path ([Environment]::GetFolderPath('CommonStartMenu')) 'Programs'
        $userDesktop = [Environment]::GetFolderPath('Desktop')
        $commonDesktop = [Environment]::GetFolderPath('CommonDesktopDirectory')

        foreach ($dir in @($userStart, $userDesktop, $commonStart, $commonDesktop)) {
            if (-not $dir -or -not (Test-Path -LiteralPath $dir)) { continue }

            # Any WinFy.lnk that points at the setup app becomes WinFy Setup.lnk.
            $legacy = Join-Path $dir 'WinFy.lnk'
            if (Test-Path -LiteralPath $legacy) {
                $existing = $shell.CreateShortcut($legacy)
                if ($existing.TargetPath -like '*\WinFy.exe') {
                    $renamed = Join-Path $dir $script:SetupShortcutName
                    if (-not (Test-Path -LiteralPath $renamed)) {
                        Move-Item -LiteralPath $legacy -Destination $renamed -Force
                        Write-Log ('Renamed setup shortcut -> ' + $renamed) 'ok'
                    }
                }
            }
        }

        $targets = @($userStart)
        $created = 0
        foreach ($dir in $targets) {
            if (-not $dir -or -not (Test-Path -LiteralPath $dir)) { continue }
            try {
                $lnkPath = Join-Path $dir $script:SetupShortcutName
                $lnk = $shell.CreateShortcut($lnkPath)
                $needsSave = $true
                if (Test-Path -LiteralPath $lnkPath) {
                    $needsSave = ($lnk.TargetPath -ne $script:SetupExe) -or
                                 ($lnk.IconLocation -ne ($script:BrandIcon + ',0')) -or
                                 ($lnk.Description -ne 'WinFy Setup')
                }
                if ($needsSave) {
                    $lnk.TargetPath = $script:SetupExe
                    $lnk.WorkingDirectory = $script:Root
                    $lnk.IconLocation = $script:BrandIcon + ',0'
                    $lnk.Description = 'WinFy Setup'
                    $lnk.WindowStyle = 1
                    $lnk.Save()
                    $created++
                }
            } catch {
                Write-Log ('Could not update the WinFy Setup shortcut in ' + $dir) 'warn'
            }
        }
        if ($created -gt 0) {
            Write-Log ('WinFy Setup shortcut ready (' + $created + ' updated)') 'ok'
            try {
                Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class WinFyShellNotifySetup {
    [DllImport("shell32.dll")] public static extern void SHChangeNotify(int eventId, uint flags, IntPtr item1, IntPtr item2);
}
"@
            } catch { }
            try { [WinFyShellNotifySetup]::SHChangeNotify(0x08000000, 0, [IntPtr]::Zero, [IntPtr]::Zero) } catch { }
        }
    } catch {
        Write-Log ('Could not create the WinFy Setup shortcut: ' + $_.Exception.Message) 'warn'
    }
}

function Install-SpotifyShortcut {
    # A plain "Spotify" shortcut in the Start Menu: after a fresh install the user
    # can search "Spotify" and start the patched client without opening WinFy first.
    if (-not (Test-Path -LiteralPath $script:DesktopExe)) { return }
    try {
        $shell = New-Object -ComObject WScript.Shell
        $startPrograms = Join-Path ([Environment]::GetFolderPath('StartMenu')) 'Programs'
        if (-not $startPrograms -or -not (Test-Path -LiteralPath $startPrograms)) { return }

        $lnkPath = Join-Path $startPrograms 'Spotify.lnk'
        $lnk = $shell.CreateShortcut($lnkPath)
        # plain Spotify shortcut, Spotify icon (no WinFy branding)
        $iconLocation = $script:DesktopExe + ',0'
        $needsSave = $true
        if (Test-Path -LiteralPath $lnkPath) {
            $needsSave = ($lnk.TargetPath -ne $script:DesktopExe) -or
                         ($lnk.IconLocation -ne $iconLocation) -or
                         ($lnk.Description -ne 'Spotify')
        }
        if ($needsSave) {
            $lnk.TargetPath = $script:DesktopExe
            $lnk.WorkingDirectory = $script:DesktopDir
            $lnk.IconLocation = $iconLocation
            $lnk.Description = 'Spotify'
            $lnk.WindowStyle = 1
            $lnk.Save()
            Write-Log 'Spotify shortcut ready (Start Menu)' 'ok'
            try {
                Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class WinFyShellNotifySpotify {
    [DllImport("shell32.dll")] public static extern void SHChangeNotify(int eventId, uint flags, IntPtr item1, IntPtr item2);
}
"@
            } catch { }
            try { [WinFyShellNotifySpotify]::SHChangeNotify(0x08000000, 0, [IntPtr]::Zero, [IntPtr]::Zero) } catch { }
        }
    } catch {
        Write-Log ('Could not create the Spotify shortcut: ' + $_.Exception.Message) 'warn'
    }
}

function Get-StorePackage {
    try {
        $pkg = Get-AppxPackage -Name 'SpotifyAB.SpotifyMusic' -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($pkg) { return $pkg }
    } catch { }
    return $null
}

function Get-SpicetifyExe {
    $local = Join-Path $env:LOCALAPPDATA 'spicetify\spicetify.exe'
    if (Test-Path -LiteralPath $local) { return $local }
    $cmd = Get-Command spicetify.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    $root = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'
    if (Test-Path -LiteralPath $root) {
        $found = Get-ChildItem -LiteralPath $root -Recurse -Filter 'spicetify.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($found) { return $found.FullName }
    }
    return $null
}

function Install-SpicetifyFromRelease {
    try {
        Write-Log 'Downloading Spicetify from GitHub release...' 'step'
        $headers = @{ 'User-Agent' = 'WinFy/1.0' }
        $release = Invoke-RestMethod -Uri 'https://api.github.com/repos/spicetify/cli/releases/latest' -Headers $headers -TimeoutSec 60
        $version = ($release.tag_name -replace '^v', '')
        $arch = 'x64'
        if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { $arch = 'arm64' }
        elseif ($env:PROCESSOR_ARCHITECTURE -eq 'x86') { $arch = 'x32' }
        $url = 'https://github.com/spicetify/cli/releases/download/v' + $version + '/spicetify-' + $version + '-windows-' + $arch + '.zip'
        $zip = Join-Path $env:TEMP 'winfy-spicetify.zip'
        Invoke-Download -Uri $url -OutFile $zip
        $dest = Join-Path $env:LOCALAPPDATA 'spicetify'
        New-Item -ItemType Directory -Path $dest -Force | Out-Null
        Expand-Archive -LiteralPath $zip -DestinationPath $dest -Force
        Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue
        $userPath = [Environment]::GetEnvironmentVariable('PATH', 'User')
        if ($userPath -notlike ('*' + $dest + '*')) {
            [Environment]::SetEnvironmentVariable('PATH', ($userPath.TrimEnd(';') + ';' + $dest), 'User')
        }
        $exe = Join-Path $dest 'spicetify.exe'
        if (Test-Path -LiteralPath $exe) { return $exe }
    } catch {
        Write-Log ('GitHub release install failed: ' + $_.Exception.Message) 'warn'
    }
    return $null
}

function Get-SpicetifyOfficialInstaller {
    $uri = [Uri]$script:SpicetifyInstallUrl
    if ($uri.Scheme -ne 'https' -or $uri.Host -ne 'raw.githubusercontent.com') {
        throw 'official install.ps1 URL is not HTTPS/GitHub as required'
    }
    if (-not (Test-Path -LiteralPath $script:CacheDir)) {
        New-Item -ItemType Directory -Path $script:CacheDir -Force | Out-Null
    }
    $source = Join-Path $script:CacheDir 'spicetify-install.ps1'
    Invoke-Download -Uri $script:SpicetifyInstallUrl -OutFile $source
    $bytes = [IO.File]::ReadAllBytes($source)
    if ($bytes.Length -lt 2048 -or $bytes.Length -gt 204800) {
        throw ('official install.ps1 has an unexpected size (' + $bytes.Length + ' bytes)')
    }
    $text = [IO.File]::ReadAllText($source, [Text.Encoding]::UTF8)
    $markers = @(
        '$spicetifyFolderPath = "$env:LOCALAPPDATA\spicetify"',
        'function Install-Spicetify',
        'function Add-SpicetifyToPath',
        'https://api.github.com/repos/spicetify/cli/releases/latest',
        'https://github.com/spicetify/cli/releases/download/'
    )
    foreach ($marker in $markers) {
        if ($text.IndexOf($marker, [StringComparison]::Ordinal) -lt 0) {
            throw ('official install.ps1 is missing expected content: ' + $marker)
        }
    }
    $hash = (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash
    if ($hash -ne $script:SpicetifyInstallSha256) {
        Write-Log ('official install.ps1 changed from the recorded version (SHA256 ' + $hash + ') — using latest') 'warn'
    }
    $promptCount = ([regex]::Matches($text, '\$Host\.UI\.PromptForChoice')).Count
    if ($promptCount -ne 3) {
        throw ('official install.ps1 has ' + $promptCount + ' prompts (expected 3) — stopping for safety')
    }
    # Answer the official script's prompts without a person watching the screen:
    #   admin abort -> 1 (continue), already installed -> 1 (continue), Marketplace -> 1 (skip)
    # Marketplace is skipped because the official script runs `Invoke-WebRequest | Invoke-Expression` inside
    $adapted = $text
    $adapted = [regex]::Replace($adapted, '(?m)^\s*\$Host\.UI\.RawUI\.Flushinputbuffer\(\)\s*\r?\n', '')
    $adapted = [regex]::Replace($adapted, '(?m)^\s*Pause\s*\r?\n', '')
    $adapted = [regex]::Replace($adapted, '(?m)^(\s*\$choice\s*=\s*)\$Host\.UI\.PromptForChoice\([^\r\n]*Do you want to abort the installation process\?[^\r\n]*\)\s*$', '${1}1')
    $adapted = [regex]::Replace($adapted, '(?m)^(\s*\$choice\s*=\s*)\$Host\.UI\.PromptForChoice\([^\r\n]*Spicetify is already installed\.[^\r\n]*\)\s*$', '${1}1')
    $adapted = [regex]::Replace($adapted, '(?m)^(\s*\$choice\s*=\s*)\$Host\.UI\.PromptForChoice\([^\r\n]*Spicetify Marketplace\?[^\r\n]*\)\s*$', '${1}1')
    if ($adapted -match '\$Host\.UI\.PromptForChoice') {
        throw 'Failed to make official install.ps1 non-interactive'
    }
    $tokens = $null
    $errors = $null
    [System.Management.Automation.Language.Parser]::ParseInput($adapted, [ref]$tokens, [ref]$errors) | Out-Null
    if ($errors.Count -gt 0) {
        throw ('Adapted official install.ps1 failed to parse: ' + $errors[0].Message)
    }
    $target = Join-Path $script:CacheDir 'spicetify-install-winFy.ps1'
    [IO.File]::WriteAllText($target, $adapted, (New-Object System.Text.UTF8Encoding($true)))
    Write-Log ('Prepared official install.ps1 (non-interactive) -> ' + $target) 'ok'
    return $target
}

function Install-SpicetifyOfficial {
    try {
        if (Test-IsAdmin) {
            Write-Log 'official install.ps1 recommends running as a normal user — using fallback' 'warn'
            return $null
        }
        Write-Log 'Installing Spicetify with official install.ps1...' 'step'
        Write-Log 'Answering prompts automatically: continue install, skip Marketplace (avoids iex)' 'warn'
        $installer = Get-SpicetifyOfficialInstaller
        $code = Invoke-Native -FilePath 'powershell.exe' -Arguments @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $installer) -Label 'official install.ps1'
        if ($code -ne 0) {
            Write-Log ('official install.ps1 returned ' + $code) 'warn'
            return $null
        }
        $exe = Get-SpicetifyExe
        if ($exe) { return $exe }
        Write-Log 'official install.ps1 finished but spicetify.exe was not found' 'warn'
    } catch {
        Write-Log ('official install.ps1 failed: ' + $_.Exception.Message) 'warn'
    }
    return $null
}

function Install-SpicetifyIfNeeded {
    $exe = Get-SpicetifyExe
    if ($exe) {
        Write-Log ('Found Spicetify: ' + $exe) 'ok'
        return $exe
    }
    Write-Log 'Spicetify not found — starting installation' 'step'
    $exe = Install-SpicetifyOfficial
    if (-not $exe) {
        Write-Log 'official install.ps1 failed — trying winget' 'warn'
        $winget = Get-Command winget.exe -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($winget) {
            $code = Invoke-Native -FilePath $winget.Source -Arguments @('install', '--id', 'Spicetify.Spicetify', '-e', '--silent', '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity', '--source', 'winget') -Label 'winget install Spicetify.Spicetify'
            if ($code -ne 0) { Write-Log ('winget returned ' + $code) 'warn' }
        } else {
            Write-Log 'winget not found' 'warn'
        }
        $exe = Get-SpicetifyExe
    }
    if (-not $exe) { $exe = Install-SpicetifyFromRelease }
    if (-not $exe) { throw 'Spicetify installation failed — try: winget install Spicetify.Spicetify' }
    Write-Log ('Spicetify installed: ' + $exe) 'ok'
    return $exe
}

function Install-SpotifyDesktop {
    if (Test-Path -LiteralPath $script:DesktopExe) {
        Write-Log ('Found Spotify Desktop: ' + $script:DesktopExe) 'ok'
        return
    }
    Write-Log 'Spotify Desktop not found — starting installation' 'step'
    $winget = Get-Command winget.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($winget) {
        $code = Invoke-Native -FilePath $winget.Source -Arguments @('install', '--id', 'Spotify.Spotify', '-e', '--silent', '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity', '--source', 'winget') -Label 'winget install Spotify.Spotify'
        if ($code -ne 0) { Write-Log ('winget returned ' + $code + ' — trying fallback') 'warn' }
    } else {
        Write-Log 'winget not found — downloading the installer from Spotify directly' 'warn'
    }
    if (-not (Test-Path -LiteralPath $script:DesktopExe)) {
        $setup = Join-Path $env:TEMP 'WinFy-SpotifySetup.exe'
        Write-Log 'Downloading the official Spotify installer...' 'step'
        Invoke-Download -Uri 'https://download.scdn.co/SpotifySetup.exe' -OutFile $setup
        Write-Log 'Launching the Spotify installer (an installer window may appear)' 'step'
        try { Start-Process -FilePath $setup -ArgumentList '/silent' | Out-Null } catch { }
        for ($i = 0; $i -lt 120; $i++) {
            if (Test-Path -LiteralPath $script:DesktopExe) { break }
            Start-Sleep -Seconds 2
        }
    }
    if (-not (Test-Path -LiteralPath $script:DesktopExe)) {
        throw 'Spotify Desktop installation failed — install it manually from https://www.spotify.com/download/windows/ and run the app again'
    }
    Write-Log 'Spotify Desktop installed' 'ok'
}

function Initialize-SpotifyData {
    if (Test-Path -LiteralPath $script:DesktopPrefs) { return }
    if (-not (Test-Path -LiteralPath $script:DesktopExe)) { return }
    Write-Log 'Opening Spotify to create its initial data files (no sign-in needed)' 'warn'
    try { Start-Process -FilePath $script:DesktopExe | Out-Null } catch { }
    for ($i = 0; $i -lt 5; $i++) {
        if (Test-Path -LiteralPath $script:DesktopPrefs) {
            Write-Log 'Spotify created its data files' 'ok'
            return
        }
        Start-Sleep -Seconds 3
    }
    Write-Log 'prefs file not found yet — continuing with Spicetify setup' 'warn'
}

function Set-DesktopTarget {
    if (-not (Test-Path -LiteralPath $script:DesktopExe)) { return }
    if (-not (Test-Path -LiteralPath $script:SpicetifyConfig)) {
        Write-Log 'No Spicetify config yet — letting Spicetify create a new one' 'warn'
        return
    }
    $current = Get-IniValue -Path $script:SpicetifyConfig -Section 'Setting' -Key 'spotify_path'
    if ($current -like '*WindowsApps*') {
        Write-Log 'Config points to Spotify Store — switching target to Spotify Desktop' 'warn'
        $backupDir = Join-Path $env:APPDATA 'spicetify\Backup'
        if (Test-Path -LiteralPath $backupDir) {
            $old = Join-Path $env:APPDATA ('spicetify\Backup.store-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
            try {
                Move-Item -LiteralPath $backupDir -Destination $old -Force
                Write-Log ('Moved old backup -> ' + $old) 'warn'
            } catch {
                Write-Log ('Could not move backup: ' + $_.Exception.Message) 'warn'
            }
        }
    }
    Set-IniValue -Path $script:SpicetifyConfig -Section 'Setting' -Key 'spotify_path' -Value $script:DesktopDir
    Set-IniValue -Path $script:SpicetifyConfig -Section 'Setting' -Key 'prefs_path' -Value $script:DesktopPrefs
    $checkUpdate = Get-IniValue -Path $script:SpicetifyConfig -Section 'Setting' -Key 'check_spicetify_update'
    if ($checkUpdate -ne '0') {
        Set-IniValue -Path $script:SpicetifyConfig -Section 'Setting' -Key 'check_spicetify_update' -Value '0'
        Write-Log 'Temporarily disabled the Spicetify update check (prevents GitHub rate limits from breaking apply)' 'warn'
    }
    Write-Log ('Spicetify target: ' + $script:DesktopDir) 'ok'
}

function Install-Marketplace {
    $src = Join-Path $script:Root 'assets\marketplace'
    if (-not (Test-Path -LiteralPath (Join-Path $src 'manifest.json'))) { return }
    $dest = Join-Path $env:APPDATA 'spicetify\CustomApps\marketplace'
    if (Test-Path -LiteralPath (Join-Path $dest 'manifest.json')) { return }
    $parent = Split-Path -Parent $dest
    if (-not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    Copy-Item -LiteralPath $src -Destination $parent -Recurse -Force
    Write-Log 'Spicetify Marketplace files installed' 'ok'
}

function Enable-Marketplace {
    param([string]$Spicetify)
    Install-Marketplace
    $manifest = Join-Path $env:APPDATA 'spicetify\CustomApps\marketplace\manifest.json'
    if (-not (Test-Path -LiteralPath $manifest)) {
        Write-Log 'Spicetify Marketplace is not installed — skipped' 'warn'
        return
    }
    $code = Invoke-Native -FilePath $Spicetify -Arguments @('config', 'custom_apps', 'marketplace') -Label 'spicetify config custom_apps marketplace'
    if ($code -ne 0) {
        Write-Log 'Could not enable Spicetify Marketplace (config command failed)' 'warn'
    } else {
        Write-Log 'Spicetify Marketplace enabled' 'ok'
    }
    # Marketplace refuses to install themes unless current_theme is the sentinel value.
    # Only fill it when the user has no theme set, so a chosen theme is never overwritten.
    $currentTheme = Get-IniValue -Path $script:SpicetifyConfig -Section 'Setting' -Key 'current_theme'
    if ([string]::IsNullOrWhiteSpace($currentTheme)) {
        $currentTheme = Get-IniValue -Path $script:SpicetifyConfig -Section 'AdditionalOptions' -Key 'current_theme'
    }
    if ([string]::IsNullOrWhiteSpace($currentTheme)) {
        $themeCode = Invoke-Native -FilePath $Spicetify -Arguments @('config', 'current_theme', 'marketplace') -Label 'spicetify config current_theme marketplace'
        if ($themeCode -ne 0) {
            Write-Log 'Could not set current_theme=marketplace for Marketplace themes (config command failed)' 'warn'
        } else {
            Write-Log 'Marketplace theme mode enabled (current_theme=marketplace)' 'ok'
        }
    }
}

function Get-Status {
    $spicetify = Get-SpicetifyExe
    $spicetifyVersion = ''
    if ($spicetify) {
        try { $spicetifyVersion = ((& $spicetify --version 2>$null) -join ' ').Trim() } catch { }
    }
    $storePkg = Get-StorePackage
    $storeVersion = ''
    if ($storePkg) { $storeVersion = $storePkg.Version.ToString() }
    $extensions = Get-IniValue -Path $script:SpicetifyConfig -Section 'AdditionalOptions' -Key 'extensions'
    $noAdsConfigured = $false
    if ($extensions) {
        $noAdsConfigured = @($extensions -split '\|' | ForEach-Object { $_.Trim().ToLowerInvariant() }) -contains $script:AdblockName.ToLowerInvariant()
    }
    $backupFile = Join-Path $env:APPDATA 'spicetify\Backup\xpui.spa'
    $liveFile = Join-Path $script:DesktopDir 'Apps\xpui.spa'
    $liveDir = Join-Path $script:DesktopDir 'Apps\xpui'
    $patched = $false
    if (Test-Path -LiteralPath $backupFile) {
        if (Test-Path -LiteralPath $liveFile) {
            try {
                $backupHash = (Get-FileHash -LiteralPath $backupFile -Algorithm SHA256).Hash
                $liveHash = (Get-FileHash -LiteralPath $liveFile -Algorithm SHA256).Hash
                $patched = ($backupHash -ne $liveHash)
            } catch { }
        } elseif (Test-Path -LiteralPath (Join-Path $liveDir 'index.html')) {
            # Spicetify 2.x unpacks xpui.spa into Apps\xpui while patching
            $patched = $true
        }
    }
    $spotifyVersion = ''
    if (Test-Path -LiteralPath $script:DesktopExe) {
        $spotifyVersion = (Get-Item -LiteralPath $script:DesktopExe).VersionInfo.ProductVersion
    }
    $spicetifyPath = ''
    if ($spicetify) { $spicetifyPath = $spicetify }
    $noAdsFile = Test-Path -LiteralPath (Join-Path $script:SpicetifyExtensions $script:AdblockName)
    $marketplaceInjected = $false
    foreach ($bundle in @('xpui-modules.js', 'xpui-snapshot.js')) {
        $bundlePath = Join-Path $liveDir $bundle
        if (-not (Test-Path -LiteralPath $bundlePath)) { continue }
        try {
            if ([System.IO.File]::ReadAllText($bundlePath).Contains('spicetifyApp0=')) {
                $marketplaceInjected = $true
                break
            }
        } catch { }
    }
    [pscustomobject]@{
        ok = $true
        timestamp = (Get-Date).ToString('o')
        admin = (Test-IsAdmin)
        psVersion = $PSVersionTable.PSVersion.ToString()
        spotifyDesktop = (Test-Path -LiteralPath $script:DesktopExe)
        spotifyPrefs = (Test-Path -LiteralPath $script:DesktopPrefs)
        spotifyVersion = $spotifyVersion
        spotifyStore = [bool]$storePkg
        storeVersion = $storeVersion
        spicetify = [bool]$spicetify
        spicetifyPath = $spicetifyPath
        spicetifyVersion = $spicetifyVersion
        marketplace = (Test-Path -LiteralPath (Join-Path $env:APPDATA 'spicetify\CustomApps\marketplace\manifest.json'))
        marketplaceInjected = $marketplaceInjected
        noAdsFile = $noAdsFile
        noAdsConfigured = $noAdsConfigured
        backup = (Test-Path -LiteralPath $backupFile)
        patched = $patched
        configPath = $script:SpicetifyConfig
        desktopExe = $script:DesktopExe
    }
}

function Install-NoAdsExtension {
    param([string]$Spicetify, [switch]$DeferApply)
    Write-Log 'Installing No-Ads extension (adblock.js)...' 'step'
    if (-not (Test-Path -LiteralPath $script:SpicetifyExtensions)) {
        New-Item -ItemType Directory -Path $script:SpicetifyExtensions -Force | Out-Null
    }
    $dest = Join-Path $script:SpicetifyExtensions $script:AdblockName
    $downloaded = $false
    try {
        Invoke-Download -Uri $script:AdblockUrl -OutFile $dest
        $downloaded = $true
    } catch {
        Write-Log ('Download from pinned URL failed: ' + $_.Exception.Message) 'warn'
    }
    if (-not $downloaded) {
        Invoke-Download -Uri $script:AdblockUrlFallback -OutFile $dest
    }
    $hash = (Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash
    if ($hash -eq $script:AdblockSha256) {
        Write-Log 'adblock.js SHA256 verified' 'ok'
    } else {
        Write-Log ('SHA256 does not match the recorded value (' + $hash + ') — file may have been updated upstream') 'warn'
    }
    Set-ExtensionList -Name $script:AdblockName -Add
    if ($DeferApply) {
        Write-Log 'No-Ads is configured (apply runs after extensions are installed)' 'ok'
        return
    }
    $code = Invoke-Native -FilePath $Spicetify -Arguments @('apply', '-n') -Label 'spicetify apply'
    if ($code -ne 0) { throw ('spicetify apply failed (exit ' + $code + ')') }
    Write-Log 'No-Ads is ready' 'ok'
}

function Write-Banner {
    Write-Log 'WinFy 1.0 — Spotify + Spicetify setup' 'step'
    Write-Log ('PowerShell ' + $PSVersionTable.PSVersion.ToString())
    if (Test-IsAdmin) {
        Write-Log 'Running as Administrator — Spicetify recommends a normal user (file permission issues possible)' 'warn'
    }
}

function Invoke-Setup {
    Write-Log '=== Auto setup (runs when WinFy opens) ===' 'step'
    if (-not (Test-Path -LiteralPath $script:DesktopExe)) { throw 'NEED_DESKTOP' }
    Initialize-SpotifyData
    Stop-SpotifyApp

    $spicetify = Install-SpicetifyIfNeeded
    Set-DesktopTarget
    Enable-Marketplace -Spicetify $spicetify

    $code = Invoke-SpicetifyPatch -Spicetify $spicetify
    if ($code -ne 0) {
        throw ('Spicetify cannot work with this Spotify version (exit ' + $code + ') — wait for a Spicetify update')
    }

    if ($NoAds) { Install-NoAdsExtension -Spicetify $spicetify -DeferApply }
    Install-SetupShortcut
    Install-SpotifyShortcut
    Install-GuardStartup
    $extCode = Invoke-Native -FilePath $spicetify -Arguments @('apply', '-n') -Label 'spicetify apply (extensions)'
    if ($extCode -ne 0) {
        Write-Log ('Extension apply failed (exit ' + $extCode + ') — extensions may not load until the next apply') 'warn'
    }

    Start-SpotifyApp
    Write-Log 'Auto setup complete' 'ok'
}

function Invoke-Install {
    Write-Log '=== Install / Repair all ===' 'step'
    $storePkg = Get-StorePackage
    if ($storePkg) {
        Write-Log ('Found Spotify Microsoft Store v' + $storePkg.Version + ' — not officially supported by Spicetify') 'warn'
        if ($RemoveStore) {
            Stop-SpotifyApp
            Write-Log 'Removing Spotify (Microsoft Store)...' 'step'
            try {
                Get-AppxPackage -Name 'SpotifyAB.SpotifyMusic' | Remove-AppxPackage -ErrorAction Stop
                Write-Log 'Spotify Store removed' 'ok'
            } catch {
                Write-Log ('Removal failed (continuing): ' + $_.Exception.Message) 'warn'
            }
        } else {
            Write-Log 'Installing Spotify Desktop alongside the Store version — remove the Store version later to avoid launching the wrong app' 'warn'
        }
    }

    if ($storePkg -and -not (Test-Path -LiteralPath $script:DesktopExe) -and -not $RemoveStore) {
        throw 'STORE_CONFLICT'
    }

    Install-SpotifyDesktop
    Initialize-SpotifyData
    Stop-SpotifyApp

    $spicetify = Install-SpicetifyIfNeeded
    Set-DesktopTarget
    Enable-Marketplace -Spicetify $spicetify

    $code = Invoke-SpicetifyPatch -Spicetify $spicetify
    if ($code -ne 0) {
        throw ('Spicetify cannot work with this Spotify version (exit ' + $code + ') — wait for a Spicetify update')
    }

    if ($NoAds) {
        Install-NoAdsExtension -Spicetify $spicetify -DeferApply
    } else {
        Write-Log 'Skipped No-Ads (not selected)' 'warn'
    }
    Install-SetupShortcut
    Install-SpotifyShortcut
    Install-GuardStartup
    $extCode = Invoke-Native -FilePath $spicetify -Arguments @('apply', '-n') -Label 'spicetify apply (extensions)'
    if ($extCode -ne 0) { Write-Log ('Extension apply failed (exit ' + $extCode + ')') 'warn' }

    Start-SpotifyApp
    Write-Log 'Installation complete' 'ok'
}

function Invoke-Repair {
    Write-Log '=== Repair after Spotify update ===' 'step'
    if (-not (Test-Path -LiteralPath $script:DesktopExe)) { throw 'NEED_DESKTOP' }
    Stop-SpotifyApp
    $spicetify = Install-SpicetifyIfNeeded
    Set-DesktopTarget
    Enable-Marketplace -Spicetify $spicetify
    $code = Invoke-SpicetifyPatch -Spicetify $spicetify
    if ($code -ne 0) {
        throw ('Repair failed (exit ' + $code + ') — Spicetify may not support this Spotify version yet')
    }
    if ($NoAds) { Install-NoAdsExtension -Spicetify $spicetify -DeferApply }
    Install-SetupShortcut
    Install-SpotifyShortcut
    Install-GuardStartup
    $extCode = Invoke-Native -FilePath $spicetify -Arguments @('apply', '-n') -Label 'spicetify apply (extensions)'
    if ($extCode -ne 0) { Write-Log ('Extension apply failed (exit ' + $extCode + ')') 'warn' }
    Start-SpotifyApp
    Write-Log 'Repair complete' 'ok'
}

function Invoke-Uninstall {
    Write-Log '=== Revert changes (restore normal Spotify) ===' 'step'
    Stop-BrandHelper
    Remove-BrandStartup
    Remove-GuardStartup
    Restore-SpotifyShortcutBranding
    Stop-SpotifyApp
    $spicetify = Get-SpicetifyExe
    if ($spicetify) {
        $code = Invoke-Native -FilePath $spicetify -Arguments @('restore') -Label 'spicetify restore'
        if ($code -ne 0) { Write-Log 'restore failed (no backup may exist)' 'warn' }
    } else {
        Write-Log 'Spicetify not found' 'warn'
    }
    $ext = Join-Path $script:SpicetifyExtensions $script:AdblockName
    if (Test-Path -LiteralPath $ext) {
        Remove-Item -LiteralPath $ext -Force
        Write-Log 'adblock.js removed' 'ok'
    }
    $brand = Join-Path $script:SpicetifyExtensions $script:BrandExtension
    if (Test-Path -LiteralPath $brand) {
        Remove-Item -LiteralPath $brand -Force
        Write-Log 'WinFy branding extension removed' 'ok'
    }
    if (Test-Path -LiteralPath $script:SpicetifyConfig) {
        Set-ExtensionList -Name $script:AdblockName -Remove
        Set-ExtensionList -Name $script:BrandExtension -Remove
        Write-Log 'adblock.js and WinFy branding removed from config' 'ok'
    }
    Start-SpotifyApp
    Write-Log 'Spotify is back to normal (Spicetify is still installed)' 'ok'
}

function Invoke-Launch {
    Start-SpotifyApp
}

# ---------------------------------------------------------------- dispatch
try { Initialize-Log } catch { }
$exitCode = 0
try {
    switch ($Action) {
        'Status' {
            $status = Get-Status
            if ($Json) {
                Write-Output ($status | ConvertTo-Json -Compress)
            } else {
                $status | Format-List
            }
        }
        'Setup' {
            Write-Banner
            Invoke-Setup
            Write-Log '=== Done ===' 'ok'
        }
        'Install' {
            Write-Banner
            Invoke-Install
            Write-Log '=== Done ===' 'ok'
        }
        'Repair' {
            Write-Banner
            Invoke-Repair
            Write-Log '=== Done ===' 'ok'
        }
        'Uninstall' {
            Write-Banner
            Invoke-Uninstall
            Write-Log '=== Done ===' 'ok'
        }
        'Launch' {
            Invoke-Launch
        }
    }
} catch {
    $message = $_.Exception.Message
    if ($message -like 'STORE_CONFLICT*') {
        Write-Log 'The Spotify Desktop installer will not work while Spotify from the Microsoft Store is installed' 'error'
        Write-Log 'Fix: tick "Remove Microsoft Store Spotify" and click Install again' 'error'
        $exitCode = 12
    } elseif ($message -like 'NEED_DESKTOP*') {
        Write-Log 'Spotify Desktop is not installed yet — click "Install / Repair All" first' 'error'
        $exitCode = 11
    } else {
        Write-Log $message 'error'
        $exitCode = 1
    }
}

exit $exitCode