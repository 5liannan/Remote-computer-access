#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Undo the changes made by Enable-RdpHost.ps1.

.DESCRIPTION
    Turns Remote Desktop back off and removes the firewall rules this toolkit
    created. Power settings applied with -KeepAwake are NOT reverted, because
    restoring someone else's previous power policy is guesswork; use
    control.exe powercfg.cpl if you need them back.

.PARAMETER Port
    The RDP port that was opened. Must match what you used with Enable-RdpHost.ps1.

.EXAMPLE
    .\Disable-RdpHost.ps1

.EXAMPLE
    .\Disable-RdpHost.ps1 -Port 13389 -WhatIf
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [ValidateRange(1, 65535)]
    [int]$Port = 3389
)

$ErrorActionPreference = 'Stop'

function Write-Step {
    param([string]$Text)
    Write-Host ''
    Write-Host "=== $Text" -ForegroundColor Cyan
}

function Write-Ok {
    param([string]$Text)
    Write-Host "    [OK]   $Text" -ForegroundColor Green
}

function Write-Skip {
    param([string]$Text)
    Write-Host "    [SKIP] $Text" -ForegroundColor DarkGray
}

$tsKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server'

Write-Step '1/3  Disable Remote Desktop'
if ($PSCmdlet.ShouldProcess($tsKey, 'Set fDenyTSConnections = 1')) {
    New-ItemProperty -Path $tsKey -Name fDenyTSConnections -PropertyType DWord -Value 1 -Force | Out-Null
    Write-Ok 'fDenyTSConnections = 1 (Remote Desktop refused)'
}

Write-Step '2/3  Remove firewall rules'
foreach ($ruleName in @("RDP-In-TCP-$Port", 'ICMPv4-Echo-In')) {
    $rule = Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue
    if ($null -eq $rule) {
        Write-Skip "$ruleName does not exist"
        continue
    }
    if ($PSCmdlet.ShouldProcess('Windows Firewall', "Remove rule $ruleName")) {
        Remove-NetFirewallRule -DisplayName $ruleName
        Write-Ok "Removed $ruleName"
    }
}

Write-Step '3/3  TermService'
if ($PSCmdlet.ShouldProcess('TermService', 'Set startup type to Manual')) {
    Set-Service -Name 'TermService' -StartupType Manual
    Write-Ok 'TermService set back to Manual (the service itself keeps running)'
}

Write-Host ''
Write-Host 'Done. Power settings changed by -KeepAwake were left untouched.' -ForegroundColor Cyan
Write-Host 'If you also changed the RDP port, restore RDP-Tcp\PortNumber to 3389 manually.' -ForegroundColor Cyan
Write-Host ''
