
# True if the address is on a subnet that one of our network adapters is on
function Test-LocalSubnet {
    param([System.Net.IPAddress]$Address)
    $target = $Address.GetAddressBytes()

    foreach ($nic in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        if ($nic.OperationalStatus -ne 'Up') { continue }
        foreach ($entry in $nic.GetIPProperties().UnicastAddresses) {
            if ($entry.Address.AddressFamily -ne 'InterNetwork') { continue }
            $own  = $entry.Address.GetAddressBytes()
            $mask = $entry.IPv4Mask.GetAddressBytes()
            if ($mask[0] -eq 0) { continue }

            $same = $true
            foreach ($i in 0..3) {
                if (($own[$i] -band $mask[$i]) -ne ($target[$i] -band $mask[$i])) { $same = $false; break }
            }
            if ($same) { return $true }
        }
    }
    return $false
}

# 'lan' or 'wan' from the address, or '' if it can't be resolved
function Get-HostMode {
    param([string]$TargetHost)

    try {
        $ip = [System.Net.Dns]::GetHostAddresses($TargetHost) |
            Where-Object AddressFamily -eq 'InterNetwork' | Select-Object -First 1
    } catch { return '' }
    if (-not $ip) { return '' }

    $private = "$ip" -match '^(10\.|127\.|192\.168\.|169\.254\.|172\.(1[6-9]|2\d|3[01])\.)'

    if ($private -or (Test-LocalSubnet $ip)) { 'lan' } else { 'wan' }
}

function Test-Ping {
    param([string]$TargetHost, [int]$Timeout = 1000)

    $ping = [System.Net.NetworkInformation.Ping]::new()
    try {
        return $ping.Send($TargetHost, $Timeout).Status -eq 'Success'
    } catch {
        return $false
    } finally {
        $ping.Dispose()
    }
}

function Test-TcpPort {
    param([string]$TargetHost, [int]$TargetPort, [int]$Timeout = 1000)

    $client = [System.Net.Sockets.TcpClient]::new()
    try {
        $task = $client.ConnectAsync($TargetHost, $TargetPort)
        return ($task.Wait($Timeout) -and $client.Connected)
    } catch {
        return $false
    } finally {
        $client.Dispose()
    }
}

# Polls until the port is in the wanted state for $Times checks in a row
function Wait-TcpPort {
    param([string]$TargetHost, [int]$TargetPort, [bool]$Open, [int]$Times = 1)

    Write-Output "Waiting for $(Build-Connection $TargetHost $TargetPort) (max ${MaxWait}s)..." -nl
    $timer = [System.Diagnostics.Stopwatch]::StartNew(); $hits = 0
    while ($timer.Elapsed.TotalSeconds -lt $MaxWait) {
        if ((Test-TcpPort $TargetHost $TargetPort) -eq $Open) { $hits++ } else { $hits = 0 }
        if ($hits -ge $Times) {
            $state = if ($Open) { 'ONLINE' } else { 'OFFLINE' }
            Write-Output "done`n$(Build-Connection $TargetHost) ${GREEN}is $state! (after $([int]$timer.Elapsed.TotalSeconds)s)"
            return $true
        }
        Write-Output '.' -nl
        Start-Sleep -Seconds 1
    }

    $state = if ($Open) { 'offline' } else { 'online' }
    Write-Output "done`n${YELLOW}Timed out! $(Build-Connection $TargetHost) ${YELLOW}is still $state."
    return $false
}
