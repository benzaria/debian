
function Send-MagicPacket {
    param([string]$Label, [string]$MacAddress, [string]$HostName, [int]$Port, [switch]$Reverse)
    
    # On LAN use broadcast
    $destination = $HostName
    if ($Mode -eq 'lan' -and $cfg.broadcast) { $destination = $cfg.broadcast }

    $hex = $MacAddress -replace '[-:.\s]', ''
    if ($hex -notmatch '^[0-9a-fA-F]{12}$') { throw "Invalid MAC address: '$MacAddress'" }
    $macBytes = [byte[]](0..5 | ForEach-Object { [Convert]::ToByte($hex.Substring($_ * 2, 2), 16) })
    if ($Reverse) { [array]::Reverse($macBytes) }   # the sleep daemon listens for this
    $packet = [byte[]]((,0xFF * 6) + ($macBytes * 16))

    $uMode  = if ($Mode) { $Mode.ToUpper() } else { 'LAN/WAN' }
    Write-Output "`nSending ${BLUE}${Label}-on-$uMode${RESET} magic packet to $(Build-Connection $destination $Port)..." -nl

    $udp = [System.Net.Sockets.UdpClient]::new()
    try {
        $udp.EnableBroadcast = $true
        [void]$udp.Send($packet, $packet.Length, $destination, $Port)
    } finally {
        $udp.Dispose()
    }

    Write-Output 'done'
}

# Sends Wake packet and returns $true once $ProbePort answers, $false on timeout
function Start-Wake {
    param([int]$ProbePort, [int]$WolPortOverride)

    $target = Resolve-Target -PortKey 'wolPort' -PortOverride $WolPortOverride
    if (Test-TcpPort $target.Host $ProbePort) {
        Write-Output "`n$(Build-Connection $target.Host) ${GREEN}is already online."
        return $true
    }

    Send-MagicPacket -Label "Wake" -MacAddress $MAC -HostName $target.Host -Port $target.Port
    return Wait-TcpPort $target.Host $ProbePort -Open $true
}

# Wakes first, only if asked to
function Invoke-WakeIf {
    param([int]$ProbePort)

    if ($doWake -and -not (Start-Wake -ProbePort $ProbePort)) {
        throw "Host did not come online. Use -NoWake to skip this check."
    }
}

# Sends Wake packet and awaits a response
function Invoke-Wake {
    if ($isGCloud) {
        $null = Invoke-GCloudApi ':start' 'Post'
        Write-Output "`n${GREEN}Cloud Shell start requested."
        return
    }

    if (-not (Start-Wake -ProbePort (Get-ProbePort) -WolPortOverride $Port)) { $script:ExitCode = 1 }
}

# Sends Sleep packet and awaits a response
function Invoke-Sleep {
    $probePort = Get-ProbePort
    $target    = Resolve-Target -PortKey 'wolPort' -PortOverride $Port
    $wasOnline = Test-TcpPort $target.Host $probePort

    Send-MagicPacket -Label "Sleep" -MacAddress $MAC -HostName $target.Host -Port $target.Port -Reverse
    if (-not $wasOnline) {
        Write-Output "${YELLOW}Packet sent, but $(Build-Connection $target.Host) ${YELLOW}wasn't answering, so I can't confirm it."
        return
    }

    # Two misses in a row, so one dropped connection doesn't count
    if (-not (Wait-TcpPort $target.Host $probePort -Open $false -Times 2)) { $script:ExitCode = 1 }
}
