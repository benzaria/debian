<#
.SYNOPSIS
    Remote control over personal debian server.

.EXAMPLE
    ./debian.ps1
.EXAMPLE
    ./debian.ps1 -lan wake
.EXAMPLE
    ./debian.ps1 ssh wan -wake
.EXAMPLE
    ./debian -wan rdp-ssh -u debian
#>

[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('wake', 'sleep', 'ssh', 'rdp', 'rdp-ssh', 'help', '')]
    [string]$Action = '',

    [Parameter(Position = 1)]
    [ValidateSet('lan', 'wan', '')]
    [string]$Mode = '',

    [Alias('u', 'User')]
    [string]$SshUser,

    [Alias('h', 'Host')]
    [string]$HostName,

    [Alias('p')]
    [ValidateRange(1, 65535)]
    [int]$Port,

    [Alias('m')]
    [string]$MAC,

    [ValidateRange(0, 3600)]
    [int]$MaxWait,

    [ValidateRange(1, 65535)]
    [int]$SshPort,

    [ValidateRange(1, 65535)]
    [int]$TunnelPort,
    
    [switch]$Lan,       # set mode as lan
    [switch]$Wan,       # set mode as wan
    [switch]$Wake,      # wake before 'ssh' and 'rdp'
    [switch]$NoWake,    # skip wake for 'ssh' and 'rdp'

    [Alias('c')]
    [string]$Config
)

$ErrorActionPreference = 'Stop'
$script:ExitCode = 0

# ---------------------------------------------------------
# Helpers
# ---------------------------------------------------------
function Get-Config {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { throw "Config file not found: $Path" }
    try {
        return Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    } catch {
        throw "Config file is not valid JSON: $Path`n$_"
    }
}

# Returns the override if given, otherwise the config value; fails if both are empty
function Get-Setting {
    param($Override, $Value, [string]$Name)
    if ($Override) { return $Override }
    if ($Value)    { return $Value }
    throw "Missing setting '$Name' (set it in the config file or pass it as an option)."
}

function Read-Choice {
    param([string]$Prompt, [string[]]$Options)
    $validKeys = [string[]](1..$Options.Count)

    Write-Host $Prompt
    foreach ($opt in $Options) { Write-Host "  $opt" }
    Write-Host ""
    Write-Host "Press $($validKeys -join ', ') (Esc to cancel): " -NoNewline

    $bottom = [Console]::CursorTop
    $top    = [Math]::Max(0, $bottom - ($Options.Count + 2))

    $oldCtrlC = [Console]::TreatControlCAsInput
    try {
        [Console]::TreatControlCAsInput = $true
        do {
            $info   = [Console]::ReadKey($true)
            $key    = $info.KeyChar.ToString()
            # Ctrl+C arrives as character code 3
            $cancel = $info.Key -eq [ConsoleKey]::Escape -or [int]$info.KeyChar -eq 3
        } while (-not $cancel -and $key -notin $validKeys)
    } finally {
        [Console]::TreatControlCAsInput = $oldCtrlC
    }

    # Wipe the menu
    $blank = ' ' * ([Console]::BufferWidth - 1)
    foreach ($row in $top..$bottom) {
        [Console]::SetCursorPosition(0, $row)
        [Console]::Write($blank)
    }
    [Console]::SetCursorPosition(0, $top)

    if ($cancel) { exit 130 }
    return $key
}

# $Mode: 'lan', 'wan' or '' (custom host, LAN ports)
function Resolve-Target {
    param([string]$PortKey, [int]$PortOverride)
    $section = if ($Mode -eq 'wan') { 'public' } else { 'local' }

    return [pscustomobject]@{
        Host = Get-Setting $HostName     $cfg.$section.host     "$section.host"
        Port = Get-Setting $PortOverride $cfg.$section.$PortKey "$section.$PortKey"
    }
}

function Test-TcpPort {
    param([string]$TargetHost, [int]$TargetPort)
    $client = [System.Net.Sockets.TcpClient]::new()
    try {
        $task = $client.ConnectAsync($TargetHost, $TargetPort)
        return ($task.Wait(1000) -and $client.Connected)
    } catch {
        return $false
    } finally {
        $client.Dispose()
    }
}

# ---------------------------------------------------------
# Actions
# ---------------------------------------------------------
function Send-MagicPacket {
    param([string]$MacAddress, [string]$Destination, [int]$DestinationPort)

    $hex = $MacAddress -replace '[-:.\s]', ''
    if ($hex -notmatch '^[0-9a-fA-F]{12}$') { throw "Invalid MAC address: '$MacAddress'" }
    $macBytes = [byte[]](0..5 | ForEach-Object { [Convert]::ToByte($hex.Substring($_ * 2, 2), 16) })
    $packet   = [byte[]]((,0xFF * 6) + ($macBytes * 16))

    $udp = [System.Net.Sockets.UdpClient]::new()
    try {
        $udp.EnableBroadcast = $true
        [void]$udp.Send($packet, $packet.Length, $Destination, $DestinationPort)
    } finally {
        $udp.Dispose()
    }
}

# Sends WOL and waits until the service port answers. Returns $true or $false.
function Invoke-Wake {
    param([int]$ProbePort, [int]$WolPortOverride)

    $wol   = Resolve-Target -PortKey 'wolPort' -PortOverride $WolPortOverride
    $label = if ($Mode) { $Mode.ToUpper() } else { 'CUSTOM' }

    if (Test-TcpPort $wol.Host $ProbePort) {
        Write-Host "`n$($wol.Host):$ProbePort is already online." -ForegroundColor Green
        return $true
    }

    # A sleeping PC can't answer ARP, so on the LAN the packet must be broadcast
    $destination = $wol.Host
    if ($Mode -eq 'lan' -and $cfg.broadcast) { $destination = $cfg.broadcast }

    Write-Host "`nSending Wake-on-$label magic packet to ${destination}:$($wol.Port)..."
    Send-MagicPacket -MacAddress $MAC -Destination $destination -DestinationPort $wol.Port

    Write-Host "Waiting for $($wol.Host):$ProbePort (max ${MaxWait}s)..."
    $timer = [System.Diagnostics.Stopwatch]::StartNew()
    while ($timer.Elapsed.TotalSeconds -lt $MaxWait) {
        if (Test-TcpPort $wol.Host $ProbePort) {
            Write-Host "`n$($wol.Host) is ONLINE! (after $([int]$timer.Elapsed.TotalSeconds)s)" -ForegroundColor Green
            return $true
        }
        Write-Host "." -NoNewline
        Start-Sleep -Seconds 1
    }

    Write-Host "`nTimed out waiting for $($wol.Host):$ProbePort." -ForegroundColor Yellow
    return $false
}

# Sends the reversed-MAC packet. Returns $false if the host is still up after MaxWait.
function Invoke-Sleep {
    param([int]$ProbePort, [int]$WolPortOverride)

    $target = Resolve-Target -PortKey 'wolPort' -PortOverride $WolPortOverride
    $pairs = [string[]]([regex]::Matches(($MAC -replace '[-:.\s]', ''), '..') | ForEach-Object Value)
    [array]::Reverse($pairs)
    $reversed = -join $pairs

    $wasOnline = Test-TcpPort $target.Host $ProbePort

    Write-Host "`nSending sleep packet to $($target.Host):$($target.Port)..."
    Send-MagicPacket -MacAddress $reversed -Destination $target.Host -DestinationPort $target.Port

    if (-not $wasOnline) {
        Write-Host "Packet sent, but $($target.Host):$ProbePort wasn't answering, so I can't confirm it." -ForegroundColor Yellow
        return $true
    }

    $timer = [System.Diagnostics.Stopwatch]::StartNew()
    $misses = 0
    while ($timer.Elapsed.TotalSeconds -lt $MaxWait) {
        # Two misses in a row, so one dropped connection doesn't count
        if (Test-TcpPort $target.Host $ProbePort) { $misses = 0 } else { $misses++ }
        if ($misses -ge 2) {
            Write-Host "`n$($target.Host) is asleep." -ForegroundColor Green
            return $true
        }
        Write-Host "." -NoNewline
        Start-Sleep -Seconds 1
    }

    Write-Host "`n$($target.Host) is still online." -ForegroundColor Yellow
    return $false
}

# Sets $script:ExitCode. Must NOT return a value, or ssh output gets captured.
function Invoke-Ssh {
    param([string]$TargetHost, [int]$TargetPort)
    Write-Host "`nConnecting to $SshUser@${TargetHost}:${TargetPort}..."
    ssh -p $TargetPort -l $SshUser $TargetHost
    $script:ExitCode = $LASTEXITCODE
}

function Invoke-Rdp {
    param([string]$TargetHost, [int]$TargetPort)
    $address = "${TargetHost}:${TargetPort}"
    Write-Host "`nConnecting to $address..."
    $proc = Start-Process -FilePath 'mstsc' -ArgumentList "/v:$address" -Wait -PassThru
    $script:ExitCode = $proc.ExitCode
}

# Used by rdp-ssh only: an .rdp file lets us prefill the username
function Invoke-RdpFile {
    param([string]$TargetHost, [int]$TargetPort)
    $address = "${TargetHost}:${TargetPort}"
    $rdpFile = Join-Path $env:TEMP "remote_$PID.rdp"

    # authentication level 2 = warn if the server's identity can't be verified
    @(
        "full address:s:$address"
        "username:s:$SshUser"
        "prompt for credentials:i:1"
        "authentication level:i:2"
    ) | Set-Content -LiteralPath $rdpFile -Encoding Unicode

    Write-Host "`nConnecting to $SshUser@$address..."
    try {
        $proc = Start-Process -FilePath 'mstsc' -ArgumentList "`"$rdpFile`"" -Wait -PassThru
        $script:ExitCode = $proc.ExitCode
    } finally {
        Remove-Item -LiteralPath $rdpFile -ErrorAction SilentlyContinue
    }
}

# Runs ssh inside this console. Returns the process once the tunnel is listening,
# or $null if the user gives up. ssh only opens the port after a successful login.
function Start-Tunnel {
    param([string]$SshArgs, [int]$LocalPort)
    while ($true) {
        $proc = Start-Process -FilePath 'ssh' -ArgumentList $SshArgs -NoNewWindow -PassThru
        $null = $proc.Handle   # without this, ExitCode can be empty on 5.1
        $ready = $false
        try {
            while (-not $proc.HasExited -and -not $ready) {
                Start-Sleep -Milliseconds 500
                $ready = [bool](Get-NetTCPConnection -LocalPort $LocalPort -State Listen -ErrorAction SilentlyContinue)
            }
        } finally {
            # Also runs on Ctrl+C
            if (-not $ready -and -not $proc.HasExited) { $proc.Kill() }
        }
        if ($ready -and -not $proc.HasExited) { return $proc }

        Write-Host "`nSSH tunnel failed (exit code $($proc.ExitCode))." -ForegroundColor Yellow
        if ((Read-Host "Try again? [Y/n]") -match '^\s*n') { return $null }
    }
}

function Invoke-RdpSsh {
    $sshHost    = Get-Setting $HostName   $cfg.public.host       'public.host'
    $effSshPort = Get-Setting $SshPort    $cfg.public.sshPort    'public.sshPort'
    $localPort  = Get-Setting $TunnelPort $cfg.public.tunnelPort 'public.tunnelPort'
    $remotePort = Get-Setting $Port       $cfg.local.rdpPort     'local.rdpPort'

    # Optional hosts-file alias, only if it points to a loopback address
    $rdpHost = 'localhost'
    $bindIp  = '127.0.0.1'
    $hostsPath = "$env:SystemRoot\System32\drivers\etc\hosts"
    foreach ($line in (Get-Content -LiteralPath $hostsPath -ErrorAction SilentlyContinue)) {
        if ($line -match '^\s*(127\.\d+\.\d+\.\d+)\s+([^#]*\s)?debian-tunnel(\s|#|$)') {
            $bindIp  = $Matches[1]
            $rdpHost = 'debian-tunnel'
            break
        }
    }

    $tunnel   = $null
    $forward  = "${bindIp}:${localPort}:localhost:${remotePort}"
    $listener = Get-NetTCPConnection -LocalPort $localPort -State Listen -ErrorAction SilentlyContinue

    try {
        if ($listener) {
            # Reuse only if it is an ssh process with this exact forward and target
            $ours = $listener | ForEach-Object {
                Get-CimInstance Win32_Process -Filter "ProcessId = $($_.OwningProcess)"
            } | Where-Object {
                $_.Name -eq 'ssh.exe' -and
                $_.CommandLine -like "*$forward*" -and
                $_.CommandLine -like "*$sshHost*"
            }
            if (-not $ours) {
                throw "Local port $localPort is in use by something else. Choose another with -TunnelPort."
            }
            Write-Host "`nReusing existing tunnel on port $localPort."
        } else {
            if ($doWake) {
                # In this action -p means the remote RDP port, so no WOL port override
                if (-not (Invoke-Wake -ProbePort $effSshPort)) {
                    throw "Host did not come online. Use -NoWake to skip this check."
                }
            }

            Write-Host "`nStarting SSH tunnel to $SshUser@${sshHost}:${effSshPort}..."
            $sshArgs = "-N -o ExitOnForwardFailure=yes -o ConnectTimeout=15 -o ServerAliveInterval=30 " +
                       "-L $forward -p $effSshPort -l `"$SshUser`" $sshHost"
            $tunnel = Start-Tunnel -SshArgs $sshArgs -LocalPort $localPort
            if (-not $tunnel) { throw "Cancelled: no SSH tunnel." }
            Write-Host "`nTunnel is up." -ForegroundColor Green
        }

        Invoke-RdpFile -TargetHost $rdpHost -TargetPort $localPort
    } finally {
        # Close only a tunnel that this run started
        if ($tunnel -and -not $tunnel.HasExited) { Stop-Process -Id $tunnel.Id }
    }
}

function Show-Help {
    $FileName = Split-Path -Leaf $PSCommandPath
    Write-Host @"
Usage: $FileName [action] [lan|wan] [options]

Actions:
  wake        Send a magic packet to wake host
  sleep       Send a magic packet to suspend host
  ssh         Connect via SSH
  rdp         Connect via RDP
  rdp-ssh     wan: RDP through an SSH tunnel; lan: same as rdp
  help        Show this help message

Options:
  -u, -User <user>       Override SSH username (and RDP, in rdp-ssh)
  -h, -Host <host>       Override target hostname or IP
  -p, -Port <port>       wake/sleep: WOL port; ssh: SSH port;
                         rdp: RDP port; rdp-ssh: wan RDP port
  -m, -MAC <mac>         Override MAC address
  -Lan, -Wan             Same as the positional lan / wan
  -[No]Wake              Wake (or don't) before ssh/rdp; default: config "wake", else off
  -MaxWait <seconds>     wake/sleep timeout (default: config maxWait, else 90)
  -SshPort <port>        SSH port for tunnel and wake/sleep check
  -TunnelPort <port>     SSH Local tunnel port for wan RDP server
  -c, -Config <path>     Config JSON (default: config.json beside the script)
"@
}

# ---------------------------------------------------------
# Entrypoint
# ---------------------------------------------------------
if ($Action -eq 'help') {
    Show-Help
    exit 0
}

try {
    # Follow all symlinks to the final real file (falls back to itself if not a symlink)
    $script:Item = Get-Item -LiteralPath $PSCommandPath
    $script:Path = $(if ($script:Item.LinkTarget) { $script:Item.ResolveLinkTarget($true) } else { $script:Item }).FullName
    $script:Root = Split-Path -Parent $script:Path

    if (-not $Config) { $Config = Join-Path $script:Root 'config.json' }
    $cfg = Get-Config -Path $Config

    # Command line beats config; a missing config value means false
    $keys = @($PSBoundParameters.Keys)
    $wakeAt   = $keys.IndexOf('Wake')
    $noWakeAt = $keys.IndexOf('NoWake')

    if ($null -ne $cfg.wake -and $cfg.wake -isnot [bool]) {
        throw "'wake' in the config must be true or false."
    }
    $doWake = if ($wakeAt -gt $noWakeAt) { [bool]$Wake }
          elseif ($noWakeAt -gt $wakeAt) { -not $NoWake }
            else                         { [bool]$cfg.wake }   # neither was passed

    $SshUser = Get-Setting $SshUser $cfg.user 'user'
    if (-not $PSBoundParameters.ContainsKey('MaxWait')) {
        $MaxWait = if ($cfg.maxWait) { $cfg.maxWait } else { 90 }
    }

    if (($Lan -and $Wan) -or ($Lan -and $Mode -eq 'wan') -or ($Wan -and $Mode -eq 'lan')) {
        throw "Choose either LAN or WAN, not both."
    }
    if ($Lan) { $Mode = 'lan' }
    if ($Wan) { $Mode = 'wan' }

    if (-not $Action) {
        $key = Read-Choice -Prompt "Select action:" -Options @(
            "[1] Wake-on-LAN/WAN",
            "[2] Sleep-on-LAN/WAN"
            "[3] SSH ($SshUser)",
            "[4] RDP (direct)",
            "[5] RDP over SSH tunnel (WAN)",
        )
        $Action = @('wake', 'sleep', 'ssh', 'rdp', 'rdp-ssh')[[int]$key - 1]
    }

    if (-not $Mode -and -not $HostName) {
        $key = Read-Choice -Prompt "Select connection mode:" -Options @(
            "[1] LAN ($($cfg.local.host))",
            "[2] WAN ($($cfg.public.host))"
        )
        $Mode = if ($key -eq '1') { 'lan' } else { 'wan' }
    }

    # The MAC is only required for wake and sleep
    if ($Action -in 'wake', 'sleep' -or $doWake) {
        $MAC = Get-Setting $MAC $cfg.mac 'mac'
    }

    # On the LAN there is nothing to tunnel through
    if ($Action -eq 'rdp-ssh') {
        if ($Mode -eq 'lan') { $Action = 'rdp' } else { $Mode = 'wan' }
    }

    # SSH port used as the readiness check
    $section = if ($Mode -eq 'wan') { 'public' } else { 'local' }

    switch ($Action) {
        'wake' {
            $probe = Get-Setting $SshPort $cfg.$section.sshPort "$section.sshPort"
            if (-not (Invoke-Wake -ProbePort $probe -WolPortOverride $Port)) { $script:ExitCode = 1 }
        }
        'sleep' {
            $probe = Get-Setting $SshPort $cfg.$section.sshPort "$section.sshPort"
            if (-not (Invoke-Sleep -ProbePort $probe -WolPortOverride $Port)) { $script:ExitCode = 1 }
        }
        'ssh' {
            $target = Resolve-Target -PortKey 'sshPort' -PortOverride $Port
            if ($doWake -and -not (Invoke-Wake -ProbePort $target.Port)) {
                throw "Host did not come online. Use -NoWake to skip this check."
            }
            Invoke-Ssh -TargetHost $target.Host -TargetPort $target.Port
        }
        'rdp' {
            $target = Resolve-Target -PortKey 'rdpPort' -PortOverride $Port
            if ($doWake -and -not (Invoke-Wake -ProbePort $target.Port)) {
                throw "Host did not come online. Use -NoWake to skip this check."
            }
            Invoke-Rdp -TargetHost $target.Host -TargetPort $target.Port
        }
        'rdp-ssh' { Invoke-RdpSsh }
    }
} catch {
    Write-Host "`nERROR: $($_.Exception.Message)" -ForegroundColor Red
    $script:ExitCode = 1
}

exit $script:ExitCode
