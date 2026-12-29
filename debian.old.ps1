param(
    [Parameter(Position = 0)]
    [ValidateSet('wake', 'ssh', 'rdp', 'rdp-ssh', 'help', '')]
    [string]$Action = '',

    [Parameter(Position = 1)]
    [ValidateSet('lan', 'wan', '')]
    [string]$Mode = '',

    [Alias('u')]
    [string]$SshUser,

    [Alias('h')]
    [string]$HostName,

    [Alias('p')]
    [int]$Port,

    [Alias('m')]
    [string]$MAC,

    [int]$MaxWait,
    [int]$SshPort,
    [int]$TunnelPort,

    [switch]$NoWake,

    [Alias('c')]
    [string]$Config = (Join-Path $PSScriptRoot 'config.json')
)

$FileName = Split-Path -Leaf $PSCommandPath

# ---------------------------------------------------------
# Helpers
# ---------------------------------------------------------
function Get-Config {
    param([string]$Path)
    if (-not (Test-Path $Path)) {
        throw "Config file not found: $Path"
    }
    return Get-Content -Path $Path -Raw | ConvertFrom-Json
}

function Read-Choice {
    param(
        [string]$Prompt,
        [string[]]$Options,
        [string[]]$ValidKeys = 1..$Options.count
    )
    Write-Host $Prompt
    foreach ($opt in $Options) {
        Write-Host "  $opt"
    }
    Write-Host ""
    Write-Host "Press $($ValidKeys -join ', ') (Ctrl+C to cancel): " -NoNewline

    do {
        $key = [Console]::ReadKey($true).KeyChar.ToString()
    } while ($key -notin $ValidKeys)
    Write-Host $key
    return $key
}

function Resolve-Target {
    param(
        [pscustomobject]$Cfg,
        [string]$Mode,
        [string]$HostName,
        [int]$Port,
        [string]$PortKey
    )
    if ($Mode -eq 'lan') {
        $resolvedHost = if ($HostName) { $HostName } else { $Cfg.local.host }
        $resolvedPort = if ($Port)     { $Port }     else { $Cfg.local.$PortKey }
    } elseif ($Mode -eq 'wan') {
        $resolvedHost = if ($HostName) { $HostName } else { $Cfg.public.host }
        $resolvedPort = if ($Port)     { $Port }     else { $Cfg.public.$PortKey }
    } else {
        $resolvedHost = $HostName
        $resolvedPort = if ($Port)     { $Port }     else { $Cfg.local.$PortKey }
    }

    return [pscustomobject]@{
        Host = $resolvedHost
        Port = $resolvedPort
    }
}

# ---------------------------------------------------------
# Actions
# ---------------------------------------------------------
function Invoke-Wake {
    param(
        [string]$TargetHost,
        [int]$TargetPort,
        [string]$MacAddress,
        [int]$WaitSeconds,
        [string]$Label = 'CUSTOM'
    )
    Write-Host "`nSending Wake-On-$Label magic packet to ${TargetHost}:${TargetPort}..."
    
    $macBytes = $MacAddress -split '[-:]' | ForEach-Object { [byte]("0x$_") }
    $packet   = [byte[]](,0xFF * 6) + ($macBytes * 16)
    $udp = [System.Net.Sockets.UdpClient]::new()
    
    try {
        $udp.Connect($TargetHost, $TargetPort)
        [void]$udp.Send($packet, $packet.Length)
    } catch {
        Write-Error "Failed to send magic packet: $_"
        return 1
    } finally {
        $udp.Dispose()
    }

    Write-Host "Waiting for $TargetHost to respond (max ${WaitSeconds}s)..."
    for ($count = 0; $count -lt $WaitSeconds; $count++) {
        if (Test-Connection -ComputerName $TargetHost -Count 1 -Quiet -TimeoutSeconds 1 -ErrorAction SilentlyContinue) {
            Write-Host "`n$TargetHost is ONLINE! (after ${count}s)" -ForegroundColor Green
            return 0
        }
        Write-Host "." -NoNewline
        Start-Sleep -Seconds 1
    }

    Write-Host "`nTimed out waiting for $TargetHost after ${WaitSeconds}s." -ForegroundColor Yellow
    return 1
}

function Invoke-Ssh {
    param(
        [string]$User,
        [string]$TargetHost,
        [int]$TargetPort
    )
    Write-Host "`nConnecting to $User@${TargetHost}:${TargetPort}..."
    ssh -p $TargetPort "$User@$TargetHost"
    $exitCode = $LASTEXITCODE
    if ($exitCode -eq 0) { Clear-Host }
    return $exitCode
}

function Invoke-Rdp {
    param(
        [string]$TargetHost,
        [int]$TargetPort
    )
    $address = if ($TargetPort) { "${TargetHost}:${TargetPort}" } else { $TargetHost }
    Write-Host "`nConnecting to $address..."
    $proc = Start-Process -FilePath 'mstsc' -ArgumentList "/v:$address" -Wait -PassThru
    return $proc.ExitCode
}

function Invoke-RdpSsh {
    param(
        [pscustomobject]$Cfg,
        [string]$Mode,
        [string]$User,
        [string]$HostOverride,
        [int]$RdpPortOverride,
        [int]$SshPortOverride,
        [int]$TunnelPortOverride,
        [string]$MacAddress,
        [int]$WaitSeconds,
        [switch]$SkipWake
    )
    if ($Mode -eq 'lan') {
        $target = Resolve-Target -Cfg $Cfg -Mode 'lan' -HostName $HostOverride -Port $RdpPortOverride -PortKey 'rdpPort'
        if (-not $SkipWake) {
            $wolTarget = Resolve-Target -Cfg $Cfg -Mode 'lan' -HostName $HostOverride -Port 0 -PortKey 'wolPort'
            [void](Invoke-Wake -TargetHost $wolTarget.Host -TargetPort $wolTarget.Port -MacAddress $MacAddress -WaitSeconds $WaitSeconds -Label 'LAN')
        }
        $rdpHost = $target.Host
        $rdpPort = $target.Port
    } else {
        $sshTargetHost = if ($HostOverride) { $HostOverride } else { $Cfg.public.host }
        $effSshPort    = if ($SshPortOverride) { $SshPortOverride } else { $Cfg.public.sshPort }
        $effTunnelPort = if ($TunnelPortOverride) { $TunnelPortOverride } else { $Cfg.public.tunnelPort }

        $rdpHost   = 'localhost'
        $hostsPath = "$env:SystemRoot\System32\drivers\etc\hosts"
        if ((Get-Content $hostsPath -ErrorAction SilentlyContinue) -match '^[^#]*[ \t]debian-tunnel\b') {
            $rdpHost = 'debian-tunnel'
        }

        if (-not $SkipWake) {
            $wolPort  = if ($Mode -eq 'wan') { $Cfg.public.wolPort } else { $Cfg.public.wolPort }
            $wolLabel = if ($Mode -eq 'wan') { 'WAN' } else { 'CUSTOM' }
            [void](Invoke-Wake -TargetHost $sshTargetHost -TargetPort $wolPort -MacAddress $MacAddress -WaitSeconds $WaitSeconds -Label $wolLabel)
        }

        $existingTunnel = Get-NetTCPConnection -LocalPort $effTunnelPort -State Listen -ErrorAction SilentlyContinue
        if ($existingTunnel) {
            Write-Host "`nExisting tunnel detected on port $effTunnelPort! Reusing it..."
        } else {
            Write-Host "`nStarting SSH tunnel to $User@${sshTargetHost}:${effSshPort}..."
            Write-Host "(Enter your SSH password in the new window, and keep it open while using RDP.)"

            $sshArgs = "-N -L ${effTunnelPort}:localhost:$($Cfg.local.rdpPort) -p $effSshPort $User@$sshTargetHost"
            Start-Process -FilePath 'ssh' -ArgumentList $sshArgs -WindowStyle Normal

            Write-Host "`nPress any key ONCE you have entered your SSH password in the tunnel window..."
            [void][Console]::ReadKey($true)
        }

        $rdpPort = $effTunnelPort
    }

    $address = if ($rdpPort) { "${rdpHost}:${rdpPort}" } else { $rdpHost }
    $rdpFile = Join-Path $env:TEMP 'debian_temp.rdp'

@"
full address:s:$address
username:s:$User
prompt for credentials:i:1
authentication level:i:0
"@ | Set-Content -Path $rdpFile -Encoding ASCII

    Write-Host "`nConnecting to $User@$address..."
    $proc = Start-Process -FilePath 'mstsc' -ArgumentList "`"$rdpFile`"" -Wait -PassThru
    return $proc.ExitCode
}

function Show-Help {
    Write-Host @"
Usage: ${FileName} [action] [lan|wan] [options]

Actions:
  wake        Send Wake-on-LAN/WAN magic packet and wait for host
  ssh         Connect via SSH
  rdp         Wake host (unless -NoWake) and launch direct RDP
  rdp-ssh     Wake host (unless -NoWake), open SSH tunnel (WAN), and launch RDP
  help        Show this help message

Options:
  -u, -SshUser <user>       Override SSH/RDP username
  -h, -HostName <host>      Override target hostname or IP
  -p, -Port <port>          Override primary port (WOL / SSH / RDP)
  -m, -MAC <mac>            Override MAC address for Wake-on-LAN
  -MaxWait <seconds>        Override ping timeout wait
  -SshPort <port>           Override SSH port for rdp-ssh tunnel
  -TunnelPort <port>        Override local tunnel port for rdp-ssh
  -NoWake                   Skip Wake-on-LAN/WAN for rdp and rdp-ssh
  -c, -Config <path>        Path to config JSON (default: .\config.json)
"@
}

# ---------------------------------------------------------
# Entrypoint
# ---------------------------------------------------------
if ($Action -eq 'help') {
    Show-Help
    exit 0
}

$cfg = Get-Config -Path $Config
if (-not $SshUser) { $SshUser = $cfg.user }
if (-not $MAC)     { $MAC     = $cfg.mac }
if (-not $MaxWait) { $MaxWait = $cfg.maxWait }

# Pick action interactively if omitted
if (-not $Action) {
    $key = Read-Choice -Prompt "Select action:" -Options @(
        "[1] Wake-on-LAN/WAN",
        "[2] SSH ($SshUser)",
        "[3] RDP (direct)",
        "[4] RDP over SSH tunnel"
    )

    $Action = switch ($key) {
        '1' { 'wake' }
        '2' { 'ssh' }
        '3' { 'rdp' }
        '4' { 'rdp-ssh' }
    }
    Write-Host ""
}

# Pick LAN/WAN mode interactively if neither Mode nor HostName was passed
if (-not $Mode -and -not $HostName) {
    $key = Read-Choice -Prompt "Select connection mode:" -Options @(
        "[1] LAN ($($cfg.local.host))",
        "[2] WAN ($($cfg.public.host))"
    )

    $Mode = if ($key -eq '1') { 'lan' } else { 'wan' }
}

switch ($Action) {
    'wake' {
        $target = Resolve-Target -Cfg $cfg -Mode $Mode -HostName $HostName -Port $Port -PortKey 'wolPort'
        $label  = if ($Mode) { $Mode.ToUpper() } else { 'CUSTOM' }
        $code   = Invoke-Wake -TargetHost $target.Host -TargetPort $target.Port -MacAddress $MAC -WaitSeconds $MaxWait -Label $label
        exit $code
    }
    'ssh' {
        $target = Resolve-Target -Cfg $cfg -Mode $Mode -HostName $HostName -Port $Port -PortKey 'sshPort'
        <#if (-not $NoWake) {
            $wolTarget = Resolve-Target -Cfg $cfg -Mode $Mode -HostName $HostName -Port 0 -PortKey 'wolPort'
            $label     = if ($Mode) { $Mode.ToUpper() } else { 'CUSTOM' }
            [void](Invoke-Wake -TargetHost $wolTarget.Host -TargetPort $wolTarget.Port -MacAddress $MAC -WaitSeconds $MaxWait -Label $label)
        }>#>
        $code   = Invoke-Ssh -User $SshUser -TargetHost $target.Host -TargetPort $target.Port
        exit $code
    }
    'rdp' {
        $target = Resolve-Target -Cfg $cfg -Mode $Mode -HostName $HostName -Port $Port -PortKey 'rdpPort'
        if (-not $NoWake) {
            $wolTarget = Resolve-Target -Cfg $cfg -Mode $Mode -HostName $HostName -Port 0 -PortKey 'wolPort'
            $label     = if ($Mode) { $Mode.ToUpper() } else { 'CUSTOM' }
            [void](Invoke-Wake -TargetHost $wolTarget.Host -TargetPort $wolTarget.Port -MacAddress $MAC -WaitSeconds $MaxWait -Label $label)
        }
        $code = Invoke-Rdp -TargetHost $target.Host -TargetPort $target.Port
        exit $code
    }
    'rdp-ssh' {
        $code = Invoke-RdpSsh -Cfg $cfg -Mode $Mode -User $SshUser -HostOverride $HostName `
            -RdpPortOverride $Port -SshPortOverride $SshPort -TunnelPortOverride $TunnelPort `
            -MacAddress $MAC -WaitSeconds $MaxWait -SkipWake:$NoWake
        exit $code
    }
}
