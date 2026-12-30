# .MAN  'debian-man.ps1'

[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('wake', 'sleep', 'ssh', 'scp', 'rdp', 'srdp', 'status', 'help', '')]
    [string]$Action = '',

    [Parameter(Position = 1)]
    [ValidateSet('lan', 'wan', '')]
    [string]$Mode = '',

    [Parameter(Position = 2)]
    [string]$From,

    [Parameter(Position = 3)]
    [string]$To,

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
    [switch]$Wake,      # wake before connecting
    [switch]$NoWake,    # don't wake before connecting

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

    Write-Host $Prompt
    $validKeys = [string[]](1..$Options.Count)
    foreach ($i in $validKeys) { Write-Host "  [$i] $($Options[$i-1])" }
    Write-Host "`nPress $($validKeys -join ', ') (Esc to cancel): " -NoNewline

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

    return [pscustomobject]@{
        Host = Get-Setting $HostName     $cfg.$section.host     "$section.host"
        Port = Get-Setting $PortOverride $cfg.$section.$PortKey "$section.$PortKey"
    }
}

# Port that tells whether the host is up, for wake and sleep
function Get-ProbePort {
    Get-Setting $SshPort $cfg.$section.sshPort "$section.sshPort"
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

# Polls until the port is in the wanted state for $Times checks in a row
function Wait-TcpPort {
    param([string]$TargetHost, [int]$TargetPort, [bool]$Open, [int]$Times = 1)

    Write-Host "Waiting for ${TargetHost}:$TargetPort (max ${MaxWait}s)..."
    $timer = [System.Diagnostics.Stopwatch]::StartNew()
    $hits = 0
    while ($timer.Elapsed.TotalSeconds -lt $MaxWait) {
        if ((Test-TcpPort $TargetHost $TargetPort) -eq $Open) { $hits++ } else { $hits = 0 }
        if ($hits -ge $Times) {
            $state = if ($Open) { 'ONLINE' } else { 'OFFLINE' }
            Write-Host "`n$TargetHost is $state! (after $([int]$timer.Elapsed.TotalSeconds)s)" -ForegroundColor Green
            return $true
        }
        Write-Host "." -NoNewline
        Start-Sleep -Seconds 1
    }

    $state = if ($Open) { 'offline' } else { 'online' }
    Write-Host "`nTimed out! $TargetHost is still $state." -ForegroundColor Yellow
    return $false
}

# ---------------------------------------------------------
# Wake / Sleep
# ---------------------------------------------------------
function Send-MagicPacket {
    param([string]$MacAddress, [string]$Destination, [int]$DestinationPort, [switch]$Reverse)

    $hex = $MacAddress -replace '[-:.\s]', ''
    if ($hex -notmatch '^[0-9a-fA-F]{12}$') { throw "Invalid MAC address: '$MacAddress'" }
    $macBytes = [byte[]](0..5 | ForEach-Object { [Convert]::ToByte($hex.Substring($_ * 2, 2), 16) })
    if ($Reverse) { [array]::Reverse($macBytes) }   # the sleep daemon listens for this
    $packet = [byte[]]((,0xFF * 6) + ($macBytes * 16))

    $udp = [System.Net.Sockets.UdpClient]::new()
    try {
        $udp.EnableBroadcast = $true
        [void]$udp.Send($packet, $packet.Length, $Destination, $DestinationPort)
    } finally {
        $udp.Dispose()
    }
}

# Sends Wake packet and returns $true once $ProbePort answers, $false on timeout
function Start-Wake {
    param([int]$ProbePort, [int]$WolPortOverride)

    $target = Resolve-Target -PortKey 'wolPort' -PortOverride $WolPortOverride
    $label  = if ($Mode) { $Mode.ToUpper() } else { 'CUSTOM' }

    if (Test-TcpPort $target.Host $ProbePort) {
        Write-Host "`n$($target.Host):$ProbePort is already online." -ForegroundColor Green
        return $true
    }

    # A sleeping PC can't answer ARP, so on the LAN the packet must be broadcast
    $destination = $target.Host
    if ($Mode -eq 'lan' -and $cfg.broadcast) { $destination = $cfg.broadcast }

    Write-Host "`nSending Wake-on-$label magic packet to ${destination}:$($target.Port)..."
    Send-MagicPacket -MacAddress $MAC -Destination $destination -DestinationPort $target.Port

    return Wait-TcpPort $target.Host $ProbePort -Open $true
}

function Invoke-Wake {
    if (-not (Start-Wake -ProbePort (Get-ProbePort) -WolPortOverride $Port)) { $script:ExitCode = 1 }
}

# Wakes first, only if asked to
function Invoke-WakeIf {
    param([int]$ProbePort)
    if ($doWake -and -not (Start-Wake -ProbePort $ProbePort)) {
        throw "Host did not come online. Use -NoWake to skip this check."
    }
}

# Sends Sleep packet and returns $true once $ProbePort stop answering, $false on timeout
function Invoke-Sleep {
    $probePort = Get-ProbePort
    $target    = Resolve-Target -PortKey 'wolPort' -PortOverride $Port
    $label     = if ($Mode) { $Mode.ToUpper() } else { 'CUSTOM' }
    $wasOnline = Test-TcpPort $target.Host $probePort

    Write-Host "`nSending Sleep-on-$label magic packet to $($target.Host):$($target.Port)..."
    Send-MagicPacket -MacAddress $MAC -Destination $target.Host -DestinationPort $target.Port -Reverse

    if (-not $wasOnline) {
        Write-Host "Packet sent, but $($target.Host):$probePort wasn't answering, so I can't confirm it." -ForegroundColor Yellow
        return
    }

    # Two misses in a row, so one dropped connection doesn't count
    if (-not (Wait-TcpPort $target.Host $probePort -Open $false -Times 2)) { $script:ExitCode = 1 }
}

# Must NOT be captured or return a value, or ssh output gets swallowed
function Invoke-Ssh {
    $target = Resolve-Target -PortKey 'sshPort' -PortOverride $Port
    Invoke-WakeIf -ProbePort $target.Port

    Write-Host "`nConnecting to $SshUser@$($target.Host):$($target.Port)..."
    ssh -p $target.Port -l $SshUser $target.Host
    $script:ExitCode = $LASTEXITCODE
}

# A path starting with ':' is on the host. Prompts for any missing path.
function Invoke-Scp {
    $source = if ($From) { $From } else { (Read-Host "Copy from (start host paths with :)").Trim('"') }
    $dest   = if ($To)   { $To }   else { (Read-Host "Copy to (start host paths with :)").Trim('"') }

    # Check the paths before spending time on a wake
    if (-not $source -or -not $dest) { throw "scp needs both -From and -To." }
    if ($source.StartsWith(':') -eq $dest.StartsWith(':')) {
        throw "Exactly one of -From / -To must be a host path (start it with :)."
    }

    $target = Resolve-Target -PortKey 'sshPort' -PortOverride $Port
    Invoke-WakeIf -ProbePort $target.Port

    if ($source.StartsWith(':')) { $source = "$($target.Host)$source" }
    if ($dest.StartsWith(':'))   { $dest   = "$($target.Host)$dest" }

    Write-Host "`nCopying $source -> $dest"
    scp -r -P $target.Port -o "User=$SshUser" $source $dest
    $script:ExitCode = $LASTEXITCODE
}

function Start-Mstsc {
    param([string]$Argument)
    $proc = Start-Process -FilePath 'mstsc' -ArgumentList $Argument -Wait -PassThru
    $script:ExitCode = $proc.ExitCode
}

function Invoke-Rdp {
    $target = Resolve-Target -PortKey 'rdpPort' -PortOverride $Port
    Invoke-WakeIf -ProbePort $target.Port

    $address = "$($target.Host):$($target.Port)"
    Write-Host "`nConnecting to $address..."
    Start-Mstsc "/v:$address"
}

# Used by srdp only: an .rdp file lets us prefill the username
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
        Start-Mstsc "`"$rdpFile`""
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

# Only reached in WAN mode (LAN srdp is redirected to rdp)
function Invoke-SRdp {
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
            Invoke-WakeIf -ProbePort $effSshPort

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

function Invoke-Status {
    $ESC = [char]27
    $GREEN = 92; $RED = 91; $h = [ordered]@{}

    foreach ($name in 'sshPort', 'rdpPort') {
        $target = Resolve-Target -PortKey $name
        $up = Test-TcpPort $target.Host $target.Port

        $state = if ($up) { "${GREEN}mONLINE" } else { "${RED}mOFFLINE" }
        $h["$($target.Host):$($target.Port)"] = "$ESC[1;$state$ESC[0m"
    }

    [pscustomobject]$h | Format-List | Out-Host
}

# ---------------------------------------------------------
# Entrypoint
# ---------------------------------------------------------
# Follow all symlinks to the final real file (falls back to itself if not a symlink)
$item = Get-Item -LiteralPath $PSCommandPath
$script:File = if ($item.LinkTarget) { $item.ResolveLinkTarget($true) } else { $item }
$script:Root = Split-Path -Parent $script:File.FullName

if ($Action -eq 'help') {
    . (Join-Path $script:Root <# .HELP #> 'debian-help.ps1')
    Show-Help
    exit 0
}

try {
    if (-not $Config) { $Config = Join-Path $script:Root 'config.json' }
    $cfg = Get-Config -Path $Config

    # Command line beats config; a missing config value means false
    if ($null -ne $cfg.wake -and $cfg.wake -isnot [bool]) {
        throw "'wake' in the config must be true or false."
    }
    $keys     = @($PSBoundParameters.Keys)
    $wakeAt   = $keys.IndexOf('Wake')
    $noWakeAt = $keys.IndexOf('NoWake')
    $doWake   = if ($wakeAt -gt $noWakeAt) { [bool]$Wake }
            elseif ($noWakeAt -gt $wakeAt) { -not $NoWake }
              else                         { [bool]$cfg.wake }

    $SshUser = Get-Setting $SshUser $cfg.user 'user'
    if (-not $PSBoundParameters.ContainsKey('MaxWait')) {
        $MaxWait = if ($cfg.maxWait) { $cfg.maxWait } else { 90 }
    }

    if (($Lan -and $Wan) -or ($Lan -and $Mode -eq 'wan') -or ($Wan -and $Mode -eq 'lan')) {
        throw "Choose either LAN or WAN, not both."
    }
    if ($Lan) { $Mode = 'lan' }
    if ($Wan) { $Mode = 'wan' }

    # TODO: replace options with an object
    if (-not $Action) {
        $menu = [ordered]@{
            wake   = 'Wake-on-LAN/WAN'
            sleep  = 'Sleep-on-LAN/WAN'
            ssh    = "SSH ($SshUser)"
            scp    = "SCP ($SshUser)"
            rdp    = 'RDP (direct)'
            srdp   = 'RDP over SSH tunnel (WAN)'
            status = 'Status'
        }
        $key    = Read-Choice -Prompt "Select action:" -Options @($menu.Values)
        $Action = @($menu.Keys)[[int]$key - 1]
    }

    if (-not $Mode -and -not $HostName) {
        $key = Read-Choice -Prompt "Select connection mode:" -Options @(
            "LAN ($($cfg.local.host))",
            "WAN ($($cfg.public.host))"
        )
        $Mode = if ($key -eq '1') { 'lan' } else { 'wan' }
    }

    # On the LAN there is nothing to tunnel through
    if ($Action -eq 'srdp') {
        if ($Mode -eq 'lan') { $Action = 'rdp' } else { $Mode = 'wan' }
    }

    # The MAC is only needed when a magic packet can be sent
    if ($Action -in 'wake', 'sleep' -or ($doWake -and $Action -ne 'status')) {
        $MAC = Get-Setting $MAC $cfg.mac 'mac'
    }

    # SSH port used as the readiness check
    $section = if ($Mode -eq 'wan') { 'public' } else { 'local' }

    if ($PSBoundParameters.ContainsKey('Debug')) {
        $h = [ordered]@{}
         foreach ($name in
            'Action', 'Mode', 'doWake', 'HostName', 'Port',
			'SshUser', 'SshPort', 'TunnelPort', 'MAC', 'MaxWait'
        ) { $h[$name] = Get-Variable -Name $name -ValueOnly }
        [pscustomobject]$h | Format-Table -AutoSize -Wrap | Out-Host
    }

    $fn = Get-Item Function:Invoke-${Action} -ErrorAction SilentlyContinue
    if ($fn -and $fn.ScriptBlock.File -eq $PSCommandPath) { & $fn }
    else { throw "Invoke-${Action} action is not yet defined!" }
} catch {
    Write-Host "`nERROR: $($_.Exception.Message)" -ForegroundColor Red
    $script:ExitCode = 1
}

exit $script:ExitCode
