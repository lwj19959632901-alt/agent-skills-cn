<#
.SYNOPSIS
    Apply one targeted repair for a finding produced by Invoke-NetTriage.ps1.

.DESCRIPTION
    Contract for every fix:
      1. dry-run by default - prints the exact operations, changes nothing
      2. -Yes applies; a plain-text backup is written first to
         %LOCALAPPDATA%\net-triage\backups\<timestamp>
      3. reports per-step status and whether a reboot is required
      4. touches only the named layer (no sledgehammer "reset everything")

    Fix ids:
      flushdns        clear resolver cache, then re-resolve a probe domain
      setdns          set explicit DNS servers on the target adapter(s)
      renewdhcp       renew the DHCP lease (-Full also releases first)
      clearhosts      back up hosts, then write the default stub
      resetwinsock    reset Winsock catalog (drops LSP / third-party providers)   [reboot]
      resetip         reset TCP/IP stack to defaults                              [reboot]
      resetproxy      system proxy + WinHTTP proxy OFF (-ClearEnv also drops env vars)
      proxy-on        point the system proxy at a live local proxy (-ProxyServer)
      restartadapter  disable + enable the named adapter (-Adapter required)
      restartdns      restart Dnscache, start NlaSvc, flush cache
      flusharp        clear the ARP cache

.PARAMETER Fix
    Comma or space separated fix ids, applied in order.

.PARAMETER Adapter
    Interface alias, e.g. WLAN. Required by restartadapter; narrows setdns/renewdhcp.

.PARAMETER DnsServers
    Servers for setdns. Default: 223.5.5.5, 119.29.29.29

.PARAMETER Yes
    Apply for real. Without it everything is a dry run.

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File Repair-NetIssue.ps1 -Fix flushdns,renewdhcp -Yes
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Fix,
    [string]$Adapter,
    [string]$DnsServers = '223.5.5.5,119.29.29.29',
    [string]$ProxyServer = '127.0.0.1:7890',
    [switch]$Full,
    [switch]$ClearEnv,
    [string]$BackupRoot = (Join-Path $env:LOCALAPPDATA 'net-triage\backups'),
    [switch]$Yes
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

# -File does not split commas: accept "a,b,c" - and $Fix is [string], so parse into a new variable
$allowed = @('flushdns', 'setdns', 'renewdhcp', 'clearhosts', 'resetwinsock', 'resetip', 'resetproxy', 'proxy-on', 'restartadapter', 'restartdns', 'flusharp')
$fixList = @($Fix -split '[,;\s]+' | Where-Object { $_ } | ForEach-Object { $_.Trim().ToLower() })
$unknown = @($fixList | Where-Object { $allowed -notcontains $_ })
if ($unknown.Count -gt 0) {
    Write-Output ("UNKNOWN FIX: " + ($unknown -join ', '))
    Write-Output ("ALLOWED: " + ($allowed -join ', '))
    exit 1
}
$dnsList = @($DnsServers -split '[,;\s]+' | Where-Object { $_ })

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$backupDir = Join-Path $BackupRoot $stamp
$results = New-Object System.Collections.ArrayList
$rebootRequired = $false
$adminNeeded = @('setdns', 'renewdhcp', 'clearhosts', 'resetwinsock', 'resetip', 'resetproxy', 'proxy-on', 'restartadapter', 'restartdns', 'flusharp')
$rebootFixes = @('resetwinsock', 'resetip')

function Add-Result {
    param([string]$FixId, [string]$Step, [string]$Status, [string]$Detail)
    $null = $results.Add([pscustomobject]@{ fix = $FixId; step = $Step; status = $Status; detail = $Detail })
    Write-Output ("  [{0,-4}] {1}: {2}" -f $Status, $Step, $Detail)
}

function Save-Text {
    param([string]$Name, [string]$Content)
    if (-not (Test-Path $backupDir)) { $null = New-Item -ItemType Directory -Path $backupDir -Force }
    $path = Join-Path $backupDir $Name
    [IO.File]::WriteAllText($path, $Content, (New-Object Text.UTF8Encoding($false)))
    Write-Output ("  [BKUP] $path")
}

# dump a registry key's values as text (no reg.exe dependency - it is often blocked/AV-flagged)
function Save-RegKey {
    param([string]$Path, [string]$Name)
    $dump = New-Object System.Collections.ArrayList
    $null = $dump.Add("key: $Path")
    $props = Get-ItemProperty -Path $Path -ErrorAction SilentlyContinue
    if ($props) {
        foreach ($p in $props.PSObject.Properties) {
            if ($p.Name -like 'PS*') { continue }
            $v = $p.Value
            if ($v -is [byte[]]) { $v = 'byte[' + $v.Length + '] ' + (($v | Select-Object -First 64 | ForEach-Object { $_.ToString('x2') }) -join '') }
            $null = $dump.Add("$($p.Name) = $v")
        }
    }
    Save-Text $Name ($dump -join "`r`n")
}

function Invoke-Native {
    param([string]$Exe, [string[]]$Arguments)
    try {
        $out = & $Exe @Arguments 2>&1
        return [pscustomobject]@{ code = $LASTEXITCODE; out = (($out | Out-String).Trim()) }
    } catch {
        return [pscustomobject]@{ code = -1; out = $_.Exception.Message }
    }
}

# adapters a fix should touch: Up, has IPv4, not a virtual TUN
function Get-TargetAdapters {
    $candidates = @()
    foreach ($a in (Get-NetIPConfiguration -ErrorAction SilentlyContinue)) {
        if (-not $a.IPv4Address) { continue }
        if ($a.NetAdapter -and $a.NetAdapter.Status -ne 'Up') { continue }
        $candidates += [pscustomobject]@{ alias = $a.InterfaceAlias; ifindex = $a.InterfaceIndex; desc = $a.InterfaceDescription }
    }
    if ($Adapter) { return @($candidates | Where-Object { $_.alias -eq $Adapter }) }
    return @($candidates | Where-Object { $_.desc -notmatch 'TAP|TUN|Wintun|WireGuard|Meta Tunnel|Loopback|Hyper-V|VMware|VirtualBox' })
}

Write-Output ("=== NET REPAIR  mode={0}  elevated={1}  {2} ===" -f $(if ($Yes) { 'APPLY' } else { 'DRY-RUN (add -Yes to apply)' }), $isAdmin, (Get-Date -Format s))

foreach ($fixId in $fixList) {
    Write-Output ("---- " + $fixId + " ----")
    if ($Yes -and ($adminNeeded -contains $fixId) -and -not $isAdmin) {
        Add-Result $fixId 'admin check' 'FAIL' 'elevation required - relaunch PowerShell as Administrator'
        continue
    }
    if ($rebootFixes -contains $fixId) { $rebootRequired = $true }

    switch ($fixId) {

        'flushdns' {
            if (-not $Yes) { Add-Result $fixId 'plan' 'DRY' 'Clear-DnsClientCache ; ipconfig /flushdns ; re-resolve www.microsoft.com'; break }
            try { Clear-DnsClientCache -ErrorAction Stop; Add-Result $fixId 'Clear-DnsClientCache' 'OK' '' } catch { Add-Result $fixId 'Clear-DnsClientCache' 'FAIL' $_.Exception.Message }
            $r = Invoke-Native 'ipconfig' @('/flushdns')
            Add-Result $fixId 'ipconfig /flushdns' $(if ($r.code -eq 0) { 'OK' } else { 'WARN' }) ($r.out -split "`r?`n" | Select-Object -Last 1)
            $probe = @((Resolve-DnsName -Name 'www.microsoft.com' -Type A -DnsOnly -QuickTimeout -ErrorAction SilentlyContinue) | Where-Object { $_.IPAddress } | ForEach-Object { $_.IPAddress })
            Add-Result $fixId 'verify resolve' $(if ($probe.Count -gt 0) { 'OK' } else { 'FAIL' }) "www.microsoft.com -> $($probe -join ',')"
        }

        'setdns' {
            $targets = @(Get-TargetAdapters)
            if ($targets.Count -eq 0) { Add-Result $fixId 'select adapter' 'FAIL' "no Up non-virtual adapter matched (pass -Adapter '<alias>')"; break }
            foreach ($t in $targets) {
                $current = @((Get-DnsClientServerAddress -InterfaceIndex $t.ifindex -AddressFamily IPv4).ServerAddresses)
                if (-not $Yes) { Add-Result $fixId "plan $($t.alias)" 'DRY' "set DNS to $($dnsList -join ',') (was $(if ($current.Count) { $current -join ',' } else { 'empty' })) on ifindex $($t.ifindex)"; continue }
                Save-Text ("dns-$($t.alias)-$stamp.txt") ("ifindex=$($t.ifindex) alias=$($t.alias) previous=$($current -join ',')")
                try {
                    Set-DnsClientServerAddress -InterfaceIndex $t.ifindex -ServerAddresses $dnsList -ErrorAction Stop
                    $after = @((Get-DnsClientServerAddress -InterfaceIndex $t.ifindex -AddressFamily IPv4).ServerAddresses)
                    $probe = @((Resolve-DnsName -Name 'www.microsoft.com' -Server $dnsList[0] -Type A -DnsOnly -QuickTimeout -ErrorAction SilentlyContinue) | Where-Object { $_.IPAddress } | ForEach-Object { $_.IPAddress })
                    Add-Result $fixId "apply $($t.alias)" $(if ($after.Count -gt 0) { 'OK' } else { 'FAIL' }) "$($current -join ',') -> $($after -join ',') ; resolve=$(if ($probe.Count) { 'ok' } else { 'failed' })"
                } catch { Add-Result $fixId "apply $($t.alias)" 'FAIL' $_.Exception.Message }
            }
            if ($Yes) { $null = Invoke-Native 'ipconfig' @('/flushdns') }
        }

        'renewdhcp' {
            $targets = @(Get-TargetAdapters)
            $scope = if ($targets.Count) { ($targets | ForEach-Object { $_.alias }) -join ',' } else { '(all adapters)' }
            if (-not $Yes) {
                Add-Result $fixId 'plan' 'DRY' ("{0} {1}   [adapter: {2}]" -f $(if ($Full) { 'ipconfig /release then /renew' } else { 'ipconfig /renew' }), '', $scope)
                break
            }
            Save-Text ("ipconfig-before-$stamp.txt") ((& ipconfig /all | Out-String))
            foreach ($t in $targets) {
                if ($Full) { $null = Invoke-Native 'ipconfig' @('/release', $t.alias) }
                $r = Invoke-Native 'ipconfig' @('/renew', $t.alias)
                $last = ($r.out -split "`r?`n" | Where-Object { $_ -match '\d+\.\d+\.\d+\.\d+' } | Select-Object -Last 1)
                Add-Result $fixId "renew $($t.alias)" $(if ($r.code -eq 0) { 'OK' } else { 'FAIL' }) $last
            }
            foreach ($t in $targets) {
                $cfg = Get-NetIPConfiguration -InterfaceIndex $t.ifindex -ErrorAction SilentlyContinue
                $ip = @($cfg.IPv4Address.IPAddress) -join ','
                Add-Result $fixId "verify $($t.alias)" $(if ($ip -and $ip -notmatch '^169\.254') { 'OK' } elseif ($ip) { 'FAIL' } else { 'WARN' }) "ip=$ip gw=$(@($cfg.IPv4DefaultGateway.NextHop) -join ',')"
            }
        }

        'clearhosts' {
            $hostsPath = Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
            $lines = @()
            if (Test-Path $hostsPath) { $lines = @([IO.File]::ReadAllLines($hostsPath) | Where-Object { $_.Trim() -and -not $_.Trim().StartsWith('#') }) }
            if (-not $Yes) { Add-Result $fixId 'plan' 'DRY' "$($lines.Count) active entries will be backed up then removed: $(($lines | Select-Object -First 5) -join ' / ')"; break }
            $bk = Join-Path $backupDir "hosts-$stamp.bak"
            if (-not (Test-Path $backupDir)) { $null = New-Item -ItemType Directory -Path $backupDir -Force }
            Copy-Item -Path $hostsPath -Destination $bk -Force -ErrorAction SilentlyContinue
            Add-Result $fixId 'backup' 'OK' $bk
            $stub = @(
                '# Copyright (c) 1993-2009 Microsoft Corp.',
                '#',
                '# localhost name resolution is handled within DNS itself.',
                '#    127.0.0.1       localhost',
                '#    ::1             localhost'
            ) -join "`r`n"
            try {
                [IO.File]::WriteAllText($hostsPath, $stub + "`r`n", (New-Object Text.ASCIIEncoding))
                $active = @([IO.File]::ReadAllLines($hostsPath) | Where-Object { $_.Trim() -and -not $_.Trim().StartsWith('#') }).Count
                Add-Result $fixId 'reset to stub' $(if ($active -eq 0) { 'OK' } else { 'FAIL' }) "active entries now=$active"
            } catch { Add-Result $fixId 'reset to stub' 'FAIL' $_.Exception.Message }
        }

        'resetwinsock' {
            $lst = $winsockBefore = (& netsh winsock show catalog 2>$null)
            $lspCount = 0
            $catRoot = 'HKLM:\SYSTEM\CurrentControlSet\Services\WinSock2\Parameters\Protocol_Catalog9'
            foreach ($g in @(Get-ChildItem $catRoot -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -like 'Catalog_Entries*' })) {
                foreach ($e in (Get-ChildItem $g.PSPath -ErrorAction SilentlyContinue)) {
                    $b = (Get-ItemProperty $e.PSPath -ErrorAction SilentlyContinue).PackedCatalogItem
                    if ($b -and $b.Length -ge 368 -and ([BitConverter]::ToInt32($b, 36)) -gt 1) { $lspCount++ }
                }
            }
            if (-not $Yes) { Add-Result $fixId 'plan' 'DRY' "netsh winsock reset catalog  [layered entries found: $lspCount; reboot required; reinstall VPN/proxy LSP afterwards]"; break }
            Save-Text ("winsock-before-$stamp.txt") (($lst | Out-String))
            Save-RegKey 'HKLM:\SYSTEM\CurrentControlSet\Services\WinSock2\Parameters\Protocol_Catalog9' "winsock-catalog-before-$stamp.txt"
            $r = Invoke-Native 'netsh' @('winsock', 'reset', 'catalog')
            Add-Result $fixId 'netsh winsock reset catalog' $(if ($r.code -eq 0) { 'OK' } else { 'FAIL' }) $r.out
            Add-Result $fixId 'reboot' 'TODO' 'restart Windows before judging the result'
        }

        'resetip' {
            if (-not $Yes) { Add-Result $fixId 'plan' 'DRY' 'netsh int ip reset -> %TEMP%\ip-reset.log ; ipconfig /flushdns  [reboot required; static IPs may be lost]'; break }
            Save-Text ("ipconfig-before-$stamp.txt") ((& ipconfig /all | Out-String))
            Save-Text ("route-before-$stamp.txt") ((& route print | Out-String))
            $log = Join-Path $env:TEMP 'ip-reset.log'
            $r = Invoke-Native 'netsh' @('int', 'ip', 'reset', $log)
            Add-Result $fixId 'netsh int ip reset' $(if ($r.code -eq 0) { 'OK' } else { 'FAIL' }) $log
            $null = Invoke-Native 'ipconfig' @('/flushdns')
            Add-Result $fixId 'reboot' 'TODO' 'restart Windows, then renew the DHCP lease'
        }

        'resetproxy' {
            $ieKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
            $connKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Internet Settings\Connections'
            $before = Get-ItemProperty -Path $ieKey -ErrorAction SilentlyContinue
            $envBefore = ([Environment]::GetEnvironmentVariables('Process').GetEnumerator() | Where-Object { $_.Key -match '(?i)proxy' } | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join "`r`n"
            if (-not $Yes) { Add-Result $fixId 'plan' 'DRY' "ProxyEnable=0, drop ProxyServer/AutoConfigURL, netsh winhttp reset proxy$(if ($ClearEnv) { ', delete user proxy env vars' } else { '' })  [current: enable=$($before.ProxyEnable) server=$($before.ProxyServer) pac=$($before.AutoConfigURL)]"; break }
            Save-Text ("internet-settings-before-$stamp.txt") ("ProxyEnable=$($before.ProxyEnable)`r`nProxyServer=$($before.ProxyServer)`r`nProxyOverride=$($before.ProxyOverride)`r`nAutoConfigURL=$($before.AutoConfigURL)`r`nAutoDetect=$($before.AutoDetect)")
            Save-RegKey $ieKey "wininet-before-$stamp.txt"
            Save-RegKey $connKey "winhttp-before-$stamp.txt"
            Save-Text ("env-proxy-before-$stamp.txt") $envBefore
            Set-ItemProperty -Path $ieKey -Name 'ProxyEnable' -Value 0 -Type DWord
            Remove-ItemProperty -Path $ieKey -Name 'ProxyServer' -ErrorAction SilentlyContinue
            Remove-ItemProperty -Path $ieKey -Name 'AutoConfigURL' -ErrorAction SilentlyContinue
            Set-ItemProperty -Path $ieKey -Name 'AutoDetect' -Value 0 -Type DWord -ErrorAction SilentlyContinue
            $after = Get-ItemProperty -Path $ieKey
            Add-Result $fixId 'wininet off' $(if ($after.ProxyEnable -eq 0) { 'OK' } else { 'FAIL' }) "enable=$($after.ProxyEnable) server='$($after.ProxyServer)' pac='$($after.AutoConfigURL)'"
            $wh = Invoke-Native 'netsh' @('winhttp', 'reset', 'proxy')
            Add-Result $fixId 'netsh winhttp reset proxy' $(if ($wh.code -eq 0) { 'OK' } else { 'WARN' }) $wh.out
            if ($ClearEnv) {
                foreach ($n in @('HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'http_proxy', 'https_proxy', 'all_proxy')) {
                    foreach ($scope in @('User', 'Machine')) {
                        try {
                            if ([Environment]::GetEnvironmentVariable($n, $scope)) {
                                [Environment]::SetEnvironmentVariable($n, $null, $scope)
                                Add-Result $fixId "env clear $scope/$n" 'OK' ''
                            }
                        } catch { Add-Result $fixId "env clear $scope/$n" 'FAIL' $_.Exception.Message }
                    }
                }
            }
            Add-Result $fixId 'note' 'TODO' 'apps already running keep the cached proxy until restarted'
        }

        'proxy-on' {
            $ieKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
            $parts = $ProxyServer -split ':'
            $pHost = $parts[0]
            $pPort = [int]$parts[-1]
            $reachable = $false
            $c = New-Object System.Net.Sockets.TcpClient
            try {
                $iar = $c.BeginConnect($pHost, $pPort, $null, $null)
                $reachable = $iar.AsyncWaitHandle.WaitOne(2000, $false)
                if ($reachable) { $c.EndConnect($iar) }
            } catch { $reachable = $false } finally { try { $c.Close() } catch { } }
            if (-not $reachable) { Add-Result $fixId 'precheck' 'FAIL' "$ProxyServer is not accepting TCP - start the proxy client first"; break }
            $bypass = 'localhost;127.*;10.*;172.16.*;172.17.*;172.18.*;172.19.*;172.20.*;172.21.*;172.22.*;172.23.*;172.24.*;172.25.*;172.26.*;172.27.*;172.28.*;172.29.*;172.30.*;172.31.*;192.168.*;<local>'
            if (-not $Yes) { Add-Result $fixId 'plan' 'DRY' "ProxyEnable=1 ProxyServer=$ProxyServer + LAN bypass"; break }
            Set-ItemProperty -Path $ieKey -Name 'ProxyEnable' -Value 1 -Type DWord
            Set-ItemProperty -Path $ieKey -Name 'ProxyServer' -Value $ProxyServer -Type String
            Set-ItemProperty -Path $ieKey -Name 'ProxyOverride' -Value $bypass -Type String
            Remove-ItemProperty -Path $ieKey -Name 'AutoConfigURL' -ErrorAction SilentlyContinue
            $after = Get-ItemProperty -Path $ieKey
            Add-Result $fixId 'wininet on' $(if ($after.ProxyEnable -eq 1 -and $after.ProxyServer -eq $ProxyServer) { 'OK' } else { 'FAIL' }) "server=$($after.ProxyServer)"
        }

        'restartadapter' {
            if (-not $Adapter) { Add-Result $fixId 'select adapter' 'FAIL' "restartadapter needs -Adapter '<alias>'"; break }
            $na = Get-NetAdapter -Name $Adapter -ErrorAction SilentlyContinue
            if (-not $na) { Add-Result $fixId 'select adapter' 'FAIL' "adapter '$Adapter' not found"; break }
            if (-not $Yes) { Add-Result $fixId 'plan' 'DRY' "Disable-NetAdapter '$Adapter' -> 3s -> Enable-NetAdapter '$Adapter' (current: $($na.Status))"; break }
            Disable-NetAdapter -Name $Adapter -Confirm:$false -ErrorAction SilentlyContinue
            Start-Sleep -Seconds 3
            Enable-NetAdapter -Name $Adapter -Confirm:$false -ErrorAction SilentlyContinue
            Start-Sleep -Seconds 5
            $after = Get-NetAdapter -Name $Adapter
            Add-Result $fixId 'cycle' $(if ($after.Status -eq 'Up') { 'OK' } else { 'WARN' }) "status=$($after.Status)"
        }

        'restartdns' {
            if (-not $Yes) { Add-Result $fixId 'plan' 'DRY' 'Restart-Service Dnscache -Force ; Start-Service NlaSvc ; ipconfig /flushdns'; break }
            try { Restart-Service -Name 'Dnscache' -Force -ErrorAction Stop; Add-Result $fixId 'restart Dnscache' 'OK' '' } catch { Add-Result $fixId 'restart Dnscache' 'FAIL' $_.Exception.Message }
            $nla = Get-Service -Name 'NlaSvc'
            if ($nla.Status -ne 'Running') {
                try { Start-Service -Name 'NlaSvc' -ErrorAction Stop; Add-Result $fixId 'start NlaSvc' 'OK' '' } catch { Add-Result $fixId 'start NlaSvc' 'WARN' $_.Exception.Message }
            }
            $null = Invoke-Native 'ipconfig' @('/flushdns')
            $ok = @((Resolve-DnsName -Name 'www.microsoft.com' -Type A -DnsOnly -QuickTimeout -ErrorAction SilentlyContinue) | Where-Object { $_.IPAddress }).Count -gt 0
            Add-Result $fixId 'verify resolve' $(if ($ok) { 'OK' } else { 'FAIL' }) ''
        }

        'flusharp' {
            if (-not $Yes) { Add-Result $fixId 'plan' 'DRY' 'netsh interface ip delete arpcache'; break }
            $r = Invoke-Native 'netsh' @('interface', 'ip', 'delete', 'arpcache')
            Add-Result $fixId 'delete arpcache' $(if ($r.code -eq 0) { 'OK' } else { 'WARN' }) $r.out
        }
    }
}

$failed = @($results | Where-Object { $_.status -eq 'FAIL' })
$summary = [ordered]@{
    mode            = $(if ($Yes) { 'apply' } else { 'dry-run' })
    elevated        = $isAdmin
    fixes           = @($fixList)
    backup_dir      = $(if (Test-Path $backupDir) { $backupDir } else { $null })
    steps_ok        = @($results | Where-Object { $_.status -eq 'OK' }).Count
    steps_failed    = $failed.Count
    reboot_required = $rebootRequired
    failed_steps    = @($failed | ForEach-Object { "$($_.fix)/$($_.step): $($_.detail)" })
}

Write-Output '---- repair summary ----'
Write-Output ($summary | ConvertTo-Json -Depth 4 -Compress)
if ($rebootRequired) { Write-Output 'REBOOT REQUIRED before re-testing.' }
Write-Output ('NEXT: re-run Invoke-NetTriage.ps1 and compare findings.')
if ($failed.Count -gt 0) { exit 2 }
if ($Yes -and (@($adminNeeded | Where-Object { $fixList -contains $_ }).Count -gt 0) -and -not $isAdmin) { exit 3 }
exit 0
