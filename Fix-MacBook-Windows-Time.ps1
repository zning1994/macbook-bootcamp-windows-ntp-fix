#Requires -Version 5.1
<#
  MacBook / Boot Camp Windows Time Repair
  For personal, non-domain-joined Windows 10/11 on Intel MacBook.

  Modes:
    Repair     - cross-check public NTP servers; repair large clock errors;
                 configure/start W32Time and verify synchronization.
    Install    - register a SYSTEM-level task to run after each Windows boot.
    Uninstall  - remove only the task; leave NTP configuration and logs intact.

  Only public NTP addresses listed by their operators are used.
  Does NOT delete service triggers, disable security controls, adjust RTC registry
  behavior, or relax W32Time's maximum phase correction limits.
#>
param(
    [ValidateSet('Repair', 'Install', 'Uninstall')]
    [string]$Mode = 'Repair',
    [switch]$FromTask
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$TaskName = 'MacBookTimeFix-AtStartup'
$AppDir = Join-Path $env:ProgramData 'MacBookTimeFix'
$InstalledScript = Join-Path $AppDir 'Fix-MacBook-Windows-Time.ps1'
$LogFile = Join-Path $AppDir 'MacBookTimeFix.log'
$exitCode = 0
$transcriptStarted = $false

# Self-elevate for a normal double-click. A scheduled task runs as SYSTEM.
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    if ($FromTask) { throw 'Scheduled task must run with administrator privileges.' }
    try {
        Write-Host '[INFO] Windows administrator approval required (UAC)...' -ForegroundColor Cyan
        $arguments = '-NoLogo -NoProfile -ExecutionPolicy Bypass -File "{0}" -Mode {1}' -f $PSCommandPath, $Mode
        Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments -Verb RunAs | Out-Null
    } catch {
        Write-Host ('[ERROR] Unable to elevate: ' + $_.Exception.Message) -ForegroundColor Red
        Read-Host 'Press ENTER to close'
    }
    return
}

New-Item -Path $AppDir -ItemType Directory -Force | Out-Null
try {
    Start-Transcript -Path $LogFile -Append -ErrorAction Stop | Out-Null
    $transcriptStarted = $true
} catch {
    Write-Warning ('Unable to write transcript: ' + $_.Exception.Message)
}

function Get-NtpSample {
    param(
        [Parameter(Mandatory=$true)][string]$HostName,
        [Parameter(Mandatory=$true)][string]$Provider
    )
    # Use IPv4: supported by all of the listed mainland China public servers.
    $addresses = [System.Net.Dns]::GetHostAddresses($HostName)
    $ip = $addresses | Where-Object {
        $_.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork
    } | Select-Object -First 1
    if (-not $ip) { throw ('No IPv4 address for ' + $HostName) }

    $udp = [System.Net.Sockets.UdpClient]::new([System.Net.Sockets.AddressFamily]::InterNetwork)
    try {
        $udp.Client.ReceiveTimeout = 2500
        $udp.Client.SendTimeout = 2500
        $endpoint = [System.Net.IPEndPoint]::new($ip, 123)
        $request = New-Object byte[] 48
        $request[0] = 0x23  # LI=0, VN=4, mode=3 (client)

        # Put an unpredictable nonce in the transmit field. Per NTP, the server
        # echoes this field as the originate timestamp. This is a basic response
        # correlation check, NOT cryptographic NTP authentication.
        $nonce = New-Object byte[] 8
        $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
        try { $rng.GetBytes($nonce) } finally { $rng.Dispose() }
        [Array]::Copy($nonce, 0, $request, 40, 8)

        $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
        [void]$udp.Send($request, $request.Length, $endpoint)
        $remote = [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Any, 0)
        $response = $udp.Receive([ref]$remote)
        $stopwatch.Stop()
        $clockAtReceive = [DateTime]::UtcNow

        if ($remote.Address.ToString() -ne $ip.ToString() -or $remote.Port -ne 123) {
            throw 'NTP response endpoint mismatch.'
        }
        if ($response.Length -lt 48) { throw 'NTP reply shorter than 48 bytes.' }
        $leap = ($response[0] -shr 6) -band 3
        $mode = $response[0] -band 7
        $stratum = [int]$response[1]
        if ($leap -eq 3 -or $mode -ne 4 -or $stratum -lt 1 -or $stratum -gt 15) {
            throw ('Unusable NTP response (leap={0}, mode={1}, stratum={2}).' -f $leap, $mode, $stratum)
        }
        for ($i = 0; $i -lt 8; $i++) {
            if ($response[24 + $i] -ne $nonce[$i]) {
                throw 'NTP originate field did not echo the request nonce.'
            }
        }
        [double]$seconds = 0
        [double]$fraction = 0
        for ($i = 40; $i -le 43; $i++) { $seconds = $seconds * 256 + [double]$response[$i] }
        for ($i = 44; $i -le 47; $i++) { $fraction = $fraction * 256 + [double]$response[$i] }
        $ntpEpoch = [DateTime]::SpecifyKind([datetime]'1900-01-01', [DateTimeKind]::Utc)
        $serverUtc = $ntpEpoch.AddSeconds($seconds + $fraction / 4294967296.0)
        # Allow NTP seconds field wrap in 2036 without trusting the broken RTC.
        if ($serverUtc.Year -lt 2025) { $serverUtc = $serverUtc.AddSeconds(4294967296.0) }
        if ($serverUtc.Year -lt 2025 -or $serverUtc.Year -gt 2050) {
            throw ('Implausible NTP date: ' + $serverUtc.ToString('o'))
        }
        if ($stopwatch.Elapsed.TotalMilliseconds -gt 3000) { throw 'Response timed out.' }

        # Approximate server UTC at the point of reception. Typical uncertainty
        # is bounded by network asymmetry. It is sufficient for RTC recovery.
        $referenceUtc = $serverUtc.AddMilliseconds($stopwatch.Elapsed.TotalMilliseconds / 2.0)
        return [pscustomobject]@{
            Server        = $HostName
            Provider      = $Provider
            OffsetSeconds = ($referenceUtc - $clockAtReceive).TotalSeconds
            RttMs         = $stopwatch.Elapsed.TotalMilliseconds
        }
    } finally {
        $udp.Close()
        $udp.Dispose()
    }
}

function Get-Consensus {
    param([object[]]$Samples)
    $clusters = @()
    foreach ($candidate in $Samples) {
        $group = @($Samples | Where-Object {
            [Math]::Abs($_.OffsetSeconds - $candidate.OffsetSeconds) -le 2.0
        })
        $uniqueProviders = @($group | Select-Object -ExpandProperty Provider -Unique)
        if ($uniqueProviders.Count -ge 2) {
            $ordered = @($group | Sort-Object OffsetSeconds)
            $span = $ordered[-1].OffsetSeconds - $ordered[0].OffsetSeconds
            $median = $ordered[[int][Math]::Floor(($ordered.Count - 1) / 2)].OffsetSeconds
            $clusters += [pscustomobject]@{
                Samples       = $group
                ProviderCount = $uniqueProviders.Count
                SampleCount   = $group.Count
                Span          = $span
                Median        = $median
            }
        }
    }
    if ($clusters.Count -eq 0) { return $null }
    $best = $clusters | Sort-Object @{Expression='ProviderCount';Descending=$true}, @{Expression='SampleCount';Descending=$true}, Span | Select-Object -First 1
    # A second, incompatible cluster of equal support is ambiguous: fail closed.
    $conflicts = @($clusters | Where-Object {
        $_.ProviderCount -eq $best.ProviderCount -and
        $_.SampleCount -eq $best.SampleCount -and
        [Math]::Abs($_.Median - $best.Median) -gt 2.0
    })
    if ($conflicts.Count -gt 0) { return $null }
    return $best
}

function Install-TimeTask {
    Write-Host '[INSTALL] Registering an automatic time-repair task...' -ForegroundColor Cyan
    if (-not (Test-Path -LiteralPath $PSCommandPath)) { throw 'Script file not found.' }
    if ([string]::Compare($PSCommandPath, $InstalledScript, $true) -ne 0) {
        Copy-Item -LiteralPath $PSCommandPath -Destination $InstalledScript -Force
    }
    $powershellExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $actionArgs = '-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" -Mode Repair -FromTask' -f $InstalledScript
    $action = New-ScheduledTaskAction -Execute $powershellExe -Argument $actionArgs
    $trigger = New-ScheduledTaskTrigger -AtStartup
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 8) -MultipleInstances IgnoreNew
    $systemPrincipal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings -Principal $systemPrincipal -Force | Out-Null
    Write-Host ('  Installed task: ' + $TaskName) -ForegroundColor Green
    Write-Host ('  Script: ' + $InstalledScript)
    Write-Host '  Runs as SYSTEM at each Windows boot; waits for the network if needed.'
    Write-Host '  No password is stored. Logs stay on this PC.'
}

function Uninstall-TimeTask {
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($null -ne $task) {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
        Write-Host ('[REMOVE] Removed scheduled task: ' + $TaskName) -ForegroundColor Green
    } else {
        Write-Host '[REMOVE] No matching scheduled task exists.'
    }
    Write-Host 'Existing NTP settings, installed script copy and logs are retained.'
}

function Repair-SystemTime {
    Write-Host '[1/4] Querying independent public NTP servers...' -ForegroundColor Cyan
    $servers = @(
        @{ HostName='time.cloudflare.com'; Provider='Cloudflare' },
        @{ HostName='time.google.com'; Provider='Google' },
        @{ HostName='ntp.aliyun.com'; Provider='AlibabaCloud' },
        @{ HostName='ntp.tencent.com'; Provider='TencentCloud' },
        @{ HostName='ntp1.aliyun.com'; Provider='AlibabaCloud' },
        @{ HostName='ntp1.tencent.com'; Provider='TencentCloud' }
    )
    $samples = @()
    $maxRounds = if ($FromTask) { 8 } else { 2 }
    if ($FromTask) { Start-Sleep -Seconds 20 }  # Allow networking after cold boot.

    for ($round = 1; $round -le $maxRounds; $round++) {
        $samples = @()
        foreach ($server in $servers) {
            try {
                $sample = Get-NtpSample -HostName $server.HostName -Provider $server.Provider
                $samples += $sample
                Write-Host ('  OK  {0,-25} {1,-12} offset={2:N3}s RTT={3:N0}ms' -f $sample.Server, $sample.Provider, $sample.OffsetSeconds, $sample.RttMs)
            } catch {
                Write-Host ('  --  {0,-25} {1}' -f $server.HostName, $_.Exception.Message)
            }
        }
        $consensus = Get-Consensus -Samples $samples
        if ($null -ne $consensus) { break }
        if ($round -lt $maxRounds) {
            Write-Warning ('No agreement across two NTP operators (attempt {0}/{1}).' -f $round, $maxRounds)
            Start-Sleep -Seconds 10
        }
    }

    if ($null -ne $consensus) {
        $offset = [double]$consensus.Median
        $providersUsed = @($consensus.Samples | Select-Object -ExpandProperty Provider -Unique) -join ', '
        Write-Host ('  Consensus: {0} operators ({1}), system offset {2:N3}s' -f $consensus.ProviderCount, $providersUsed, $offset) -ForegroundColor Green
        if ([Math]::Abs($offset) -ge 120.0) {
            Write-Host '[2/4] RTC clock is severely wrong. Setting Windows clock...' -ForegroundColor Yellow
            # Set-Date receives a local timestamp; converting UTC avoids a timezone mistake.
            $targetUtc = [DateTime]::UtcNow.AddSeconds($offset)
            Set-Date -Date $targetUtc.ToLocalTime() | Out-Null
            Write-Host ('  Corrected local time: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz')) -ForegroundColor Green
        } else {
            Write-Host '[2/4] Clock error is small; let W32Time complete synchronization.'
        }
    } else {
        Write-Warning '[2/4] Unable to cross-check two operators. Refusing direct clock change.'
        Write-Warning 'The W32Time configuration and normal resync will still be attempted.'
    }

    Write-Host '[3/4] Starting/configuring Windows Time (W32Time)...' -ForegroundColor Cyan
    $service = Get-Service -Name 'w32time'
    if ($service.StartType -eq 'Disabled') {
        Set-Service -Name 'w32time' -StartupType Automatic
    }
    if ($service.Status -ne 'Running') {
        Start-Service -Name 'w32time'
        Start-Sleep -Seconds 1
    }

    # 0x8 = Windows NTP client mode. Six independent hostnames from four operators.
    # Do not modify any W32Time service triggers or phase-correction limits.
    $peerList = 'time.cloudflare.com,0x8 time.google.com,0x8 ntp.aliyun.com,0x8 ntp.tencent.com,0x8 ntp1.aliyun.com,0x8 ntp1.tencent.com,0x8'
    $configOutput = & w32tm.exe /config "/manualpeerlist:$peerList" /syncfromflags:manual /update 2>&1
    $configExit = $LASTEXITCODE
    foreach ($line in @($configOutput)) { Write-Host ('  ' + $line.ToString()) }
    if ($configExit -ne 0) { throw ('w32tm /config returned exit code ' + $configExit) }

    $resyncOkay = $false
    for ($attempt = 1; $attempt -le 4; $attempt++) {
        $service.Refresh()
        if ($service.Status -ne 'Running') {
            Start-Service -Name 'w32time'
            Start-Sleep -Seconds 1
        }
        $result = & w32tm.exe /resync /rediscover 2>&1
        $resyncExit = $LASTEXITCODE
        foreach ($line in @($result)) { Write-Host ('  Sync {0}/4: {1}' -f $attempt, $line.ToString()) }
        if ($resyncExit -eq 0) { $resyncOkay = $true; break }
        if ($attempt -lt 4) { Start-Sleep -Seconds 5 }
    }

    Write-Host '[4/4] Checking source, peers, status and NTP offset...' -ForegroundColor Cyan
    $sourceText = (& w32tm.exe /query /source 2>&1 | Out-String).Trim()
    $statusText = (& w32tm.exe /query /status 2>&1 | Out-String).Trim()
    $peersText = (& w32tm.exe /query /peers 2>&1 | Out-String).Trim()
    Write-Host ('  Source: ' + $sourceText)
    Write-Host ('  Status:' + [Environment]::NewLine + $statusText)
    Write-Host ('  Peers:' + [Environment]::NewLine + $peersText)
    $remoteSource = $sourceText -match '(cloudflare|google|aliyun|tencent)'
    $offsetVerified = $false
    if ($null -ne $consensus) {
        try {
            $verifySamples = @()
            foreach ($server in $servers) {
                try {
                    $verifySamples += Get-NtpSample -HostName $server.HostName -Provider $server.Provider
                } catch { }
            }
            $verify = Get-Consensus -Samples $verifySamples
            if ($null -ne $verify) {
                Write-Host ('  Fresh independent-NTP offset: {0:N3}s' -f $verify.Median)
                $offsetVerified = [Math]::Abs($verify.Median) -lt 2.0
            }
        } catch { Write-Warning ('NTP verification failed: ' + $_.Exception.Message) }
    }
    if ($resyncOkay -and $remoteSource -and $offsetVerified) {
        Write-Host 'SUCCESS: clock corrected and Windows NTP synchronization confirmed.' -ForegroundColor Green
        return $true
    }
    Write-Warning 'PARTIAL: synchronization was not fully confirmed. Check the log and rerun after networking is ready.'
    return $false
}

try {
    Write-Host ''
    Write-Host ('MacBook Boot Camp Time Fix | mode=' + $Mode) -ForegroundColor Cyan
    Write-Host ('Local time: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz'))
    Write-Host ('Log file: ' + $LogFile)
    Write-Host ''

    if ($Mode -eq 'Install') {
        Install-TimeTask
    } elseif ($Mode -eq 'Uninstall') {
        Uninstall-TimeTask
    } else {
        # Protect domain-joined machines from changing their managed time policy.
        $computer = Get-CimInstance -ClassName 'Win32_ComputerSystem'
        if ($computer.PartOfDomain) {
            throw 'Domain-joined PC detected: refusing to change corporate time configuration.'
        }
        if (-not (Repair-SystemTime)) { $exitCode = 2 }
    }
} catch {
    $exitCode = 1
    Write-Host ('ERROR: ' + $_.Exception.Message) -ForegroundColor Red
} finally {
    Write-Host ('Log saved to: ' + $LogFile)
    if ($transcriptStarted) {
        try { Stop-Transcript | Out-Null } catch { }
    }
    if (-not $FromTask) {
        Write-Host ('Result code: ' + $exitCode)
        Read-Host 'Press ENTER to close'
    }
}
exit $exitCode