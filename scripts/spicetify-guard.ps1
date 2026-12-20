#requires -version 5.1
# WinFy Spicetify Guard
# Spotify auto-updates on launch. When its version changes, the Spicetify
# patch is stale and Marketplace disappears. This guard runs hidden at
# sign-in, waits for the update to settle, then re-applies Spicetify.
# It also checks that Spotify actually opens and responds; if not, it
# restarts Spotify, repairs Spicetify if needed, checks once more, then exits.

param(
    [int]$DelaySeconds = 0
)

$ErrorActionPreference = 'Stop'

$script:Root = Split-Path -Parent $PSScriptRoot
if (-not $script:Root) { $script:Root = $PSScriptRoot }
$script:LogDir = Join-Path $script:Root 'logs'
$script:LogPath = Join-Path $script:LogDir 'spicetify-guard.log'
$script:SpotifyDir = Join-Path $env:APPDATA 'Spotify'
$script:SpotifyExe = Join-Path $script:SpotifyDir 'Spotify.exe'
$script:SpicetifyExe = Join-Path $env:LOCALAPPDATA 'spicetify\spicetify.exe'
$script:Config = Join-Path $env:APPDATA 'spicetify\config-xpui.ini'
$script:MarketplaceManifest = Join-Path $env:APPDATA 'spicetify\CustomApps\marketplace\manifest.json'

function Write-GuardLog {
    param([string]$Message)
    try {
        if (-not (Test-Path -LiteralPath $script:LogDir)) {
            New-Item -ItemType Directory -Path $script:LogDir -Force | Out-Null
        }
        if ((Test-Path -LiteralPath $script:LogPath) -and ((Get-Item -LiteralPath $script:LogPath).Length -gt 1MB)) {
            Remove-Item -LiteralPath $script:LogPath -Force -ErrorAction SilentlyContinue
        }
        $line = '[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] ' + $Message
        Add-Content -LiteralPath $script:LogPath -Value $line -Encoding ASCII
    } catch { }
}

function Get-ConfigVersion {
    if (-not (Test-Path -LiteralPath $script:Config)) { return '' }
    foreach ($line in (Get-Content -LiteralPath $script:Config -Encoding UTF8 -ErrorAction SilentlyContinue)) {
        if ($line -match '^\s*version\s*=\s*(.+?)\s*$') { return $Matches[1].Trim() }
    }
    return ''
}

function Test-MarketplaceInjected {
    param([string]$XpuiDir)
    foreach ($name in @('xpui-modules.js', 'xpui-snapshot.js')) {
        $file = Join-Path $XpuiDir $name
        if (-not (Test-Path -LiteralPath $file)) { continue }
        try {
            if ([System.IO.File]::ReadAllText($file).Contains('spicetifyApp0=')) { return $true }
        } catch { }
    }
    return $false
}

function Invoke-Spicetify {
    param([string[]]$Arguments)
    if (-not (Test-Path -LiteralPath $script:LogDir)) {
        New-Item -ItemType Directory -Path $script:LogDir -Force | Out-Null
    }
    $stdout = Join-Path $script:LogDir ('spicetify-' + [Guid]::NewGuid().ToString('N') + '.out')
    $stderr = $stdout + '.err'
    try {
        $proc = Start-Process -FilePath $script:SpicetifyExe -ArgumentList $Arguments `
            -WindowStyle Hidden -PassThru `
            -RedirectStandardOutput $stdout -RedirectStandardError $stderr
        if (-not $proc.WaitForExit(180000)) {
            try { $proc.Kill() } catch { }
            return [pscustomobject]@{ ExitCode = -1; Output = 'timed out after 180 seconds' }
        }
        $proc.WaitForExit()
        $text = ''
        if (Test-Path -LiteralPath $stdout) {
            $text += (Get-Content -LiteralPath $stdout -Raw -ErrorAction SilentlyContinue)
        }
        if (Test-Path -LiteralPath $stderr) {
            $text += ' ' + (Get-Content -LiteralPath $stderr -Raw -ErrorAction SilentlyContinue)
        }
        $text = (($text -replace '\x1b\[[0-9;]*[A-Za-z]', '') -replace '\s+', ' ').Trim()
        return [pscustomobject]@{ ExitCode = [int]$proc.ExitCode; Output = $text }
    } finally {
        foreach ($file in @($stdout, $stderr)) {
            try {
                if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file -Force }
            } catch { }
        }
    }
}

function Stop-SpotifyAll {
    $procs = @(Get-Process -Name Spotify -ErrorAction SilentlyContinue)
    if ($procs.Count -eq 0) { return $true }
    $procs | Stop-Process -Force -ErrorAction SilentlyContinue
    for ($i = 0; $i -lt 40; $i++) {
        if (-not (Get-Process -Name Spotify -ErrorAction SilentlyContinue)) { return $true }
        Start-Sleep -Milliseconds 250
    }
    return $false
}

function Test-WindowResponsive {
    param([IntPtr]$Handle)
    if ($Handle -eq [IntPtr]::Zero) { return $false }
    try {
        if (-not ('WinFyHealthNative' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class WinFyHealthNative {
    [DllImport("user32.dll")]
    public static extern bool IsHungAppWindow(IntPtr hWnd);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam, uint flags, uint timeout, out IntPtr result);
}
'@
        }
        if ([WinFyHealthNative]::IsHungAppWindow($Handle)) { return $false }
        $result = [IntPtr]::Zero
        $ok = [WinFyHealthNative]::SendMessageTimeout($Handle, 0, [IntPtr]::Zero, [IntPtr]::Zero, 2, 2000, [ref]$result)
        return ($ok -ne [IntPtr]::Zero)
    } catch {
        return $false
    }
}

function Get-SpotifyWindowProcess {
    return Get-Process -Name Spotify -ErrorAction SilentlyContinue |
        Where-Object { $_.MainWindowHandle -ne 0 } |
        Select-Object -First 1
}

function Wait-SpotifyHealthy {
    param([int]$TimeoutSeconds = 45)
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        $proc = Get-SpotifyWindowProcess
        if ($proc -and (Test-WindowResponsive -Handle ([IntPtr]$proc.MainWindowHandle))) {
            return $true
        }
        Start-Sleep -Seconds 2
    }
    return $false
}

function Start-SpotifyForHealth {
    Start-Process -FilePath $script:SpotifyExe -ArgumentList @('--autostart', '--minimized') | Out-Null
}

function Invoke-SpotifyHealthCheck {
    Write-GuardLog 'Health check start'
    $running = @(Get-Process -Name Spotify -ErrorAction SilentlyContinue)

    if ($running.Count -eq 0) {
        Write-GuardLog 'Spotify is not running - starting it'
        Start-SpotifyForHealth
        if (Wait-SpotifyHealthy -TimeoutSeconds 60) {
            Write-GuardLog 'Health check: OK (started)'
            return $true
        }
        Write-GuardLog 'Spotify did not open a responsive window'
    } else {
        if (Wait-SpotifyHealthy -TimeoutSeconds 30) {
            Write-GuardLog 'Health check: OK'
            return $true
        }
        Write-GuardLog 'Spotify window is not responding - restarting'
        if (-not (Stop-SpotifyAll)) {
            Write-GuardLog 'Could not close Spotify during health check'
            return $false
        }
        Start-SpotifyForHealth
        if (Wait-SpotifyHealthy -TimeoutSeconds 60) {
            Write-GuardLog 'Health check: OK (restarted)'
            return $true
        }
        Write-GuardLog 'Spotify still unhealthy after restart - repairing Spicetify'
    }

    if (-not (Stop-SpotifyAll)) {
        Write-GuardLog 'Could not close Spotify for repair'
        return $false
    }
    $backup = Invoke-Spicetify @('backup')
    if ($backup.ExitCode -ne 0) {
        Write-GuardLog ('Health backup failed (exit ' + $backup.ExitCode + '): ' + $backup.Output + ' - continuing with apply')
    }
    $apply = Invoke-Spicetify @('apply', '-n')
    if ($apply.ExitCode -ne 0) {
        Write-GuardLog ('Health apply failed (exit ' + $apply.ExitCode + '): ' + $apply.Output)
    } else {
        Write-GuardLog 'Health re-apply complete'
    }
    Start-SpotifyForHealth
    if (Wait-SpotifyHealthy -TimeoutSeconds 60) {
        Write-GuardLog 'Health check: OK (repaired)'
        return $true
    }
    Write-GuardLog 'Health check: FAILED after restart and repair'
    return $false
}

try {
    if ($DelaySeconds -gt 0) { Start-Sleep -Seconds $DelaySeconds }
    Write-GuardLog 'Guard start'
    $mutex = $null
    try {
        $mutex = [System.Threading.Mutex]::new($false, 'Local\WinFySpicetifyGuard')
    } catch {
        Write-GuardLog ('Mutex error: ' + $_.Exception.Message)
    }
    if ($mutex) {
        if (-not $mutex.WaitOne(0)) {
            Write-GuardLog 'Another guard instance is running; exiting'
            exit 0
        }
    }
    Write-GuardLog 'Mutex acquired'

    if (-not (Test-Path -LiteralPath $script:SpotifyExe)) {
        Write-GuardLog 'Spotify Desktop not found; nothing to do'
        exit 0
    }
    if (-not (Test-Path -LiteralPath $script:SpicetifyExe)) {
        Write-GuardLog 'Spicetify CLI not found; nothing to do'
        exit 0
    }

    # Let Spotify's updater finish: wait until its app files stop changing.
    $xpuiDir = Join-Path $script:SpotifyDir 'Apps\xpui'
    $xpuiSpa = Join-Path $script:SpotifyDir 'Apps\xpui.spa'
    $deadline = (Get-Date).AddMinutes(5)
    $lastTicks = $null
    $stableAt = Get-Date
    while ((Get-Date) -lt $deadline) {
        $ticks = $null
        if (Test-Path -LiteralPath $xpuiSpa) {
            $ticks = (Get-Item -LiteralPath $xpuiSpa).LastWriteTimeUtc.Ticks
        } elseif (Test-Path -LiteralPath $xpuiDir) {
            $ticks = (Get-Item -LiteralPath $xpuiDir).LastWriteTimeUtc.Ticks
        }
        if ($ticks -ne $lastTicks) {
            $lastTicks = $ticks
            $stableAt = Get-Date
        } elseif (((Get-Date) - $stableAt).TotalSeconds -ge 15) {
            break
        }
        Start-Sleep -Seconds 5
    }

    $exeVersion = ''
    try { $exeVersion = ([string](Get-Item -LiteralPath $script:SpotifyExe).VersionInfo.FileVersion).Trim() } catch { }
    $configVersion = Get-ConfigVersion
    $versionOk = $false
    if ($exeVersion -and $configVersion) {
        $versionOk = $configVersion.StartsWith($exeVersion, [System.StringComparison]::OrdinalIgnoreCase)
    }

    $patchPresent = Test-Path -LiteralPath (Join-Path $xpuiDir 'index.html')
    $spaPresent = Test-Path -LiteralPath $xpuiSpa
    $marketplacePresent = Test-Path -LiteralPath $script:MarketplaceManifest
    $marketplaceInjected = $true
    if ($marketplacePresent) { $marketplaceInjected = Test-MarketplaceInjected -XpuiDir $xpuiDir }
    Write-GuardLog ('State: exe=' + $exeVersion + ' config=' + $configVersion + ' patch=' + $patchPresent + ' spa=' + $spaPresent + ' marketplace=' + $marketplacePresent + ' injected=' + $marketplaceInjected)

    if ($versionOk -and $patchPresent -and (-not $spaPresent) -and $marketplaceInjected) {
        Write-GuardLog ('Up to date (Spotify ' + $exeVersion + ')')
        Invoke-SpotifyHealthCheck | Out-Null
        exit 0
    }
    if ($versionOk -and $patchPresent -and (-not $spaPresent) -and (-not $marketplaceInjected)) {
        Write-GuardLog 'Marketplace route is missing from the Spotify bundle - re-applying'
    }

    $running = @(Get-Process -Name Spotify -ErrorAction SilentlyContinue)
    $visible = @($running | Where-Object {
        $_.MainWindowHandle -ne 0 -and (Test-WindowResponsive -Handle ([IntPtr]$_.MainWindowHandle))
    })
    if ($visible.Count -gt 0) {
        Write-GuardLog ('Update needs re-apply (' + $configVersion + ' -> ' + $exeVersion + ') but a responsive Spotify window is open; deferring to next sign-in')
        exit 0
    }

    $wasRunning = ($running.Count -gt 0)
    Write-GuardLog ('Re-applying Spicetify (' + $configVersion + ' -> ' + $exeVersion + '), Spotify processes=' + $running.Count)

    if (-not (Stop-SpotifyAll)) {
        Write-GuardLog 'Could not close Spotify; giving up this round'
        exit 0
    }

    $backup = Invoke-Spicetify @('backup')
    if ($backup.ExitCode -ne 0) {
        Write-GuardLog ('spicetify backup failed (exit ' + $backup.ExitCode + '): ' + $backup.Output + ' - continuing with apply')
    } else {
        Write-GuardLog ('spicetify backup exit=' + $backup.ExitCode)
    }

    if ($marketplacePresent) {
        $cfg = Invoke-Spicetify @('config', 'custom_apps', 'marketplace')
        if ($cfg.ExitCode -ne 0) {
            Write-GuardLog ('spicetify config custom_apps failed (exit ' + $cfg.ExitCode + '): ' + $cfg.Output)
        } else {
            Write-GuardLog 'spicetify config custom_apps=marketplace'
        }
    }

    $apply = Invoke-Spicetify @('apply', '-n')
    if ($apply.ExitCode -ne 0) {
        Write-GuardLog ('spicetify apply failed (exit ' + $apply.ExitCode + '): ' + $apply.Output)
    } else {
        $newVersion = Get-ConfigVersion
        $routeOk = Test-Path -LiteralPath (Join-Path $xpuiDir 'spicetify-routes-marketplace.js')
        $injectedOk = Test-MarketplaceInjected -XpuiDir $xpuiDir
        Write-GuardLog ('Re-apply complete: config=' + $newVersion + ' marketplaceRoute=' + $routeOk + ' injected=' + $injectedOk)
    }

    if ($wasRunning) {
        Start-Process -FilePath $script:SpotifyExe -ArgumentList @('--autostart', '--minimized') | Out-Null
        Write-GuardLog 'Spotify relaunched minimized'
    }
    Invoke-SpotifyHealthCheck | Out-Null
    exit 0
} catch {
    Write-GuardLog ('Guard error: ' + $_.Exception.Message)
    exit 0
}
