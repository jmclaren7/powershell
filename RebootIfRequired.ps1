#Requires -RunAsAdministrator

<#
.SYNOPSIS
	Schedules a restart when uptime exceeds specified days or an update reboot is pending.
.DESCRIPTION
	Checks Windows uptime and the Windows Update and Component Based Servicing
	pending-reboot registry keys. If a restart is required, shutdown.exe displays
	the built-in Windows warning and schedules a restart in 600 seconds.
	Windows forces applications to close when the timeout is greater than zero.
.EXAMPLE
	.\RebootIfRequired.ps1
.EXAMPLE
	.\RebootIfRequired.ps1 -WhatIf
	Evaluates the checks without scheduling a restart.
.NOTES
	Run from an elevated PowerShell session. Use shutdown.exe /a to cancel
	a scheduled restart before the timeout expires. Unsaved work may be lost.
#>

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param()

$ErrorActionPreference = 'Stop'

$operatingSystem = Get-CimInstance -ClassName Win32_OperatingSystem
$uptime = (Get-Date) - $operatingSystem.LastBootUpTime
$reasons = @()

if ($uptime -gt [TimeSpan]::FromDays(6)) {
	$reasons += 'Uptime exceeds 6 days'
}

$pendingRebootKeys = @{
	'Windows Update reboot pending' = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'
	'CBS reboot pending' = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending'
	'CBS reboot in progress' = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootInProgress'
}

foreach ($reason in $pendingRebootKeys.Keys) {
	if (Test-Path -LiteralPath $pendingRebootKeys[$reason] -ErrorAction Stop) {
		$reasons += $reason
	}
}

if ($reasons.Count -eq 0) {
	Write-Output ('No reboot required. Uptime: {0:N2} days.' -f $uptime.TotalDays)
	return
}

$reasonSummary = $reasons -join '; '
Write-Output "Reboot required: $reasonSummary."

if ($PSCmdlet.ShouldProcess($env:COMPUTERNAME, 'Schedule a restart in 10 minutes with a Windows warning')) {
	& "$env:SystemRoot\System32\shutdown.exe" /r /t 600 /d p:0:0 /c "This computer will restart in 10 minutes. Save your work now. Reason: $reasonSummary."
	if ($LASTEXITCODE -ne 0) {
		throw "shutdown.exe failed with exit code $LASTEXITCODE. The restart was not scheduled."
	}

	Write-Output 'Restart scheduled in 10 minutes. To cancel before it starts, run shutdown.exe /a.'
}
