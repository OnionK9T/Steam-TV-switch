<#
.SYNOPSIS
  Move Steam Big Picture onto a TV (or back to the desktop monitor), leaving
  exactly one display active.

.DESCRIPTION
  Steam Big Picture always opens on the *primary* display and offers no
  per-monitor choice. The only reliable way to get it onto a TV is to make the
  TV the only active output for the moment, launch it, and later switch back.

  This script does that in three steps:
    1. DisplaySwitch /extend  - bring both outputs up so the target has a valid
                                mode path (SetDisplayConfig returns 87 without it)
    2. SetDisplayConfig       - keep only the chosen target (the other output is
                                actually powered down, not merely moved)
    3. switch default audio + launch steam://open/bigpicture

.PARAMETER ForceTv
  Always go to the TV, regardless of the current state.

.PARAMETER ForcePc
  Always go back to the monitor, regardless of the current state.

.PARAMETER TvTargetId
  DisplayConfig target id (the "id=" column from Get-DisplayInfo.ps1) of the TV.
  When omitted, the script auto-detects the single target whose output
  technology matches -TvTech.

.PARAMETER PcTargetId
  Same, for the desktop monitor.

.PARAMETER TvTech
  Output technology used for TV auto-detection. 5 = HDMI (default).

.PARAMETER PcTech
  Output technology used for monitor auto-detection. 10 = DisplayPort (default).

.PARAMETER TvAudio
  Substring of the TV's audio endpoint name, e.g. "TV HDMI Output".
  Leave empty to skip audio switching.

.PARAMETER PcAudio
  Substring of the desktop speaker endpoint name. Leave empty to skip.

.PARAMETER WaitSeconds
  Settle time after the display change before launching Big Picture.

.PARAMETER NoAudio
  Never touch audio at all.

.EXAMPLE
  .\Toggle-SteamTV.ps1 -ForceTv -TvAudio "TV HDMI Output" -PcAudio "Speakers"

.EXAMPLE
  .\Toggle-SteamTV.ps1 -ForcePc
#>
[CmdletBinding()]
param(
    [switch]$ForceTv,
    [switch]$ForcePc,
    [uint32]$TvTargetId = 0,
    [uint32]$PcTargetId = 0,
    [int]$TvTech = 5,
    [int]$PcTech = 10,
    [string]$TvAudio = '',
    [string]$PcAudio = '',
    [int]$WaitSeconds = 3,
    [switch]$NoAudio,
    [switch]$NoGuard,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'

# A switch takes several seconds; a second press while one is running would
# interleave two /extend + SetDisplayConfig sequences and leave both screens on.
# Grab the lock before Add-Type (C# compilation costs 2-4s) so a rapid second
# press is rejected even while the first process is still warming up.
$script:switchMutex = New-Object System.Threading.Mutex($false, 'Global\SteamTVSwitch')
$gotLock = $false
try { $gotLock = $script:switchMutex.WaitOne(0) }
catch [System.Threading.AbandonedMutexException] { $gotLock = $true }
if (-not $gotLock) {
    Write-Host 'Another switch is already running; this press was ignored.' -ForegroundColor Yellow
    exit 0
}

Add-Type -Path (Join-Path $PSScriptRoot 'lib\DispInfo.cs')
Add-Type -Path (Join-Path $PSScriptRoot 'lib\DisplayConfig.cs')

# settings.psd1 is written by Setup.ps1. Command-line values win over it.
$settingsPath = Join-Path $PSScriptRoot 'settings.psd1'
$cfg = @{}
if (Test-Path $settingsPath) {
    try { $cfg = Import-PowerShellDataFile -Path $settingsPath }
    catch { Write-Host ("settings.psd1 unreadable: {0}" -f $_.Exception.Message) -ForegroundColor DarkYellow }
}
if ($TvTargetId -eq 0 -and $cfg.ContainsKey('TvTargetId')) { $TvTargetId = [uint32]$cfg.TvTargetId }
if ($PcTargetId -eq 0 -and $cfg.ContainsKey('PcTargetId')) { $PcTargetId = [uint32]$cfg.PcTargetId }
if (-not $TvAudio -and $cfg.ContainsKey('TvAudio')) { $TvAudio = [string]$cfg.TvAudio }
if (-not $PcAudio -and $cfg.ContainsKey('PcAudio')) { $PcAudio = [string]$cfg.PcAudio }

function Get-AllTargets {
    $out = @()
    foreach ($line in ([DispConfig]::ListAllTargets() -split "`r?`n")) {
        if ($line -match '^\d+\|(.*)\|tech=(\d+)\|id=(\d+)\|(active|inactive)$') {
            $out += [pscustomobject]@{
                Name = $matches[1]
                Tech = [int]$matches[2]
                Id   = [uint32]$matches[3]
                State = $matches[4]
            }
        }
    }
    return $out
}

function Get-ActiveIds {
    $ids = @()
    foreach ($line in ([DispConfig]::ListTargets() -split "`r?`n")) {
        if ($line -match 'id=(\d+)') { $ids += [uint32]$matches[1] }
    }
    return $ids
}

# DisplaySwitch.exe returns immediately; the actual topology change lands later.
# Waiting a fixed number of seconds races with it, and the /extend can even
# arrive AFTER SetDisplayConfig, re-lighting the screen we just turned off.
function Wait-TargetActive([uint32]$id, [int]$seconds = 10) {
    $deadline = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $deadline) {
        if ((Get-ActiveIds) -contains $id) { return $true }
        Start-Sleep -Milliseconds 250
    }
    return $false
}

# SetDisplayConfig can report success while the other output is still up for a
# moment, so verify and retry once instead of trusting the return code alone.
function Set-Only([uint32]$id) {
    $result = 'not attempted'
    for ($i = 1; $i -le 6; $i++) {
        $result = [DispConfig]::OnlyTargetById($id)
        Start-Sleep -Milliseconds 1200
        $a = Get-ActiveIds
        if ($a.Count -eq 1 -and $a[0] -eq $id) { return $result }
    }
    return $result
}

function Resolve-Target {
    param([uint32]$Explicit, [int]$Tech, [string]$Label, [string]$ParamName)
    if ($Explicit -ne 0) { return $Explicit }
    $all = Get-AllTargets
    if ($all.Count -eq 0) { throw 'No display targets reported by the driver.' }
    $cand = @($all | Where-Object { $_.Tech -eq $Tech })
    if ($cand.Count -eq 1) {
        Write-Host ("  auto: {0} -> {1} (id={2})" -f $Label, $cand[0].Name, $cand[0].Id) -ForegroundColor DarkGray
        return $cand[0].Id
    }
    if ($cand.Count -eq 0) {
        throw ("No {0} target with tech={1}. Run Get-DisplayInfo.ps1, then pass -{2} <id>." -f $Label, $Tech, $ParamName)
    }
    $list = ($cand | ForEach-Object { "{0} [id={1}]" -f $_.Name, $_.Id }) -join ', '
    throw ("Multiple {0} candidates (tech={1}): {2}. Pass -{3} <id>." -f $Label, $Tech, $list, $ParamName)
}

function Set-Audio([string]$name) {
    if (-not $name) { return }
    $script = Join-Path $PSScriptRoot 'AudioSwitch.ps1'
    if (-not (Test-Path $script)) {
        Write-Host '  AudioSwitch.ps1 not found, skipping audio.' -ForegroundColor DarkYellow
        return
    }
    & powershell -NoProfile -ExecutionPolicy Bypass -File $script -Set $name | Out-Host
}

$ds = Join-Path $env:SystemRoot 'System32\DisplaySwitch.exe'

$tvId = Resolve-Target -Explicit $TvTargetId -Tech $TvTech -Label 'TV' -ParamName 'TvTargetId'
$pcId = Resolve-Target -Explicit $PcTargetId -Tech $PcTech -Label 'monitor' -ParamName 'PcTargetId'
if ($tvId -eq $pcId) { throw 'TV and monitor resolved to the same target. Pass explicit ids.' }

$active = Get-ActiveIds
$onTv = ($active.Count -eq 1 -and $active[0] -eq $tvId)
if ($ForceTv) { $onTv = $false }
if ($ForcePc) { $onTv = $true }

$audioEnabled = -not $NoAudio

if ($DryRun) {
    Write-Host ("dry run: tv={0} pc={1} onTv={2} audio={3}" -f $tvId, $pcId, $onTv, $audioEnabled) -ForegroundColor Yellow
    exit 0
}

if (-not $onTv) {
    Write-Host '[1/3] leaving only the TV active ...' -ForegroundColor Cyan
    & $ds /extend
    Start-Sleep -Seconds 3
    if (-not (Wait-TargetActive $tvId)) {
        Write-Host 'TV did not come up (powered off, wrong input, or no cable). Aborted.' -ForegroundColor Yellow
        exit 1
    }
    $r = Set-Only $tvId
    Write-Host ('      ' + $r)
    if ($r -ne 'set=0') {
        Write-Host 'TV did not come up (powered off, wrong input, or no cable). Aborted.' -ForegroundColor Yellow
        exit 1
    }
    Start-Sleep -Seconds $WaitSeconds

    Write-Host '[2/3] switching audio to the TV ...' -ForegroundColor Cyan
    if ($audioEnabled) { Set-Audio $TvAudio } else { Write-Host '      skipped (-NoAudio)' -ForegroundColor DarkGray }

    Write-Host '[3/3] opening Steam Big Picture ...' -ForegroundColor Cyan
    Start-Process 'steam://open/bigpicture'

    if (-not $NoGuard) {
        # Start-Process builds a child environment dictionary and dies on the
        # NO_PROXY/no_proxy duplicate-key bug on some machines, so start the
        # watchdog through ProcessStartInfo instead.
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = 'powershell.exe'
        $psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "{0}" -TvId {1} -PcId {2}' -f (Join-Path $PSScriptRoot 'Guard-TV.ps1'), $tvId, $pcId
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.WorkingDirectory = $PSScriptRoot
        try {
            [void][System.Diagnostics.Process]::Start($psi)
            Write-Host '      watchdog armed: monitor comes back if the TV drops' -ForegroundColor DarkGray
        }
        catch {
            Write-Host ('      watchdog could not start: {0}' -f $_.Exception.Message) -ForegroundColor DarkYellow
        }
    }

    Write-Host 'Done. Run again (or -ForcePc) to go back.' -ForegroundColor Green
}
else {
    Write-Host '[1/3] restoring extend, then keeping only the monitor ...' -ForegroundColor Cyan
    & $ds /extend
    Start-Sleep -Seconds 3
    if (-not (Wait-TargetActive $pcId)) {
        Write-Host 'Monitor did not come back.' -ForegroundColor Yellow
        exit 1
    }
    Write-Host ('      ' + (Set-Only $pcId))
    Start-Sleep -Seconds $WaitSeconds

    Write-Host '[2/3] switching audio back ...' -ForegroundColor Cyan
    if ($audioEnabled) { Set-Audio $PcAudio } else { Write-Host '      skipped (-NoAudio)' -ForegroundColor DarkGray }

    Write-Host '[3/3] back on the desktop monitor.' -ForegroundColor Green
}
