<#
.SYNOPSIS
    Read-only Windows network triage: DNS / DHCP / hosts / Winsock LSP / proxy / connectivity.

.DESCRIPTION
    Collects evidence layer by layer, emits a severity-ranked findings list mapped to repair
    actions handled by Repair-NetIssue.ps1. Does NOT change any state.

    Output:
      - JSON report (pure ASCII, safe to parse from any toolchain)
      - console summary (English, ASCII)

.PARAMETER OutDir
    Directory for the JSON report. Default: %LOCALAPPDATA%\net-triage

.PARAMETER TimeoutMs
    Per TCP probe timeout. Default 3000.

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File Invoke-NetTriage.ps1
#>
[CmdletBinding()]
param(
    [string]$OutDir = (Join-Path $env:LOCALAPPDATA 'net-triage'),
    [int]$TimeoutMs = 3000,
    [string[]]$DnsTestDomains = @('www.microsoft.com', 'www.baidu.com'),
    [switch]$SkipTls,
    [switch]$NoConnectivity
)

$ErrorActionPreference = 'SilentlyContinue'
$ProgressPreference = 'SilentlyContinue'

$script:Findings = New-Object System.Collections.ArrayList
$script:FakeIpSeen = $false

function Add-Finding {
    param(
        [ValidateSet('FAIL', 'WARN', 'INFO', 'PASS')][string]$Severity,
        [string]$Layer,
        [string]$Code,
        [string]$Title,
        [string]$Evidence,
        [string]$Fix
    )
    $null = $script:Findings.Add([pscustomobject]@{
            severity = $Severity
            layer    = $Layer
            code     = $Code
            title    = $Title
            evidence = $Evidence
            fix      = $Fix
        })
}

# ---------------------------------------------------------------- primitives

function Test-TcpPort {
    param([string]$TargetHost, [int]$Port, [int]$Milliseconds = 3000)
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $iar = $client.BeginConnect($TargetHost, $Port, $null, $null)
        if (-not $iar.AsyncWaitHandle.WaitOne($Milliseconds, $false)) { return $false }
        $client.EndConnect($iar)
        return $true
    } catch { return $false } finally { try { $client.Close() } catch { } }
}

# TUN fake-ip range used by mihomo/Clash/sing-box: 198.18.0.0/15
function Test-FakeIpAddress {
    param([object]$Ips)
    foreach ($ip in @($Ips)) {
        if ($ip -match '^198\.1[89]\.\d+\.\d+$') { return $true }
    }
    return $false
}

function ConvertTo-AsciiJson {
    param([object]$Object, [int]$Depth = 10)
    $raw = $Object | ConvertTo-Json -Depth $Depth
    $sb = New-Object System.Text.StringBuilder
    foreach ($ch in $raw.ToCharArray()) {
        $code = [int]$ch
        if ($code -gt 126 -or ($code -lt 32 -and $code -ne 10 -and $code -ne 13 -and $code -ne 9)) {
            $null = $sb.Append(('\u{0:x4}' -f $code))
        } else {
            $null = $sb.Append($ch)
        }
    }
    return $sb.ToString()
}

# ---------------------------------------------------------------- 0. system

$oRoot = Get-CimInstance Win32_OperatingSystem
$sys = [ordered]@{
    hostname      = $env:COMPUTERNAME
    user          = "$env:USERDOMAIN\$env:USERNAME"
    os            = $oRoot.Caption
    build         = $oRoot.BuildNumber
    ps_version    = $PSVersionTable.PSVersion.ToString()
    is_admin      = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    collected_at  = (Get-Date).ToString('s')
    local_ip_list = @()
}

# ---------------------------------------------------------------- 1. adapters + dhcp

$adapterStates = @{}
foreach ($na in (Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue)) {
    $adapterStates[$na.ifIndex] = [string]$na.Status
}

$adapters = @()
foreach ($a in (Get-CimInstance Win32_NetworkAdapterConfiguration -Filter 'IPEnabled = TRUE')) {
    $leaseEnd = $null
    $leaseLeftHours = $null
    if ($a.DHCPLeaseExpires) {
        try {
            $leaseEnd = [Management.ManagementDateTimeConverter]::ToDateTime($a.DHCPLeaseExpires)
            $leaseLeftHours = [math]::Round(((New-TimeSpan -Start (Get-Date) -End $leaseEnd).TotalHours), 1)
        } catch { }
    }
    $ips = @($a.IPAddress)
    $gw = @($a.DefaultIPGateway)
    $dns = @($a.DNSServerSearchOrder)
    $label = if ($a.Description) { $a.Description } else { "if$($a.InterfaceIndex)" }

    $adapters += [pscustomobject][ordered]@{
        ifindex          = $a.InterfaceIndex
        status           = $adapterStates[$a.InterfaceIndex]
        description      = $a.Description
        mac              = $a.MACAddress
        dhcp_enabled     = [bool]$a.DHCPEnabled
        dhcp_server      = $a.DHCPServer
        dhcp_lease_end   = if ($leaseEnd) { $leaseEnd.ToString('s') } else { $null }
        dhcp_lease_hours = $leaseLeftHours
        ips              = $ips
        gateway          = $gw
        dns              = $dns
        apipa            = [bool](@($ips | Where-Object { $_ -like '169.254.*' }).Count -gt 0)
        virtual_hint     = [bool]($a.Description -match 'TAP|TUN|Wintun|WireGuard|Meta Tunnel|Hyper-V|VMware|VirtualBox|Loopback|Clash|Mihomo|sing-box|Tailscale')
    }
    foreach ($ip in $ips) { if ($ip -notlike '*:*') { $sys.local_ip_list += $ip } }
}

$netAdapterState = @()
foreach ($na in (Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue)) {
    $netAdapterState += [pscustomobject]@{
        name        = $na.Name
        description = $na.InterfaceDescription
        status      = [string]$na.Status
        ifindex     = $na.ifIndex
    }
}

$defaultRoutes = @()
foreach ($r in (Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue)) {
    $defaultRoutes += [pscustomobject]@{
        ifindex  = $r.ifIndex
        alias    = $r.InterfaceAlias
        nexthop  = $r.NextHop
        metric   = $r.RouteMetric
        ifmetric = $r.InterfaceMetric
        up       = [bool]($adapterStates[$r.ifIndex] -eq 'Up')
    }
}

$profiles = @()
foreach ($p in (Get-NetConnectionProfile -ErrorAction SilentlyContinue)) {
    $profiles += [pscustomobject]@{
        name      = $p.Name
        interface = $p.InterfaceAlias
        category  = [string]$p.NetworkCategory
        ipv4      = [string]$p.IPv4Connectivity
        ipv6      = [string]$p.IPv6Connectivity
    }
}

# --- WLAN saved profiles (netsh wlan; distinct from Get-NetConnectionProfile above)
$wlanProfiles = @()
$wlanRaw = & netsh.exe wlan show profiles 2>$null
if ($LASTEXITCODE -eq 0 -and $wlanRaw) {
    $profNames = @()
    foreach ($line in $wlanRaw) {
        if ($line -match 'Profile|配置文件' -and $line -notmatch 'Profiles on interface|接口上的配置文件' -and $line -match '[:：]\s*(.+?)\s*$') {
            $profNames += ($matches[1]).Trim()
        }
    }
    foreach ($pn in ($profNames | Select-Object -Unique)) {
        if (-not $pn) { continue }
        $detail = & netsh.exe wlan show profile name="$pn" 2>$null
        if (-not $detail -or $LASTEXITCODE -ne 0) { continue }
        $ssid = $pn; $connMode = ''; $macRand = ''
        foreach ($dl in $detail) {
            if ($dl -match 'SSID\s*(?:名称|name)\s*[:：]\s*(.+?)\s*$') { $ssid = $matches[1].Trim().Trim('"') }
            elseif ($dl -match '(?:连接模式|Connection mode)\s*[:：]\s*(.+?)\s*$') { $connMode = $matches[1].Trim() }
            elseif ($dl -match '(?:MAC\s*随机化|随机硬件地址|MAC\s*randomization|Randomization)\s*[:：]\s*(.+?)\s*$') { $macRand = $matches[1].Trim() }
        }
        $wlanProfiles += [pscustomobject]@{
            profile_name  = $pn
            ssid          = $ssid
            connection    = $connMode
            mac_randomize = $macRand
        }
    }
}
$dupWlan = @($wlanProfiles | Group-Object ssid | Where-Object { $_.Name -and $_.Count -gt 1 })
if ($dupWlan.Count -gt 0) {
    Add-Finding -Severity 'WARN' -Layer 'wlan' -Code 'WLAN_DUP_PROFILE' `
        -Title "Duplicate saved Wi-Fi profiles for the same SSID - conflicting MAC/randomization settings can break router DHCP" `
        -Evidence (($dupWlan | ForEach-Object { "ssid='$($_.Name)' -> " + (($_.Group | ForEach-Object { "$($_.profile_name)(conn=$($_.connection),mac_rand=$($_.mac_randomize))" }) -join ', ') }) -join ' | ') -Fix ''
}

# --- DHCP verdicts
if ($adapters.Count -eq 0) {
    Add-Finding -Severity 'FAIL' -Layer 'adapter' -Code 'NO_ADAPTER' `
        -Title 'No IP-enabled adapter found (link down, driver missing, or adapter disabled)' `
        -Evidence "adapter states: $(($netAdapterState | Where-Object { $_.status -ne 'Not Present' } | ForEach-Object { "$($_.name)=$($_.status)" }) -join '; ')" -Fix 'restartadapter'
}
foreach ($a in $adapters) {
    $tag = "if$($a.ifindex)"
    if ($a.apipa) {
        Add-Finding -Severity 'FAIL' -Layer 'dhcp' -Code 'APIPA' `
            -Title "[$tag] APIPA address - DHCP offer never received, LAN/AP/router DHCP is the suspect" `
            -Evidence "ip=$($a.ips -join ',') dhcp_server=$($a.dhcp_server) lease_end=$($a.dhcp_lease_end)" -Fix 'renewdhcp'
        continue
    }
    if ($a.dhcp_enabled -and -not $a.dhcp_server) {
        Add-Finding -Severity 'WARN' -Layer 'dhcp' -Code 'NO_DHCP_SERVER' `
            -Title "[$tag] DHCP enabled but no lease server recorded" `
            -Evidence "ip=$($a.ips -join ',') lease_end=$($a.dhcp_lease_end)" -Fix 'renewdhcp'
    }
    elseif ($a.dhcp_enabled -and $null -ne $a.dhcp_lease_hours -and $a.dhcp_lease_hours -le 0) {
        Add-Finding -Severity 'WARN' -Layer 'dhcp' -Code 'LEASE_EXPIRED' `
            -Title "[$tag] DHCP lease expired" -Evidence "lease_end=$($a.dhcp_lease_end)" -Fix 'renewdhcp'
    }
    elseif (-not $a.dhcp_enabled -and $a.gateway.Count -eq 0) {
        Add-Finding -Severity 'WARN' -Layer 'dhcp' -Code 'STATIC_NO_GATEWAY' `
            -Title "[$tag] static IP without default gateway" -Evidence "ip=$($a.ips -join ',')" -Fix ''
    }
    if (-not $a.apipa -and $a.gateway.Count -eq 0 -and $a.status -eq 'Up') {
        Add-Finding -Severity 'WARN' -Layer 'route' -Code 'NO_GATEWAY' `
            -Title "[$tag] interface up with an IP but no default gateway" `
            -Evidence "ip=$($a.ips -join ',') desc=$($a.description)" -Fix ''
    }
}
$dangling = @($defaultRoutes | Where-Object { -not $_.up })
if ($dangling.Count -gt 0) {
    Add-Finding -Severity 'WARN' -Layer 'route' -Code 'DANGLING_DEFAULT_ROUTE' `
        -Title 'Default route points at an interface that is not Up (blackhole until the route expires)' `
        -Evidence (($dangling | ForEach-Object { "if$($_.ifindex) via $($_.nexthop) [$($_.alias)]" }) -join ' | ') -Fix 'resetip'
}

# ---------------------------------------------------------------- 2. services

$svcNames = @('Dnscache', 'Dhcp', 'NlaSvc', 'netprofm', 'WinHttpAutoProxySvc', 'BFE', 'mpssvc', 'iphlpsvc')
$services = @()
foreach ($n in $svcNames) {
    $s = Get-Service -Name $n -ErrorAction SilentlyContinue
    $startType = $null
    try { $startType = (Get-CimInstance Win32_Service -Filter "Name='$n'").StartMode } catch { }
    $services += [pscustomobject]@{ name = $n; status = $(if ($s) { [string]$s.Status } else { 'MISSING' }); start_mode = $startType }
    if ($s -and $s.Status -ne 'Running' -and $n -in @('Dnscache', 'Dhcp', 'BFE')) {
        Add-Finding -Severity 'FAIL' -Layer 'service' -Code "SVC_$($n.ToUpper())" `
            -Title "Service $n is $($s.Status) (start_mode=$startType) - name resolution / addressing depends on it" `
            -Evidence "sc query $n" -Fix 'restartdns'
    }
}
$nla = $services | Where-Object { $_.name -eq 'NlaSvc' }
if ($nla -and $nla.status -ne 'Running' -and $nla.start_mode -ne 'Disabled') {
    Add-Finding -Severity 'WARN' -Layer 'service' -Code 'SVC_NLASVC' `
        -Title 'Network Location Awareness (NlaSvc) is stopped - network profiles / firewall rules may be misclassified' `
        -Evidence "status=$($nla.status) start_mode=$($nla.start_mode) (trigger-start service; stays stopped while idle)" -Fix ''
}

# ---------------------------------------------------------------- 3. firewall

$fw = @()
foreach ($f in (Get-NetFirewallProfile -ErrorAction SilentlyContinue)) {
    $fw += [pscustomobject]@{ name = $f.Name; enabled = [bool]$f.Enabled; default_inbound = [string]$f.DefaultInboundAction }
}
if ($fw.Count -gt 0 -and @($fw | Where-Object { $_.enabled }).Count -eq 0) {
    Add-Finding -Severity 'WARN' -Layer 'firewall' -Code 'FIREWALL_OFF_ALL' `
        -Title 'Windows Firewall is disabled on every profile (security software or tampering)' `
        -Evidence (($fw | ForEach-Object { "$($_.name)=$($_.enabled)" }) -join ' ') -Fix ''
}

# ---------------------------------------------------------------- 4. DNS

$dnsPerAdapter = @()
foreach ($d in (Get-DnsClientServerAddress -AddressFamily IPv4)) {
    if ($d.ServerAddresses.Count -gt 0) {
        $dnsPerAdapter += [pscustomobject]@{
            ifindex = $d.InterfaceIndex
            alias   = $d.InterfaceAlias
            status  = $adapterStates[$d.InterfaceIndex]
            servers = @($d.ServerAddresses)
        }
    }
}
$activeDns = @($dnsPerAdapter | Where-Object { $_.status -eq 'Up' })

$nrpt = @()
foreach ($p in (Get-DnsClientNrptPolicy -ErrorAction SilentlyContinue)) {
    $nrpt += [pscustomobject]@{ namespace = ($p.Namespace -join ','); servers = ($p.NameServers -join ',') }
}

$dnsCacheCount = @(Get-DnsClientCache -ErrorAction SilentlyContinue).Count
$dnsSuite = @()
$probeNames = @($DnsTestDomains) + @('www.cloudflare.com')
foreach ($srv in ($activeDns | ForEach-Object { $_.servers } | Sort-Object -Unique)) {
    foreach ($nm in $probeNames) {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $ok = $false; $answers = @(); $err = ''
        try {
            $r = Resolve-DnsName -Name $nm -Server $srv -Type A -DnsOnly -QuickTimeout -ErrorAction Stop
            $answers = @($r | Where-Object { $_.IPAddress } | ForEach-Object { $_.IPAddress })
            $ok = $answers.Count -gt 0
        } catch { $err = $_.Exception.Message }
        $sw.Stop()
        $dnsSuite += [pscustomobject]@{ server = $srv; name = $nm; ok = $ok; ms = [int]$sw.ElapsedMilliseconds; answers = $answers; error = $err }
    }
    # NXDOMAIN probe: ".invalid" must never resolve; a fake-ip answer here means TUN fake-ip mode, not hijack
    $hijackAnswers = @()
    try {
        $r2 = Resolve-DnsName -Name ("nx-" + (Get-Random -Minimum 100000 -Maximum 999999) + ".invalid") -Server $srv -Type A -DnsOnly -QuickTimeout -ErrorAction Stop
        $hijackAnswers = @($r2 | Where-Object { $_.IPAddress } | ForEach-Object { $_.IPAddress })
    } catch { }
    if ($hijackAnswers.Count -gt 0) {
        if (Test-FakeIpAddress $hijackAnswers) {
            if (-not $script:FakeIpSeen) {
                $script:FakeIpSeen = $true
                Add-Finding -Severity 'INFO' -Layer 'dns' -Code 'DNS_FAKEIP' `
                    -Title "Resolver $srv answers every name with a 198.18.x.x address - TUN fake-ip mode (Clash/mihomo/sing-box). Expected, not a hijack" `
                    -Evidence ("nx-random.invalid -> " + ($hijackAnswers -join ',') + " ; real IPs only appear after the TUN resolves upstream") -Fix ''
            }
        } else {
            Add-Finding -Severity 'WARN' -Layer 'dns' -Code 'DNS_HIJACK_NXDOMAIN' `
                -Title "Resolver $srv answers non-existent domains (NXDOMAIN hijack / captive portal / ad-DNS)" `
                -Evidence ("nx-random.invalid -> " + ($hijackAnswers -join ',')) -Fix 'setdns'
        }
    }
}

# system default path = what applications actually use (hosts + NRPT + adapter order)
foreach ($nm in $probeNames) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $ok = $false; $answers = @(); $err = ''
    try {
        $r = Resolve-DnsName -Name $nm -Type A -DnsOnly -QuickTimeout -ErrorAction Stop
        $answers = @($r | Where-Object { $_.IPAddress } | ForEach-Object { $_.IPAddress })
        $ok = $answers.Count -gt 0
    } catch { $err = $_.Exception.Message }
    $sw.Stop()
    $dnsSuite += [pscustomobject]@{ server = '(system default)'; name = $nm; ok = $ok; ms = [int]$sw.ElapsedMilliseconds; answers = $answers; error = $err }
}

$sysProbe = @($dnsSuite | Where-Object { $_.server -eq '(system default)' })
$sysFail = @($sysProbe | Where-Object { -not $_.ok })
if ($sysProbe.Count -gt 0 -and $sysFail.Count -eq $sysProbe.Count) {
    Add-Finding -Severity 'FAIL' -Layer 'dns' -Code 'DNS_RESOLVE_ALL_FAIL' `
        -Title 'System resolver fails for every test domain - nothing name-based will work' `
        -Evidence (($sysFail | ForEach-Object { "$($_.name): $($_.error)" }) -join ' | ') -Fix 'flushdns'
}
elseif ($sysFail.Count -gt 0) {
    Add-Finding -Severity 'WARN' -Layer 'dns' -Code 'DNS_RESOLVE_PARTIAL' `
        -Title 'System resolver fails for some domains (poisoning / split-horizon / flaky upstream / hosts entry)' `
        -Evidence (($sysFail | ForEach-Object { "$($_.name): $($_.error)" }) -join ' | ') -Fix 'flushdns'
}
$slow = @($sysProbe | Where-Object { $_.ok -and $_.ms -gt 1500 })
if ($slow.Count -gt 0) {
    Add-Finding -Severity 'WARN' -Layer 'dns' -Code 'DNS_SLOW' `
        -Title 'DNS answers slower than 1.5s - every new connection pays this latency' `
        -Evidence (($slow | ForEach-Object { "$($_.name)=$($_.ms)ms" }) -join ' ') -Fix 'setdns'
}
if ($activeDns.Count -eq 0) {
    Add-Finding -Severity 'FAIL' -Layer 'dns' -Code 'NO_DNS_SERVER' `
        -Title 'No DNS server configured on any interface that is Up' `
        -Evidence (($dnsPerAdapter | ForEach-Object { "if$($_.ifindex)=$($_.status): $($_.servers -join ',')" }) -join ' | ') -Fix 'setdns'
}

# ---------------------------------------------------------------- 5. hosts file

$hostsPath = Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
$hosts = [ordered]@{
    path         = $hostsPath
    exists       = (Test-Path $hostsPath)
    size_bytes   = 0
    has_bom      = $false
    active_count = 0
    entries      = @()
    suspicious   = @()
}
if ($hosts.exists) {
    $hosts.size_bytes = (Get-Item $hostsPath).Length
    $raw = [IO.File]::ReadAllBytes($hostsPath)
    if ($raw.Length -ge 3 -and $raw[0] -eq 0xEF -and $raw[1] -eq 0xBB -and $raw[2] -eq 0xBF) { $hosts.has_bom = $true }
    $lines = ([IO.File]::ReadAllText($hostsPath)) -split "`r?`n"
    $sensitive = 'microsoft\.com|windowsupdate\.com|windows\.com|msftncsi\.com|msftconnecttest\.com|adobe\.com|google\.com|gstatic\.com|apple\.com|icloud\.com|baidu\.com|qq\.com|taobao\.com|alipay\.com|github\.com|steam|battle\.net|nvidia\.com'
    $ln = 0
    foreach ($line in $lines) {
        $ln++
        $t = $line.Trim()
        if (-not $t -or $t.StartsWith('#')) { continue }
        $t = ($t -split '#')[0].Trim()
        if (-not $t) { continue }
        $parts = @($t -split '\s+')
        $hosts.active_count++
        if ($hosts.entries.Count -lt 200) {
            $hosts.entries += [pscustomobject]@{ line = $ln; ip = $parts[0]; hosts = ($parts[1..($parts.Count - 1)] -join ' ') }
        }
        if ($parts.Count -gt 1) {
            $hostNames = $parts[1..($parts.Count - 1)] -join ' '
            $ipOk = $parts[0] -match '^(\d{1,3}\.){3}\d{1,3}$|^::1?$'
            if (-not $ipOk) {
                $hosts.suspicious += [pscustomobject]@{ line = $ln; reason = 'invalid IP field'; text = $t }
            }
            elseif ($hostNames -match $sensitive -and $parts[0] -notin @('127.0.0.1', '::1', '0.0.0.0')) {
                $hosts.suspicious += [pscustomobject]@{ line = $ln; reason = 'sensitive domain redirected to non-loopback'; text = $t }
            }
        }
    }
}
if ($hosts.suspicious.Count -gt 0) {
    Add-Finding -Severity 'WARN' -Layer 'hosts' -Code 'HOSTS_SUSPICIOUS' `
        -Title 'hosts contains suspicious redirects (activation cracks / killed updates / adware)' `
        -Evidence (($hosts.suspicious | ForEach-Object { "L$($_.line): $($_.text) [$($_.reason)]" }) -join ' | ') -Fix 'clearhosts'
}
elseif ($hosts.active_count -gt 0) {
    Add-Finding -Severity 'INFO' -Layer 'hosts' -Code 'HOSTS_ENTRIES' `
        -Title "hosts has $($hosts.active_count) active entries - confirm each is intentional (they override DNS silently)" `
        -Evidence (($hosts.entries | ForEach-Object { "L$($_.line): $($_.ip) $($_.hosts)" }) -join ' | ') -Fix ''
}
if ($hosts.exists -and $hosts.has_bom) {
    Add-Finding -Severity 'INFO' -Layer 'hosts' -Code 'HOSTS_BOM' `
        -Title 'hosts file starts with a UTF-8 BOM - some parsers drop the first entry' -Evidence $hostsPath -Fix 'clearhosts'
}

# ---------------------------------------------------------------- 6. winsock / LSP

$winsock = [ordered]@{
    catalog_groups = @()
    total_entries  = 0
    layered        = @()
    non_system_dll = @()
    namespace      = @()
}
$catRoot = 'HKLM:\SYSTEM\CurrentControlSet\Services\WinSock2\Parameters\Protocol_Catalog9'
$groups = @(Get-ChildItem -Path $catRoot -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -like 'Catalog_Entries*' })
$winsock.catalog_groups = @($groups | ForEach-Object { $_.PSChildName })
foreach ($g in $groups) {
    foreach ($e in (Get-ChildItem -Path $g.PSPath -ErrorAction SilentlyContinue)) {
        $props = Get-ItemProperty -Path $e.PSPath -ErrorAction SilentlyContinue
        $bytes = $props.PackedCatalogItem
        if (-not $bytes -or $bytes.Length -lt 368) { continue }
        $winsock.total_entries++
        $chainLen = [BitConverter]::ToInt32($bytes, 36)
        $proto = ''
        try {
            $proto = [Text.Encoding]::Unicode.GetString($bytes, 112, 256)
            $i0 = $proto.IndexOf([char]0)
            if ($i0 -ge 0) { $proto = $proto.Substring(0, $i0) }
        } catch { }
        if (-not $proto) { $proto = [string]$props.ProtocolName }
        if ($chainLen -gt 1) {
            $winsock.layered += [pscustomobject]@{ group = $g.PSChildName; entry = $e.PSChildName; chain_len = $chainLen; name = $proto }
        }
    }
}
# provider DLL paths: netsh text is locale-dependent, only ASCII paths inside it are trustworthy
$nsText = (& netsh winsock show catalog 2>$null) -join "`n"
if ($nsText) {
    $sysRoot = $env:SystemRoot
    foreach ($m in [regex]::Matches($nsText, '[A-Za-z]:\\[^\r\n]{4,240}?\.dll')) {
        $full = [Environment]::ExpandEnvironmentVariables($m.Value.Trim())
        if ($full -notlike "$sysRoot*") { $winsock.non_system_dll += $full }
    }
    $winsock.non_system_dll = @($winsock.non_system_dll | Sort-Object -Unique)
}
$winsock.namespace = @(Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Services\WinSock2\Parameters\NameSpace_Catalog5' -ErrorAction SilentlyContinue | ForEach-Object { $_.PSChildName })

if ($winsock.layered.Count -gt 0) {
    Add-Finding -Severity 'WARN' -Layer 'winsock' -Code 'LSP_PRESENT' `
        -Title "Layered Service Provider chain detected - $($winsock.layered.Count) layered entries (breaks sockets after the LSP's vendor updates/uninstalls)" `
        -Evidence (($winsock.layered | ForEach-Object { "$($_.name) (chainLen=$($_.chain_len))" }) -join ' | ') -Fix 'resetwinsock'
}
if ($winsock.non_system_dll.Count -gt 0) {
    Add-Finding -Severity 'WARN' -Layer 'winsock' -Code 'WINSOCK_3RD_PARTY' `
        -Title 'Third-party DLLs registered in the Winsock catalog (security suite / legacy VPN / adware)' `
        -Evidence ($winsock.non_system_dll -join ' | ') -Fix 'resetwinsock'
}
if ($winsock.layered.Count -eq 0 -and $winsock.non_system_dll.Count -eq 0) {
    Add-Finding -Severity 'PASS' -Layer 'winsock' -Code 'WINSOCK_CLEAN' `
        -Title "Winsock catalog clean: $($winsock.total_entries) entries, no LSP chain, no third-party DLL" -Evidence '' -Fix ''
}

# ---------------------------------------------------------------- 7. proxy

$proxy = [ordered]@{
    wininet   = $null
    winhttp   = $null
    env       = @()
    endpoints = @()
    tun       = @()
    listeners = @()
}
$ie = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue
$proxy.wininet = [pscustomobject]@{
    proxy_enable = $(if ($null -ne $ie.ProxyEnable) { [int]$ie.ProxyEnable } else { 0 })
    proxy_server = [string]$ie.ProxyServer
    proxy_bypass = [string]$ie.ProxyOverride
    auto_config  = [string]$ie.AutoConfigURL
    auto_detect  = $(if ($null -ne $ie.AutoDetect) { [int]$ie.AutoDetect } else { $null })
}

# WinHTTP from the binary blob (locale independent): flags at offset 8, then proxy/bypass/pac
$wh = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Internet Settings\Connections' -ErrorAction SilentlyContinue
$whFlags = $null; $whProxy = ''; $whBypass = ''; $whPac = ''
if ($wh -and $wh.WinHttpSettings) {
    $b = [byte[]]$wh.WinHttpSettings
    if ($b.Length -gt 12) {
        $whFlags = [BitConverter]::ToInt32($b, 8)
        $parts = ([Text.Encoding]::Default.GetString($b, 12, $b.Length - 12)).Split([char]0)
        if ($parts.Length -ge 1) { $whProxy = $parts[0] }
        if ($parts.Length -ge 2) { $whBypass = $parts[1] }
        if ($parts.Length -ge 3) { $whPac = $parts[2] }
    }
}
$whMode = @()
if ($null -ne $whFlags) {
    if ($whFlags -band 0x1) { $whMode += 'direct' }
    if ($whFlags -band 0x2) { $whMode += 'proxy' }
    if ($whFlags -band 0x4) { $whMode += 'pac' }
    if ($whFlags -band 0x8) { $whMode += 'autodetect' }
}
$proxy.winhttp = [pscustomobject]@{ flags = $whFlags; modes = ($whMode -join '+'); proxy = $whProxy; bypass = $whBypass; pac = $whPac }

foreach ($scope in @('User', 'Machine')) {
    $vars = [Environment]::GetEnvironmentVariables($scope)
    foreach ($k in $vars.Keys) {
        if ($k -match '^(HTTP_PROXY|HTTPS_PROXY|ALL_PROXY|NO_PROXY|http_proxy|https_proxy|all_proxy|no_proxy)$') {
            $proxy.env += [pscustomobject]@{ scope = $scope; name = $k; value = [string]$vars[$k] }
        }
    }
}

$endpointMap = @{}
function Add-ProxyEndpoint {
    param([string]$Raw, [string]$Source)
    if (-not $Raw) { return }
    foreach ($tok in ($Raw -split '[;,\s]+')) {
        if (-not $tok) { continue }
        $val = $tok
        if ($val -match '=') { $val = ($val -split '=', 2)[1] }
        $val = $val -replace '^(https?|socks5h?|socks4)://', ''
        $val = $val -replace '/.*$', ''
        if ($val -match '^\[?([^\]]+?)\]?:(\d{2,5})$') {
            $key = "$($matches[1]):$($matches[2])"
            if (-not $endpointMap.ContainsKey($key)) {
                $endpointMap[$key] = [pscustomobject]@{ host = $matches[1]; port = [int]$matches[2]; sources = @() }
            }
            $endpointMap[$key].sources += $Source
        }
    }
}
Add-ProxyEndpoint -Raw $proxy.wininet.proxy_server -Source 'wininet'
Add-ProxyEndpoint -Raw $whProxy -Source 'winhttp'
foreach ($e in $proxy.env) { Add-ProxyEndpoint -Raw $e.value -Source "env:$($e.scope)/$($e.name)" }

foreach ($key in $endpointMap.Keys) {
    $ep = $endpointMap[$key]
    $tcpOk = Test-TcpPort -TargetHost $ep.host -Port $ep.port -Milliseconds $TimeoutMs
    $connectOk = $null
    $connectReply = $null
    if ($tcpOk) {
        $client = New-Object System.Net.Sockets.TcpClient
        try {
            $iar = $client.BeginConnect($ep.host, $ep.port, $null, $null)
            if ($iar.AsyncWaitHandle.WaitOne($TimeoutMs, $false)) {
                $client.EndConnect($iar)
                $stream = $client.GetStream()
                $stream.ReadTimeout = $TimeoutMs
                $req = "CONNECT www.microsoft.com:443 HTTP/1.1`r`nHost: www.microsoft.com:443`r`nProxy-Connection: close`r`n`r`n"
                $buf = [Text.Encoding]::ASCII.GetBytes($req)
                $stream.Write($buf, 0, $buf.Length)
                $rb = New-Object 'byte[]' 256
                $read = $stream.Read($rb, 0, $rb.Length)
                if ($read -gt 0) {
                    $resp = [Text.Encoding]::ASCII.GetString($rb, 0, $read)
                    $connectOk = [bool]($resp -match '^HTTP/1\.[01] 200')
                    if (-not $connectOk) { $connectReply = ($resp -split "`r`n")[0] }
                } else { $connectOk = $false; $connectReply = 'no response to CONNECT' }
            }
        } catch { $connectOk = $false; $connectReply = $_.Exception.Message } finally { try { $client.Close() } catch { } }
    }
    $proxy.endpoints += [pscustomobject]@{
        host          = $ep.host
        port          = $ep.port
        sources       = (($ep.sources | Sort-Object -Unique) -join ',')
        tcp_open      = $tcpOk
        connect_ok    = $connectOk
        connect_reply = $connectReply
    }
}

$classicPorts = @(7890, 7891, 7897, 1080, 1081, 10808, 10809, 2080, 8080, 8888, 9090, 8317, 20171, 2801, 7892)
foreach ($lp in (Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue | Where-Object { $classicPorts -contains $_.LocalPort })) {
    $proxy.listeners += [pscustomobject]@{
        port    = $lp.LocalPort
        address = $lp.LocalAddress
        process = (Get-Process -Id $lp.OwningProcess -ErrorAction SilentlyContinue).ProcessName
    }
}
foreach ($na in (Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue)) {
    if ($na.InterfaceDescription -match 'TAP-Windows|Wintun|WireGuard|Mihomo|Clash|sing-box|Meta Tunnel|Tailscale|ZeroTier|Npcap') {
        $proxy.tun += [pscustomobject]@{ name = $na.Name; description = $na.InterfaceDescription; status = [string]$na.Status; ifindex = $na.ifIndex }
    }
}

$wininetOn = [bool]($proxy.wininet.proxy_enable -eq 1 -and $proxy.wininet.proxy_server)
$pacOn = [bool]$proxy.wininet.auto_config
$winhttpOn = [bool]($null -ne $whFlags -and ($whFlags -band 0x2) -and $whProxy)
$envProxyVars = @($proxy.env | Where-Object { $_.name -notmatch '^no_proxy$' })
$envOn = $envProxyVars.Count -gt 0

if ($wininetOn -or $pacOn) {
    Add-Finding -Severity 'INFO' -Layer 'proxy' -Code 'PROXY_WININET_ON' `
        -Title 'System proxy (WinINET) is ON - browsers and WinHTTP-aware apps route through it' `
        -Evidence "server=$($proxy.wininet.proxy_server) pac=$($proxy.wininet.auto_config) bypass=$($proxy.wininet.proxy_bypass)" -Fix ''
}
if ($winhttpOn) {
    Add-Finding -Severity 'INFO' -Layer 'proxy' -Code 'PROXY_WINHTTP_ON' `
        -Title 'WinHTTP proxy is ON - services / winget / Windows Update / some CLIs route through it too' `
        -Evidence "proxy=$whProxy bypass=$whBypass" -Fix ''
}
foreach ($ep in $proxy.endpoints) {
    if (-not $ep.tcp_open) {
        Add-Finding -Severity 'FAIL' -Layer 'proxy' -Code 'PROXY_DEAD' `
            -Title "Proxy $($ep.host):$($ep.port) is configured but nothing is listening - every proxied app hangs or fails instantly" `
            -Evidence "sources=$($ep.sources). Either the proxy client is not running, or it switched ports." -Fix 'resetproxy'
    }
    elseif ($ep.connect_ok -eq $false) {
        Add-Finding -Severity 'FAIL' -Layer 'proxy' -Code 'PROXY_CONNECT_DENIED' `
            -Title "Proxy $($ep.host):$($ep.port) accepts TCP but refuses CONNECT ($($ep.connect_reply))" `
            -Evidence "sources=$($ep.sources). Rule set / subscription / auth is dropping the traffic." -Fix 'resetproxy'
    }
}
if ($envOn -and -not ($wininetOn -or $pacOn -or $winhttpOn)) {
    Add-Finding -Severity 'WARN' -Layer 'proxy' -Code 'PROXY_ENV_ONLY' `
        -Title 'Proxy env vars set while system proxy is OFF - CLI tools proxy, browsers do not (split brain)' `
        -Evidence (($envProxyVars | ForEach-Object { "$($_.scope)/$($_.name)=$($_.value)" }) -join ' | ') -Fix ''
}
if (-not $wininetOn -and -not $pacOn -and -not $winhttpOn -and -not $envOn -and $proxy.listeners.Count -gt 0) {
    Add-Finding -Severity 'INFO' -Layer 'proxy' -Code 'PROXY_LISTENER_IDLE' `
        -Title 'Proxy client is listening but no OS layer points to it - only apps hard-coded to that port work' `
        -Evidence (($proxy.listeners | ForEach-Object { "$($_.port)($($_.process))" }) -join ', ') -Fix 'proxy-on'
}
if ($proxy.tun.Count -gt 0) {
    Add-Finding -Severity 'INFO' -Layer 'proxy' -Code 'TUN_PRESENT' `
        -Title 'TUN/virtual adapter present - global routing may be hijacked even with system proxy off' `
        -Evidence (($proxy.tun | ForEach-Object { "$($_.name)[$($_.status)] $($_.description)" }) -join ' | ') -Fix ''
}

# ---------------------------------------------------------------- 8. connectivity

$conn = [ordered]@{
    gateway          = $null
    gateway_ping     = $null
    tcp_probes       = @()
    ncsi             = $null
    tls              = $null
    profile_internet = @($profiles | ForEach-Object { "$($_.name):$($_.ipv4)" })
}
if (-not $NoConnectivity) {
    $firstRoute = @($defaultRoutes | Where-Object { $_.up } | Sort-Object ifmetric, metric | Select-Object -First 1)
    if ($firstRoute.Count -eq 0) { $firstRoute = @($defaultRoutes | Select-Object -First 1) }
    if ($firstRoute.Count -gt 0 -and $firstRoute[0].nexthop -notin @('0.0.0.0', '::')) {
        $conn.gateway = $firstRoute[0].nexthop
        $conn.gateway_ping = [bool](Test-Connection -ComputerName $conn.gateway -Count 2 -Quiet -ErrorAction SilentlyContinue)
    }

    foreach ($t in @(
            @{ host = '223.5.5.5'; port = 443; label = 'raw IP egress (AliDNS DoH)' }
            @{ host = 'www.baidu.com'; port = 443; label = 'DNS + TCP 443 (CN)' }
            @{ host = 'www.microsoft.com'; port = 443; label = 'DNS + TCP 443 (intl)' }
        )) {
        $conn.tcp_probes += [pscustomobject]@{
            target = "$($t.host):$($t.port)"
            label  = $t.label
            ok     = (Test-TcpPort -TargetHost $t.host -Port $t.port -Milliseconds $TimeoutMs)
        }
    }

    if ($conn.gateway_ping -eq $false) {
        Add-Finding -Severity 'FAIL' -Layer 'link' -Code 'GATEWAY_UNREACHABLE' `
            -Title "Default gateway $($conn.gateway) does not answer - cable / Wi-Fi / AP / VLAN problem, not a software problem" `
            -Evidence "routes: $(($defaultRoutes | ForEach-Object { "if$($_.ifindex) via $($_.nexthop) up=$($_.up)" }) -join ' | ')" -Fix 'restartadapter'
    }
    $probeOk = @($conn.tcp_probes | Where-Object { $_.ok })
    $rawEgress = @($conn.tcp_probes | Where-Object { $_.target -eq '223.5.5.5:443' })
    if ($probeOk.Count -eq 0) {
        Add-Finding -Severity 'FAIL' -Layer 'connectivity' -Code 'NO_EGRESS' `
            -Title 'No TCP egress to any test target - blocked before or at the default route' `
            -Evidence (($conn.tcp_probes | ForEach-Object { "$($_.target)=$($_.ok)" }) -join ' ') -Fix 'resetip'
    }
    elseif ($rawEgress.Count -gt 0 -and -not $rawEgress[0].ok -and $probeOk.Count -gt 0) {
        Add-Finding -Severity 'WARN' -Layer 'connectivity' -Code 'EGRESS_PARTIAL' `
            -Title 'Raw IP egress blocked while hostnames work (transparent proxy / filter on IP literals)' `
            -Evidence (($conn.tcp_probes | ForEach-Object { "$($_.target)=$($_.ok)" }) -join ' ') -Fix ''
    }
    elseif ($probeOk.Count -lt $conn.tcp_probes.Count) {
        Add-Finding -Severity 'WARN' -Layer 'connectivity' -Code 'EGRESS_FLAKY' `
            -Title 'Partial egress failure (selective blocking / poisoned DNS / flaky link)' `
            -Evidence (($conn.tcp_probes | ForEach-Object { "$($_.target)=$($_.ok)" }) -join ' ') -Fix ''
    }

    # NCSI: distinguishes "no internet" from captive portal / broken probe
    $ncsi = [ordered]@{ http_status = $null; body_ok = $null; error = '' }
    try {
        $resp = Invoke-WebRequest -Uri 'http://www.msftconnecttest.com/connecttest.txt' -UseBasicParsing -TimeoutSec ([math]::Max(3, [int]($TimeoutMs / 1000) * 2))
        $ncsi.http_status = [int]$resp.StatusCode
        $ncsi.body_ok = [bool]($resp.Content -match 'Microsoft Connect Test')
    } catch { $ncsi.error = $_.Exception.Message }
    $conn.ncsi = [pscustomobject]$ncsi
    if ($ncsi.body_ok -eq $false -and $ncsi.http_status -eq 200) {
        Add-Finding -Severity 'WARN' -Layer 'connectivity' -Code 'CAPTIVE_PORTAL' `
            -Title 'NCSI probe returns 200 with unexpected body - captive portal / DNS interception in front of the network' `
            -Evidence "status=$($ncsi.http_status) body_ok=$($ncsi.body_ok)" -Fix ''
    }

    if (-not $SkipTls) {
        $tls = [ordered]@{ host = 'www.baidu.com'; ok = $false; issuer = ''; subject = ''; chain_ok = $false; chain_status = ''; root = ''; not_after = ''; mitm = $false; error = '' }
        $client = New-Object System.Net.Sockets.TcpClient
        try {
            $iar = $client.BeginConnect('www.baidu.com', 443, $null, $null)
            if ($iar.AsyncWaitHandle.WaitOne($TimeoutMs, $false)) {
                $client.EndConnect($iar)
                $cb = [System.Net.Security.RemoteCertificateValidationCallback] { param($snd, $crt, $ch, $err) return $true }
                $ssl = New-Object System.Net.Security.SslStream -ArgumentList $client.GetStream(), $false, $cb
                $ssl.AuthenticateAsClient('www.baidu.com')
                $cert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 -ArgumentList @($ssl.RemoteCertificate)
                $tls.ok = $true
                $tls.issuer = $cert.Issuer
                $tls.subject = $cert.Subject
                $tls.not_after = $cert.NotAfter.ToString('s')
                $xchain = New-Object System.Security.Cryptography.X509Certificates.X509Chain
                $xchain.ChainPolicy.RevocationMode = 'NoCheck'
                $tls.chain_ok = $xchain.Build($cert)
                $tls.chain_status = (@($xchain.ChainStatus | ForEach-Object { $_.Status.ToString() }) -join ',')
                if ($xchain.ChainElements.Count -gt 0) {
                    $tls.root = $xchain.ChainElements[$xchain.ChainElements.Count - 1].Certificate.Subject
                }
                $intercept = 'Clash|mihomo|mitmproxy|Fiddler|Charles|Proxyman|Surge|Quantumult|Self-signed|DO_NOT_TRUST|Npcap|Zscaler|Fortinet|Kaspersky|ESET|Bitdefender|Avast|Sophos'
                if ($cert.Issuer -match $intercept -or (-not $tls.chain_ok)) {
                    $tls.mitm = $true
                    Add-Finding -Severity 'WARN' -Layer 'tls' -Code 'TLS_INTERCEPTED' `
                        -Title 'HTTPS chain for www.baidu.com is not trusted locally - traffic is intercepted and the root CA is missing for this profile' `
                        -Evidence "issuer=$($tls.issuer) chain_ok=$($tls.chain_ok) status=$($tls.chain_status) root=$($tls.root)" -Fix ''
                }
                try { $ssl.Dispose() } catch { }
            }
        } catch { $tls.error = $_.Exception.Message } finally { try { $client.Close() } catch { } }
        $conn.tls = [pscustomobject]$tls
    }
}

# ---------------------------------------------------------------- report

$report = [ordered]@{
    meta     = [pscustomobject]$sys
    findings = @($script:Findings)
    top_actions = @($script:Findings | Sort-Object @{ Expression = { @{ 'FAIL' = 0; 'WARN' = 1; 'INFO' = 2; 'PASS' = 3 }[$_.severity] } } |
        Where-Object { $_.fix } | ForEach-Object { $_.fix } | Select-Object -Unique)
    layers   = [ordered]@{
        adapters       = $adapters
        adapter_state  = $netAdapterState
        default_routes = $defaultRoutes
        profiles       = $profiles
        wlan_profiles  = $wlanProfiles
        services       = $services
        firewall       = $fw
        dns            = [pscustomobject]@{
            per_adapter = $dnsPerAdapter
            nrpt        = $nrpt
            cache_count = $dnsCacheCount
            probes      = $dnsSuite
        }
        hosts          = [pscustomobject]$hosts
        winsock        = [pscustomobject]$winsock
        proxy          = [pscustomobject]$proxy
        connectivity   = [pscustomobject]$conn
    }
}

if (-not (Test-Path $OutDir)) { $null = New-Item -ItemType Directory -Path $OutDir -Force }
$jsonPath = Join-Path $OutDir ("triage-{0}.json" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
[IO.File]::WriteAllText($jsonPath, (ConvertTo-AsciiJson -Object $report -Depth 10), (New-Object Text.UTF8Encoding($false)))

# ---------------------------------------------------------------- console summary

$order = @{ 'FAIL' = 0; 'WARN' = 1; 'INFO' = 2; 'PASS' = 3 }
$out = New-Object System.Collections.ArrayList
$null = $out.Add("=== NET TRIAGE  $($sys.hostname)  $($sys.collected_at)  elevated=$($sys.is_admin) ===")
$null = $out.Add("LAYERS   adapters=$($adapters.Count)  dns_servers=$(($activeDns | ForEach-Object { $_.servers } | Sort-Object -Unique) -join ',')  hosts=$($hosts.active_count)  lsp=$($winsock.layered.Count)  winsock3rd=$($winsock.non_system_dll.Count)  proxy_wininet=$($proxy.wininet.proxy_enable)  proxy_winhttp=$whMode  env_proxy=$($envProxyVars.Count)  tun=$($proxy.tun.Count)")
$null = $out.Add("LINKS    gateway=$($conn.gateway) ping=$($conn.gateway_ping)  " + (($conn.tcp_probes | ForEach-Object { "$($_.target)=$($_.ok)" }) -join '  ') + "  ncsi=$($conn.ncsi.http_status)/$($conn.ncsi.body_ok)")
$null = $out.Add('---- findings ----')
foreach ($f in ($script:Findings | Sort-Object @{ Expression = { $order[$_.severity] } })) {
    if ($f.severity -eq 'PASS') { continue }
    $null = $out.Add(("[{0}] {1,-9} {2}" -f $f.severity, $f.layer, $f.title))
    if ($f.evidence) { $null = $out.Add("           " + $f.evidence) }
    if ($f.fix) { $null = $out.Add("           fix: " + $f.fix) }
}
$null = $out.Add('---- summary ----')
$null = $out.Add("SUMMARY  " + (($script:Findings | Group-Object severity | Sort-Object @{ Expression = { $order[$_.Name] } } | ForEach-Object { "$($_.Name)=$($_.Count)" }) -join '  '))
$null = $out.Add("ACTIONS  " + ($report.top_actions -join ' -> '))
$null = $out.Add("JSON     " + $jsonPath)
Write-Output ($out -join [Environment]::NewLine)
