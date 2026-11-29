<#
.SYNOPSIS
  Watches the TV output while Big Picture is on it. If the TV disappears
  (powered off, input switched away, cable pulled), restores the monitor.

.DESCRIPTION
  Started automatically by Toggle-SteamTV.ps1 -ForceTv. Stops itself after
  it has restored the desktop, or if you switch back manually.
#>
param(
    [Parameter(Mandatory)][uint32]$TvId,
    [Parameter(Mandatory)][uint32]$PcId,
    [string]$ToggleScript,
    [int]$IntervalSec = 5,
    [int]$Strikes = 2,
    [switch]$NoLog
)

$ErrorActionPreference = 'SilentlyContinue'
if (-not $ToggleScript) { $ToggleScript = Join-Path $PSScriptRoot 'Toggle-SteamTV.ps1' }

Add-Type -Path (Join-Path $PSScriptRoot 'lib\DispInfo.cs')
Add-Type -Path (Join-Path $PSScriptRoot 'lib\DisplayConfig.cs')

$logPath = Join-Path $PSScriptRoot 'guard.log'

function Write-Log([string]$msg) {
    if ($NoLog) { return }
    $line = '{0:HH:mm:ss.fff} {1}' -f (Get-Date), $msg
    Add-Content -Path $logPath -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue
}

function Get-ActiveIds {
    $ids = @()
    foreach ($l in ([DispConfig]::ListTargets() -split "`r?`n")) {
        if ($l -match 'id=(\d+)') { $ids += [uint32]$matches[1] }
    }
    return $ids
}

Write-Log ("guard started tv={0} pc={1}" -f $TvId, $PcId)

$miss = 0
while ($true) {
    $active = Get-ActiveIds

    # Monitor-only means the user already went back: nothing to guard.
    # Both screens on is just the brief /extend window, so keep waiting.
    if (($active -contains $PcId) -and -not ($active -contains $TvId)) {
        Write-Log 'monitor-only topology, guard exits'
        break
    }

    if ($active -contains $TvId) {
        $miss = 0
    }
    else {
        $miss++
        Write-Log ("TV missing ({0}/{1})" -f $miss, $Strikes)
        if ($miss -ge $Strikes) {
            Write-Log 'TV lost, restoring monitor'
            # Start-Process is unusable here: building the child environment
            # trips over the NO_PROXY/no_proxy duplicate-key bug. Call the
            # child console directly instead.
            try {
                $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $ToggleScript -ForcePc 2>&1
                foreach ($line in @($out)) { Write-Log ("  {0}" -f $line) }
            }
            catch {
                Write-Log ("  restore failed: {0}" -f $_.Exception.Message)
            }
            break
        }
    }

    Start-Sleep -Seconds $IntervalSec
}
