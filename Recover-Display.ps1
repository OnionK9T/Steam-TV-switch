<#
.SYNOPSIS
  Boot-time self-heal. If Windows came up with only the TV as an active
  output and the TV is gone, restore the monitor.

.DESCRIPTION
  Register once with:
      Register-Recover.ps1
  Runs hidden at logon, waits for the desktop, then checks the topology.
  Safe to run any time: it does nothing when the monitor is already active.
#>
param(
    [int]$DelaySeconds = 5,
    [switch]$NoWait
)

$ErrorActionPreference = 'SilentlyContinue'
Add-Type -Path (Join-Path $PSScriptRoot 'lib\DispInfo.cs')
Add-Type -Path (Join-Path $PSScriptRoot 'lib\DisplayConfig.cs')

$settingsPath = Join-Path $PSScriptRoot 'settings.psd1'
if (-not (Test-Path $settingsPath)) { exit 0 }
$cfg = Import-PowerShellDataFile -Path $settingsPath
$tvId = [uint32]$cfg.TvTargetId
$pcId = [uint32]$cfg.PcTargetId

if (-not $NoWait) { Start-Sleep -Seconds $DelaySeconds }

function Get-ActiveIds {
    $ids = @()
    foreach ($l in ([DispConfig]::ListTargets() -split "`r?`n")) {
        if ($l -match 'id=(\d+)') { $ids += [uint32]$matches[1] }
    }
    return $ids
}

$active = Get-ActiveIds

# Monitor already fine: leave everything alone.
if ($active -contains $pcId) { exit 0 }

$logPath = Join-Path $PSScriptRoot 'recover.log'
Add-Content -Path $logPath -Value ('{0:yyyy-MM-dd HH:mm:ss} stale topology: only tv active, restoring' -f (Get-Date)) -Encoding UTF8

& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'Toggle-SteamTV.ps1') -ForcePc
