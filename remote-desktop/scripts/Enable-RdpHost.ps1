#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Prepare a Windows machine to accept Remote Desktop (RDP) connections.

.DESCRIPTION
    Run this ON THE MACHINE YOU WANT TO CONTROL (the host), not on the client.
    It covers the steps the Settings UI alone does not:

      1. Detect Windows Home editions, which cannot host RDP at all.
      2. Turn Remote Desktop on (fDenyTSConnections = 0).
      3. Start Terminal Services and set it to automatic.
      4. Create inbound firewall rules for the RDP port on ALL profiles.
      5. Switch the active network profile to Private (the built-in RDP rule
         only listens on Private/Domain networks).
      6. Optionally stop the host from sleeping, closing the lid, or powering
         down its Wi-Fi adapter when idle.

    The script is idempotent: running it twice is safe. Every change is skipped
    if it is already in place, and -WhatIf prints the plan without touching
    anything.

.PARAMETER Port
    RDP listening port. Keep 3389 unless you have already changed
    RDP-Tcp\PortNumber yourself.

.PARAMETER DisableNla
    Sets UserAuthentication = 0, i.e. no Network Level Authentication.
    Useful for old clients and for "credential mismatch" errors, but it lowers
    the security bar. Off by default.

.PARAMETER NoIcmp
    Do not add the inbound ICMPv4 echo rule. Keeps the host silent to ping, at
    the cost of making every future diagnosis harder.

.PARAMETER SkipNetworkProfile
    Leave the network profile untouched. Use this on domain-joined machines.

.PARAMETER KeepAwake
    Apply the power settings that keep the host reachable when idle:
    no standby / hibernate on AC, lid close does nothing, Wi-Fi adapter in
    maximum performance. This is the most common cause of "it worked an hour
    ago, now RDP cannot connect".

.EXAMPLE
    .\Enable-RdpHost.ps1

.EXAMPLE
    .\Enable-RdpHost.ps1 -KeepAwake -WhatIf

.EXAMPLE
    .\Enable-RdpHost.ps1 -KeepAwake -Port 13389
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [ValidateRange(1, 65535)]
    [int]$Port = 3389,

    [switch]$DisableNla,
    [switch]$NoIcmp,
    [switch]$SkipNetworkProfile,
    [switch]$KeepAwake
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

function Write-Note {
    param([string]$Text)
    Write-Host "    [NOTE] $Text" -ForegroundColor Yellow
}

function Write-Bad {
    param([string]$Text)
    Write-Host "    [FAIL] $Text" -ForegroundColor Red
}

$tsKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server'
$rdpTcpKey = Join-Path $tsKey 'WinStations\RDP-Tcp'

# ---------------------------------------------------------------------------
# 0. Edition check - Windows Home can act as a client but never as a host.
# ---------------------------------------------------------------------------
Write-Step '0/6  Check Windows edition'
$editionId = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' `
        -Name EditionID -ErrorAction SilentlyContinue).EditionID
$productName = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' `
        -Name ProductName -ErrorAction SilentlyContinue).ProductName
Write-Host "    Edition: $productName ($editionId)"

$homeEditions = @('Core', 'CoreSingleLanguage', 'CoreCountrySpecific', 'CoreN')
if ($homeEditions -contains $editionId) {
    Write-Bad 'Windows Home editions have no Remote Desktop host (RDP server).'
    Write-Host '           The listening service does not exist, so no registry or' -ForegroundColor Red
    Write-Host '           firewall change will make this machine reachable.' -ForegroundColor Red
    Write-Host ''
    Write-Host '           Options:' -ForegroundColor Yellow
    Write-Host '             1. Upgrade the host to Pro / Enterprise / Education.' -ForegroundColor Yellow
    Write-Host '             2. Use remote file access instead (../remote-file).' -ForegroundColor Yellow
    Write-Host '             3. Use a third-party remote control tool.' -ForegroundColor Yellow
    exit 2
}
Write-Ok 'Edition supports the RDP host role'

# ---------------------------------------------------------------------------
# 1. Enable Remote Desktop
# ---------------------------------------------------------------------------
Write-Step '1/6  Enable Remote Desktop'
$deny = (Get-ItemProperty -Path $tsKey -Name fDenyTSConnections -ErrorAction SilentlyContinue).fDenyTSConnections
if ($deny -eq 0) {
    Write-Skip 'fDenyTSConnections is already 0'
}
elseif ($PSCmdlet.ShouldProcess($tsKey, 'Set fDenyTSConnections = 0')) {
    New-ItemProperty -Path $tsKey -Name fDenyTSConnections -PropertyType DWord -Value 0 -Force | Out-Null
    Write-Ok 'fDenyTSConnections = 0 (Remote Desktop allowed)'
}

if ($DisableNla) {
    if ($PSCmdlet.ShouldProcess($rdpTcpKey, 'Set UserAuthentication = 0')) {
        New-ItemProperty -Path $rdpTcpKey -Name UserAuthentication -PropertyType DWord -Value 0 -Force | Out-Null
        Write-Ok 'UserAuthentication = 0 (NLA not required)'
        Write-Note 'NLA disabled: simpler for old clients, weaker against password attacks.'
    }
}
else {
    $nla = (Get-ItemProperty -Path $rdpTcpKey -Name UserAuthentication -ErrorAction SilentlyContinue).UserAuthentication
    Write-Skip "NLA left as is (UserAuthentication = $nla). Use -DisableNla only if a client cannot negotiate NLA."
}

# ---------------------------------------------------------------------------
# 2. Port
# ---------------------------------------------------------------------------
Write-Step "2/6  Listening port ($Port)"
$currentPort = (Get-ItemProperty -Path $rdpTcpKey -Name PortNumber -ErrorAction SilentlyContinue).PortNumber
if ($currentPort -eq $Port) {
    Write-Skip "RDP-Tcp\PortNumber is already $Port"
}
elseif ($PSCmdlet.ShouldProcess($rdpTcpKey, "Set PortNumber = $Port")) {
    New-ItemProperty -Path $rdpTcpKey -Name PortNumber -PropertyType DWord -Value $Port -Force | Out-Null
    Write-Ok "PortNumber = $Port (a reboot is required before the change takes effect)"
}

# ---------------------------------------------------------------------------
# 3. Services
# ---------------------------------------------------------------------------
Write-Step '3/6  Terminal Services'
foreach ($svcName in @('TermService', 'UmRdpService')) {
    $svc = Get-Service -Name $svcName -ErrorAction SilentlyContinue
    if ($null -eq $svc) {
        Write-Bad "$svcName not found - this is not a normal Windows installation"
        continue
    }
    if ($PSCmdlet.ShouldProcess($svcName, 'Set startup type to Automatic and start')) {
        Set-Service -Name $svcName -StartupType Automatic
        if ($svc.Status -ne 'Running') {
            Start-Service -Name $svcName
        }
        Write-Ok "$svcName is running and set to Automatic"
    }
}

# ---------------------------------------------------------------------------
# 4. Firewall
# ---------------------------------------------------------------------------
Write-Step '4/6  Firewall'
$rdpRuleName = "RDP-In-TCP-$Port"
$rdpRule = Get-NetFirewallRule -DisplayName $rdpRuleName -ErrorAction SilentlyContinue
if ($null -eq $rdpRule) {
    if ($PSCmdlet.ShouldProcess('Windows Firewall', "Create inbound rule $rdpRuleName")) {
        New-NetFirewallRule -DisplayName $rdpRuleName `
            -Description 'Remote Desktop inbound (created by Enable-RdpHost.ps1)' `
            -Direction Inbound -Protocol TCP -LocalPort $Port `
            -Action Allow -Profile Any -Enabled True | Out-Null
        Write-Ok "Created inbound rule $rdpRuleName (TCP $Port, all profiles)"
    }
}
else {
    if ($PSCmdlet.ShouldProcess('Windows Firewall', "Enable inbound rule $rdpRuleName")) {
        Set-NetFirewallRule -DisplayName $rdpRuleName -Enabled True -Profile Any
        Write-Ok "Inbound rule $rdpRuleName enabled on all profiles"
    }
    Write-Note 'The built-in "Remote Desktop" rule group is localized and fails silently'
    Write-Note 'on non-English Windows, which is why this script adds its own rule.'
}

if (-not $NoIcmp) {
    $icmpRuleName = 'ICMPv4-Echo-In'
    if ($null -eq (Get-NetFirewallRule -DisplayName $icmpRuleName -ErrorAction SilentlyContinue)) {
        if ($PSCmdlet.ShouldProcess('Windows Firewall', "Create inbound rule $icmpRuleName")) {
            New-NetFirewallRule -DisplayName $icmpRuleName `
                -Description 'Allow ICMPv4 echo for reachability testing' `
                -Direction Inbound -Protocol ICMPv4 -IcmpType 8 `
                -Action Allow -Profile Any -Enabled True | Out-Null
            Write-Ok 'Created inbound rule ICMPv4-Echo-In (ping replies allowed)'
        }
    }
    else {
        Write-Skip 'ICMPv4-Echo-In already exists'
    }
}

# ---------------------------------------------------------------------------
# 5. Network profile
# ---------------------------------------------------------------------------
Write-Step '5/6  Network profile'
if ($SkipNetworkProfile) {
    Write-Skip 'Skipped by -SkipNetworkProfile'
}
else {
    $activeProfiles = @(Get-NetConnectionProfile | Where-Object { $_.IPv4Connectivity -ne 'Disconnected' })
    if ($activeProfiles.Count -eq 0) {
        Write-Note 'No active IPv4 network found - connect the host to the network first.'
    }
    foreach ($profile in $activeProfiles) {
        if ($profile.NetworkCategory -eq 'Private') {
            Write-Skip "$($profile.Name) is already Private"
            continue
        }
        if ($profile.NetworkCategory -eq 'DomainAuthenticated') {
            Write-Skip "$($profile.Name) is domain-authenticated, left untouched"
            continue
        }
        if ($PSCmdlet.ShouldProcess($profile.Name, 'Set network category to Private')) {
            try {
                Set-NetConnectionProfile -InterfaceIndex $profile.InterfaceIndex -NetworkCategory Private -ErrorAction Stop
                Write-Ok "$($profile.Name): $($profile.NetworkCategory) -> Private"
            }
            catch {
                Write-Note "Could not change $($profile.Name): $($_.Exception.Message)"
            }
        }
    }
}

# ---------------------------------------------------------------------------
# 6. Keep the host reachable
# ---------------------------------------------------------------------------
Write-Step '6/6  Keep the host reachable'
if (-not $KeepAwake) {
    Write-Skip 'Power settings untouched. Re-run with -KeepAwake to apply them.'
    Write-Note 'A host that sleeps looks exactly like "RDP is not enabled". See docs/keep-host-reachable.md'
}
else {
    # AC power: never standby, never hibernate
    & powercfg.exe /change standby-timeout-ac 0
    & powercfg.exe /change hibernate-timeout-ac 0
    # Lid close action = 0 (do nothing) on AC
    & powercfg.exe /setacvalueindex SCHEME_CURRENT 4f971e89-eebd-4455-a8de-9e59040e7347 5ca83367-6e45-459f-a27b-476b1d01c936 0
    # Wireless adapter power saving = 0 (maximum performance) on AC
    & powercfg.exe /setacvalueindex SCHEME_CURRENT 19cbb8fa-5279-450e-9fac-8a3d5fedd0c1 12bbebe6-58d6-4636-95bb-3217ef867c1a 0
    & powercfg.exe /setactive SCHEME_CURRENT
    Write-Ok 'Standby/hibernate disabled on AC, lid close ignored, Wi-Fi at maximum performance'

    # The WLAN driver's own "allow the computer to turn off this device" flag.
    # The class key is looked up by NetCfgInstanceId, not by ifIndex: the two are
    # different numbers and only the adapter GUID matches reliably.
    $wlanAdapters = @(Get-NetAdapter -Physical | Where-Object { $_.InterfaceDescription -match 'Wi-?Fi|Wireless|WLAN|802\.11' })
    foreach ($adapter in $wlanAdapters) {
        $classKey = Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e972-e325-11ce-bfc1-08002be10318}' -ErrorAction SilentlyContinue |
            Where-Object { (Get-ItemProperty $_.PSPath -Name NetCfgInstanceId -ErrorAction SilentlyContinue).NetCfgInstanceId -eq $adapter.InterfaceGuid }
        if ($classKey -and $PSCmdlet.ShouldProcess($adapter.Name, 'Set PnPCapabilities = 24 (never power off)')) {
            New-ItemProperty -Path $classKey.PSPath -Name PnPCapabilities -PropertyType DWord -Value 24 -Force | Out-Null
            Write-Ok "$($adapter.Name): adapter power saving disabled (PnPCapabilities = 24)"
        }
    }
}

# ---------------------------------------------------------------------------
# Report
# ---------------------------------------------------------------------------
Write-Step 'Result'

$listening = @(Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue)
if ($listening.Count -gt 0) {
    Write-Ok "TCP $Port is listening (PID $($listening[0].OwningProcess))"
}
else {
    Write-Bad "Nothing is listening on TCP $Port - check TermService and, if you changed the port, reboot."
}

Write-Host ''
Write-Host '    IPv4 addresses on this host:' -ForegroundColor Gray
Get-NetIPAddress -AddressFamily IPv4 |
    Where-Object { $_.IPAddress -ne '127.0.0.1' } |
    ForEach-Object {
        $adapter = Get-NetAdapter -InterfaceIndex $_.InterfaceIndex -ErrorAction SilentlyContinue
        Write-Host ("      {0,-16} {1,-12} {2}" -f $_.IPAddress, $adapter.Status, $_.InterfaceAlias)
    }

Write-Host ''
Write-Host '    Accounts that can log on over RDP:' -ForegroundColor Gray
$rdpGroup = 'Remote Desktop Users'
$members = @()
try {
    $members = @(Get-LocalGroupMember -Group $rdpGroup -ErrorAction Stop | ForEach-Object { $_.Name })
}
catch {
    Write-Note "Could not read group '$rdpGroup': $($_.Exception.Message)"
}
foreach ($name in $members) {
    Write-Host "      $name"
}
Write-Note 'Administrators are always allowed; other users must be in Remote Desktop Users.'

$blankPassword = @(Get-LocalUser | Where-Object { $_.Enabled -and -not $_.PasswordRequired })
if ($blankPassword.Count -gt 0) {
    Write-Bad 'These enabled accounts have no password, and Windows refuses RDP logon for them:'
    $blankPassword | ForEach-Object { Write-Host "      $($_.Name)" -ForegroundColor Red }
    Write-Note 'Set a password first. See docs/rdp-credentials.md'
}

Write-Host ''
Write-Host 'Next step, on the CLIENT machine:' -ForegroundColor Cyan
Write-Host '    .\Test-RdpReachability.ps1 -Target <this-host-ip>' -ForegroundColor White
Write-Host ''
