#Requires -Version 5.1
<#
.SYNOPSIS
    Find out WHY an RDP connection fails, layer by layer.

.DESCRIPTION
    Run this on the CLIENT machine (the one you are sitting in front of).
    It walks the same path a connection takes and stops guessing:

      layer 1  address resolution      does the name resolve to an IP
      layer 2  local network context   is the target on-link or behind a route
      layer 3  ICMP                    is anything at that address alive
      layer 4  neighbour table         does the L2 path exist (same subnet only)
      layer 5  TCP <port>              is the RDP service accepting connections
      layer 6  verdict                 what to fix, and which document to read

    The important split: "connection refused / no route" is a network or host
    problem, while "connection succeeds but logon fails" is a credential or
    policy problem. This script tells you which side you are on.

.PARAMETER Target
    Host name or IPv4 address of the RDP host. A .mshome.net name or a
    Tailscale name works too.

.PARAMETER Port
    RDP port to probe. Default 3389.

.PARAMETER PingCount
    Number of ICMP echo requests. Default 4.

.PARAMETER Scan
    Instead of a single host, sweep the /24 that contains Target and list every
    address with the port open. Use it when you are not sure the host kept the
    IP you wrote down.

.EXAMPLE
    .\Test-RdpReachability.ps1 -Target 192.168.137.237

.EXAMPLE
    .\Test-RdpReachability.ps1 -Target DESKTOP-ABC123.mshome.net

.EXAMPLE
    .\Test-RdpReachability.ps1 -Target 192.168.137.1 -Scan
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$Target,

    [ValidateRange(1, 65535)]
    [int]$Port = 3389,

    [ValidateRange(1, 20)]
    [int]$PingCount = 4,

    [switch]$Scan
)

$ErrorActionPreference = 'Continue'

function Write-Step {
    param([string]$Text)
    Write-Host ''
    Write-Host "--- $Text" -ForegroundColor Cyan
}

function Write-Ok {
    param([string]$Text)
    Write-Host "    [OK]   $Text" -ForegroundColor Green
}

function Write-Bad {
    param([string]$Text)
    Write-Host "    [FAIL] $Text" -ForegroundColor Red
}

function Write-Note {
    param([string]$Text)
    Write-Host "    [NOTE] $Text" -ForegroundColor Yellow
}

function ConvertTo-IpNumber {
    param([string]$Ip)
    $parts = $Ip.Split('.')
    if ($parts.Count -ne 4) { return $null }
    return [uint64]$parts[0] * 16777216 + [uint64]$parts[1] * 65536 + [uint64]$parts[2] * 256 + [uint64]$parts[3]
}

function Get-SubnetMaskNumber {
    param([int]$PrefixLength)
    return [uint64]([math]::Pow(2, 32) - [math]::Pow(2, 32 - $PrefixLength))
}

function Test-TcpPort {
    param(
        [string]$Address,
        [int]$TcpPort,
        [int]$TimeoutMs = 1500
    )
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $async = $client.BeginConnect($Address, $TcpPort, $null, $null)
        if ($async.AsyncWaitHandle.WaitOne($TimeoutMs, $false) -and $client.Connected) {
            return $true
        }
        return $false
    }
    catch {
        return $false
    }
    finally {
        $client.Close()
    }
}

Write-Host ''
Write-Host "RDP reachability check: $Target port $Port" -ForegroundColor White
Write-Host "Client: $env:COMPUTERNAME" -ForegroundColor Gray

# ---------------------------------------------------------------------------
# Layer 1 - address resolution
# ---------------------------------------------------------------------------
Write-Step 'Layer 1  Address resolution'
$address = $null
$isIpLiteral = $Target -match '^\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}$'
if ($isIpLiteral) {
    $address = $Target
    Write-Ok "Literal IPv4 address: $address"
}
else {
    try {
        $resolved = [System.Net.Dns]::GetHostAddresses($Target) |
            Where-Object { $_.AddressFamily -eq 'InterNetwork' } |
            Select-Object -First 1
        if ($null -ne $resolved) {
            $address = $resolved.IPAddressToString
            Write-Ok "$Target -> $address"
        }
        else {
            Write-Bad "$Target resolves, but has no IPv4 address"
            return
        }
    }
    catch {
        Write-Bad "$Target does not resolve: $($_.Exception.Message)"
        Write-Note 'A .mshome.net name only exists while the ICS/hotspot host still holds the lease.'
        Write-Note 'Resolve failure here means the address is stale - ask the host for its current ipconfig.'
        return
    }
}

# ---------------------------------------------------------------------------
# Layer 2 - local network context
# ---------------------------------------------------------------------------
Write-Step 'Layer 2  Local network context'
$targetUInt = ConvertTo-IpNumber -Ip $address
$onLinkAdapter = $null
$localSubnets = @()
foreach ($localIp in (Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue)) {
    if ($localIp.IPAddress -eq '127.0.0.1') { continue }
    if ($localIp.IPAddress -like '169.254.*') { continue }
    $localUInt = ConvertTo-IpNumber -Ip $localIp.IPAddress
    if ($null -eq $localUInt) { continue }
    $mask = Get-SubnetMaskNumber -PrefixLength ([int]$localIp.PrefixLength)
    $localNet = $localUInt -band $mask
    $targetNet = $targetUInt -band $mask
    $localSubnets += "$($localIp.IPAddress)/$($localIp.PrefixLength) on $($localIp.InterfaceAlias)"
    if ($localNet -eq $targetNet) {
        $adapter = Get-NetAdapter -InterfaceIndex $localIp.InterfaceIndex -ErrorAction SilentlyContinue
        $onLinkAdapter = [pscustomobject]@{
            LocalAddress = $localIp.IPAddress
            PrefixLength = $localIp.PrefixLength
            Alias        = $localIp.InterfaceAlias
            Status       = if ($null -ne $adapter) { $adapter.Status } else { 'Unknown' }
        }
    }
}
if ($localSubnets.Count -eq 0) {
    Write-Note 'No usable IPv4 address on this client - check its own network first.'
}
else {
    $localSubnets | ForEach-Object { Write-Host "    local: $_" -ForegroundColor Gray }
}
if ($null -ne $onLinkAdapter) {
    Write-Ok "Target is on-link via $($onLinkAdapter.LocalAddress)/$($onLinkAdapter.PrefixLength) ($($onLinkAdapter.Alias), $($onLinkAdapter.Status))"
}
else {
    Write-Note "Target is NOT on any local subnet - traffic goes through a gateway (routed / VPN / Tailscale)."
}

# ---------------------------------------------------------------------------
# Layer 3 - ICMP
# ---------------------------------------------------------------------------
Write-Step "Layer 3  ICMP echo ($PingCount packets)"
$pingOk = 0
$pingTimes = @()
$replies = Test-Connection -ComputerName $address -Count $PingCount -ErrorAction SilentlyContinue
if ($null -ne $replies) {
    foreach ($reply in @($replies)) {
        if ($null -ne $reply.ResponseTime) {
            $pingOk++
            $pingTimes += $reply.ResponseTime
        }
    }
}
if ($pingOk -gt 0) {
    $avg = ($pingTimes | Measure-Object -Average).Average
    Write-Ok "$pingOk/$PingCount replies, average $([math]::Round($avg, 1)) ms"
    if ($avg -gt 100) {
        Write-Note 'Latency above 100 ms: usable but sluggish. See docs/latency-diagnosis.md'
    }
}
else {
    Write-Bad "0/$PingCount replies"
    Write-Note 'This does NOT prove RDP is off. Windows Firewall drops ICMP by default,'
    Write-Note 'so a perfectly healthy host can be silent to ping.'
}

# ---------------------------------------------------------------------------
# Layer 4 - neighbour table (only meaningful on-link)
# ---------------------------------------------------------------------------
Write-Step 'Layer 4  Neighbour table (L2 path)'
if ($null -eq $onLinkAdapter) {
    Write-Note 'Skipped - the target is not on a directly attached subnet.'
}
else {
    $neighbour = Get-NetNeighbor -IPAddress $address -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($null -eq $neighbour) {
        Write-Note 'No neighbour entry. The address has never answered ARP (or the cache was cleared).'
    }
    else {
        Write-Host "    MAC $($neighbour.LinkLayerAddress), state $($neighbour.State)" -ForegroundColor Gray
        switch ($neighbour.State) {
            'Reachable' { Write-Ok 'The host answered ARP - the L2 path is alive.' }
            'Stale' { Write-Note 'Entry is stale: cached but not confirmed recently.' }
            'Permanent' { Write-Note 'Permanent entries are inserted by ICS/static config and are NOT proof the host is up.' }
            default { Write-Note "State '$($neighbour.State)' - inconclusive." }
        }
    }
}

# ---------------------------------------------------------------------------
# Layer 5 - TCP port
# ---------------------------------------------------------------------------
Write-Step "Layer 5  TCP $Port"
$tcpOpen = Test-TcpPort -Address $address -TcpPort $Port -TimeoutMs 2000
if ($tcpOpen) {
    Write-Ok "TCP $Port accepted the connection"
}
else {
    Write-Bad "TCP $Port did not answer"
}

# ---------------------------------------------------------------------------
# Layer 6 - verdict
# ---------------------------------------------------------------------------
Write-Step 'Verdict'
$verdict = 'Unknown'
$advice = @()

if ($tcpOpen) {
    $verdict = 'RdpServiceReachable'
    Write-Host '    The RDP service is reachable. The network stack is fine.' -ForegroundColor Green
    $advice += 'A failure at this point is credential or policy related: docs/rdp-credentials.md'
    $advice += 'If mstsc hangs after the credentials prompt, check NLA and the account password state.'
}
elseif ($pingOk -gt 0) {
    $verdict = 'HostAlivePortClosed'
    Write-Host '    The host answers ping but the RDP port is closed.' -ForegroundColor Yellow
    $advice += 'On the host, run Enable-RdpHost.ps1: Remote Desktop off, TermService stopped,'
    $advice += 'firewall rule missing, or the network profile is Public.'
    $advice += 'docs/troubleshooting-connect.md'
}
elseif ($null -ne $onLinkAdapter) {
    $verdict = 'HostNotResponding'
    Write-Host '    Nothing answers on this address, and it is on a subnet we are directly attached to.' -ForegroundColor Red
    $advice += 'Most likely: the host is powered off, asleep, or its Wi-Fi dropped off the network.'
    $advice += 'Check the host physically, then read docs/keep-host-reachable.md'
    $advice += 'Less likely: it is a different network that happens to use the same 192.168.x.x range.'
    $advice += 'docs/hotspot-and-multimon.md'
}
else {
    $verdict = 'UnreachableRouted'
    Write-Host '    Nothing answers, and the target is behind a gateway or tunnel.' -ForegroundColor Red
    $advice += 'Check the tunnel first: tailscale status / tailscale ping <address>'
    $advice += 'RDP over a relayed Tailscale path still connects, just slowly.'
    $advice += 'docs/troubleshooting-connect.md'
}

$advice | ForEach-Object { Write-Host "    $_" -ForegroundColor Gray }

# ---------------------------------------------------------------------------
# Optional sweep
# ---------------------------------------------------------------------------
if ($Scan) {
    Write-Step "Sweep of $($address.Substring(0, $address.LastIndexOf('.'))).0/24"
    Write-Host '    Probing 254 addresses, this takes about 30 seconds...' -ForegroundColor Gray
    $prefix = $address.Substring(0, $address.LastIndexOf('.'))
    $open = @()
    foreach ($i in 1..254) {
        $candidate = "$prefix.$i"
        if (Test-TcpPort -Address $candidate -TcpPort $Port -TimeoutMs 120) {
            $open += $candidate
            Write-Host "    $candidate" -ForegroundColor Green
        }
    }
    if ($open.Count -eq 0) {
        Write-Bad "No host on $prefix.0/24 accepts TCP $Port"
        Write-Note 'Either nothing is listening anywhere, or you are on the wrong subnet entirely.'
    }
    else {
        Write-Ok "$($open.Count) host(s) accept TCP ${Port}: $($open -join ', ')"
        if ($open -notcontains $address) {
            Write-Note "The address you asked about ($address) is NOT in that list - it probably got a new DHCP lease."
        }
    }
}

Write-Host ''
Write-Host "Verdict: $verdict" -ForegroundColor White
Write-Host ''

[pscustomobject]@{
    Target        = $Target
    Address       = $address
    OnLink        = ($null -ne $onLinkAdapter)
    PingReplies   = $pingOk
    TcpPort       = $Port
    TcpPortOpen   = $tcpOpen
    Verdict       = $verdict
}
