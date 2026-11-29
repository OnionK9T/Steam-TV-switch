<#
.SYNOPSIS
  Installs the boot-time self-heal (Recover-Display.ps1) into your Startup
  folder. No admin rights needed.

.DESCRIPTION
  Run once. Afterwards, if Windows ever comes up with only the TV as an
  active output (because the TV was switched off while Big Picture was on
  it), the monitor is restored automatically about 20 seconds after logon.
#>
$ErrorActionPreference = 'Stop'

$target = Join-Path $PSScriptRoot 'Recover-Display.ps1'
if (-not (Test-Path $target)) { throw "Recover-Display.ps1 not found next to this script." }

$startup = [Environment]::GetFolderPath('Startup')
$cmdPath = Join-Path $startup 'SteamTV-Recover.cmd'
$content = "@echo off`r`npowershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$target`"`r`n"

Set-Content -Path $cmdPath -Value $content -Encoding ASCII
Write-Host ("Installed: {0}" -f $cmdPath) -ForegroundColor Green
Write-Host 'Remove that .cmd file to uninstall.'
