# .MAN  'debian-man.ps1'

[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ArgumentCompleter({
        param($command, $parameter, $word)
        'wake', 'sleep', 'ssh', 'scp', 'rdp', 'srdp', 'status', 'help' -like "$word*"
    })]
    [string]$Action = '',

    [Parameter(Position = 1)]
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

    [Alias('i', 'Identity', 'Key')]
    [string]$SshKey,

    [ValidateRange(1, 65535)]
    [int]$SshPort,

    [ValidateRange(1, 65535)]
    [int]$TunnelPort,
    
    [switch]$Lan,       # set mode as lan
    [switch]$Wan,       # set mode as wan
    [switch]$Wake,      # wake before connecting
    [switch]$NoWake,    # don't wake before connecting

    [Alias('c')]
    [string]$Config,

    [Alias('args')]
    [string]$ActionArgs = ''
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

    Write-Out $Prompt
    $validKeys = [string[]](1..$Options.Count)
    foreach ($i in $validKeys) { Write-Out "  [${GREEN}${BOLD}$i${RESET}] $($Options[$i-1])" }
    Write-Out "`nPress a number (or ${BRED}${BOLD}Esc${RESET} to cancel): " -nl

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

    Write-Out "Waiting for ${TargetHost}:$TargetPort (max ${MaxWait}s)..."
    $timer = [System.Diagnostics.Stopwatch]::StartNew(); $hits = 0
    while ($timer.Elapsed.TotalSeconds -lt $MaxWait) {
        if ((Test-TcpPort $TargetHost $TargetPort) -eq $Open) { $hits++ } else { $hits = 0 }
        if ($hits -ge $Times) {
            $state = if ($Open) { 'ONLINE' } else { 'OFFLINE' }
            Write-Out "`n${GREEN}$TargetHost is $state! (after $([int]$timer.Elapsed.TotalSeconds)s)"
            return $true
        }
        Write-Out '.' -nl
        Start-Sleep -Seconds 1
    }

    $state = if ($Open) { 'offline' } else { 'online' }
    Write-Out "`n${YELLOW}Timed out! $TargetHost is still $state."
    return $false
}

$script:GCloud = if ($env:OS -eq 'Windows_NT') { 'gcloud.cmd' } else { 'gcloud' }

function Test-GCloudShell {
    param([string]$TargetHost)
    return ($TargetHost -eq 'gcloud-shell')
}
function Get-GCloudEnvironment {
    $token = & $script:GCloud auth print-access-token
    if ($LASTEXITCODE -ne 0) { throw "gcloud isn't logged in. Run 'gcloud auth login'." }
    Invoke-RestMethod -Uri 'https://cloudshell.googleapis.com/v1/users/me/environments/default' -Headers @{ Authorization = "Bearer $token" }
}

# Starts Cloud Shell, then points the normal ssh/scp code at it
function Connect-GCloudShell {
    $cacheFile  = Join-Path ([IO.Path]::GetTempPath()) 'gcloud-shell.json'
    $knownHosts = Join-Path $HOME '.ssh/gcloud_known_hosts'
    $shell = $null

    # Fast path: reuse the last address if it still answers
    if (Test-Path -LiteralPath $cacheFile) {
        try { $shell = Get-Content -LiteralPath $cacheFile -Raw | ConvertFrom-Json } catch { }
        if ($shell -and -not (Test-TcpPort $shell.sshHost $shell.sshPort)) { $shell = $null }
    }

    if (-not $shell) {
        Write-Out "`nStarting Cloud Shell..."
        & $script:GCloud cloud-shell ssh --authorize-session --command=true
        if ($LASTEXITCODE -ne 0) { throw "Could not start Cloud Shell (exit code $LASTEXITCODE)." }

        $shell = Get-GCloudEnvironment
        if ($shell.state -ne 'RUNNING') { throw "Cloud Shell is $($shell.state), not RUNNING." }

        # New address: forget the old host key
        Remove-Item -LiteralPath $knownHosts -ErrorAction SilentlyContinue
        $shell | Select-Object sshHost, sshPort, sshUsername | ConvertTo-Json | Set-Content -LiteralPath $cacheFile
    }

    $script:HostName = $shell.sshHost
    $script:SshPort  = $shell.sshPort
    foreach ($name in 'local', 'public') {
        if ($script:cfg.$name) { $script:cfg.$name | Add-Member -NotePropertyName sshPort -NotePropertyValue $shell.sshPort -Force }
    }
    if (-not $script:PSBoundParameters.ContainsKey('SshUser')) { $script:SshUser = $shell.sshUsername }

    $key = if ($script:PSBoundParameters.ContainsKey('SshKey')) { $script:SshKey } else { Join-Path $HOME '.ssh/google_compute_engine' }
    if (-not (Test-Path -LiteralPath $key)) { throw "SSH key not found: $key" }
    $script:Identity = "-i `"$key`" -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=~/.ssh/gcloud_known_hosts"
}

function Start-Bin {
    param(
        [ValidateSet('ssh', 'scp', 'mstsc', 'gcloud')][string]$Bin,
        [string]$Argument,
        [string]$TargetHost = ''
    )

    $procBin  = $Bin
    $procArgs = "$Argument $TargetHost"

    Write-Debug "$procBin|$procArgs"
    $proc = Start-Process -FilePath $procBin -ArgumentList $procArgs -NoNewWindow -Wait -PassThru
    $script:ExitCode = $proc.ExitCode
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
        Write-Out "`n${GREEN}$($target.Host):$ProbePort is already online."
        return $true
    }

    # On LAN use broadcast
    $destination = $target.Host
    if ($Mode -eq 'lan' -and $cfg.broadcast) { $destination = $cfg.broadcast }

    Write-Out "`nSending ${BLUE}Wake-on-$label${RESET} magic packet to ${destination}:$($target.Port)..."
    Send-MagicPacket -MacAddress $MAC -Destination $destination -DestinationPort $target.Port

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
    if (-not (Start-Wake -ProbePort (Get-ProbePort) -WolPortOverride $Port)) { $script:ExitCode = 1 }
}

# Sends Sleep packet and awaits a response
function Invoke-Sleep {
    $probePort = Get-ProbePort
    $target    = Resolve-Target -PortKey 'wolPort' -PortOverride $Port
    $label     = if ($Mode) { $Mode.ToUpper() } else { 'CUSTOM' }
    $wasOnline = Test-TcpPort $target.Host $probePort

    # On LAN use broadcast
    $destination = $target.Host
    if ($Mode -eq 'lan' -and $cfg.broadcast) { $destination = $cfg.broadcast }

    Write-Out "`nSending ${BLUE}Sleep-on-$label${RESET} magic packet to ${destination}:$($target.Port)..."
    Send-MagicPacket -MacAddress $MAC -Destination $destination -DestinationPort $target.Port -Reverse

    if (-not $wasOnline) {
        Write-Out "${YELLOW}Packet sent, but $($target.Host):$probePort wasn't answering, so I can't confirm it."
        return
    }

    # Two misses in a row, so one dropped connection doesn't count
    if (-not (Wait-TcpPort $target.Host $probePort -Open $false -Times 2)) { $script:ExitCode = 1 }
}

# Must NOT be captured or return a value, or ssh output gets swallowed
function Invoke-Ssh {
    $target = Resolve-Target -PortKey 'sshPort' -PortOverride $Port
    Invoke-WakeIf -ProbePort $target.Port

    Write-Out "`nConnecting to $SshUser@$($target.Host):$($target.Port)..."
    Start-Bin ssh "-p $($target.Port) -l `"$SshUser`" $Identity $ActionArgs" -TargetHost $target.Host
}

# A path starting with ':' is on the host. Prompts for any missing path.
function Invoke-Scp {
    $source = if ($From) { $From } else { (Read-Host "Copy from").Trim('"') }
    $dest   = if ($To)   { $To }   else { (Read-Host "Copy to").Trim('"') }

    # Check the paths before spending time on a wake
    if (-not $source -or -not $dest) { throw "scp needs both -From and -To." }
    if ($source.StartsWith(':') -eq $dest.StartsWith(':')) {
        throw "Exactly one of -From / -To must be a host path (start it with ':')."
    }

    $target = Resolve-Target -PortKey 'sshPort' -PortOverride $Port
    Invoke-WakeIf -ProbePort $target.Port

    if ($source.StartsWith(':')) { $source = "$($target.Host)$source" }
    if ($dest.StartsWith(':'))   { $dest   = "$($target.Host)$dest" }

    # Double any trailing backslashes so the closing quote survives
    $source = $source -replace '(\\+)$', '\\'
    $dest   = $dest   -replace '(\\+)$', '\\'

    Write-Out "`nCopying $source -> $dest"
    Start-Bin scp "-r -P $($target.Port) -o `"User=$SshUser`" $Identity $ActionArgs" -TargetHost "`"$source`" `"$dest`""
}

function Invoke-Rdp {
    $target = Resolve-Target -PortKey 'rdpPort' -PortOverride $Port
    Invoke-WakeIf -ProbePort $target.Port

    $address = "$($target.Host):$($target.Port)"
    Write-Out "`nConnecting to ${BLUE}$address${RESET}..."
    Start-Bin mstsc "/v:$address $ActionArgs"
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

    Write-Out "`nConnecting to ${MAGENTA}$SshUser@$address${RESET}..."
    try {
        Start-Bin mstsc "`"$rdpFile`""
    } finally {
        Remove-Item -LiteralPath $rdpFile -ErrorAction SilentlyContinue
    }
}

# Runs ssh inside this console. Returns the process once the tunnel is listening,
# or $null if the user gives up. ssh only opens the port after a successful login.
function Start-Tunnel {
    param([string]$SshArgs, [int]$LocalPort, [string]$TargetHost)

    $procBin  = 'ssh'
    $procArgs = "$SshArgs $TargetHost"

    while ($true) {
        Write-Debug "$procBin|$procArgs"
        $proc = Start-Process -FilePath $procBin -ArgumentList $procArgs -NoNewWindow -PassThru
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

        Write-Out "`n${YELLOW}SSH tunnel failed (exit code $($proc.ExitCode))."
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
            Write-Out "`nReusing existing tunnel on port $localPort."
        } else {
            Invoke-WakeIf -ProbePort $effSshPort

            Write-Out "`nStarting SSH tunnel to $SshUser@${sshHost}:${effSshPort}..."
            $sshArgs = "-N -o ExitOnForwardFailure=yes -o ConnectTimeout=15 -o ServerAliveInterval=30 " +
                       "$Identity -L $forward -p $effSshPort -l `"$SshUser`" $ActionArgs"
            $tunnel = Start-Tunnel -SshArgs $sshArgs -LocalPort $localPort -TargetHost $sshHost
            if (-not $tunnel) { throw "Cancelled: no SSH tunnel." }
            Write-Out "`n${GREEN}Tunnel is up."
        }

        Invoke-RdpFile -TargetHost $rdpHost -TargetPort $localPort
    } finally {
        # Close only a tunnel that this run started
        if ($tunnel -and -not $tunnel.HasExited) { Stop-Process -Id $tunnel.Id }
    }
}

function Invoke-Status {
    $h = [ordered]@{}

    if ($isGCloud) {
        $h['Cloud Shell'] = "${BOLD}$((Get-GCloudEnvironment).state)${RESET}"
    } else {
        foreach ($name in 'sshPort', 'rdpPort') {
            $target = Resolve-Target -PortKey $name
            $up = Test-TcpPort $target.Host $target.Port
    
            $state = if ($up) { "${GREEN}ONLINE" } else { "${RED}OFFLINE" }
            $h["$($target.Host):$($target.Port)"] = "${BOLD}$state${RESET}"
        }
    }

    [pscustomobject]$h | Format-List | Write-Out
}

# ---------------------------------------------------------
# Entrypoint
# ---------------------------------------------------------
# Follow all symlinks to the final real file (falls back to itself if not a symlink)
$item = Get-Item -LiteralPath $PSCommandPath
$script:File = if ($item.LinkTarget) { $item.ResolveLinkTarget($true) } else { $item }
$script:Root = Split-Path -Parent $script:File.FullName

. (Join-Path $script:Root <# .ANSI #> 'debian-ansi.ps1')
. (Join-Path $script:Root <# .HELP #> 'debian-help.ps1')

$completer = $MyInvocation.MyCommand.Parameters['Action'].Attributes |
    Where-Object { $_ -is [System.Management.Automation.ArgumentCompleterAttribute] }

# An empty word matches everything, so this returns the whole list
$valid = & $completer.ScriptBlock

if ($Action -and $Action -notin $valid) {
    Write-Out "${RED}Unknown action '$Action'.`n"
    Show-Help
    exit 1
}

if ($Action -eq 'help') {
    Show-Help
    exit 0
}

try {    
    # "scp -wan source dest": the paths landed one slot early, so shift them
    if ($Mode -notin '', 'lan', 'wan') {
        if ($Action -ne 'scp') { throw "Mode must be lan or wan, not '$Mode'." }
        if ($From -and $To) { throw "Too many paths for scp." }
        if ($To) { $From = $Mode }
        else     { $From, $To = $Mode, $From }
        $Mode = ''
    }

    if (($Lan -and $Wan) -or ($Lan -and $Mode -eq 'wan') -or ($Wan -and $Mode -eq 'lan')) {
        throw "Choose either LAN or WAN, not both."
    }
    if ($Lan) { $Mode = 'lan' }
    if ($Wan) { $Mode = 'wan' }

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

    if (-not $PSBoundParameters.ContainsKey('MaxWait')) {
        $MaxWait = if ($cfg.maxWait) { $cfg.maxWait } else { 90 }
    }

    $SshUser = Get-Setting $SshUser $cfg.user 'user'
    $SshKey = if ($SshKey) { $SshKey } else { $cfg.key }
    $Identity = if (-not $SshKey) { '' } else {
        if (-not (Test-Path -LiteralPath $SshKey)) {
            throw "SSH key file not found: $SshKey"
        }
        "-i `"$SshKey`""
    }

    if (-not $Action) {
        $menu = [ordered]@{
            wake   = 'Wake-on-LAN/WAN'
            sleep  = 'Sleep-on-LAN/WAN'
            ssh    = "SSH ($SshUser)"
            scp    = "SCP ($SshUser)"
            rdp    = 'RDP (direct)'
            srdp   = 'RDP (tunnel)'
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

    $section    = if ($Mode -eq 'wan') { 'public' } else { 'local' }
    $targetName = if ($HostName) { $HostName } else { $cfg.$section.host }
    $isGCloud   = Test-GCloudShell $targetName
    
    if ($isGCloud) {
        if ($Action -in 'sleep', 'rdp') { throw "'$Action' doesn't work with Cloud Shell." }
        $doWake = $false
        if ($Action -ne 'status') { Connect-GCloudShell }
    } elseif ($Action -eq 'srdp') {
        # On the LAN there is nothing to tunnel through
        if ($Mode -eq 'lan') { $Action = 'rdp' }
        else { $Mode = 'wan'; $section = 'public' }
    }

    # The MAC is only needed when a magic packet can be sent
    if (-not $isGCloud -and ($Action -in 'wake', 'sleep' -or ($doWake -and $Action -ne 'status'))) {
        $MAC = Get-Setting $MAC $cfg.mac 'mac'
    }

    if ($PSBoundParameters.ContainsKey('Debug')) {
        $h = [ordered]@{}
        foreach ($name in
            'Action', 'Mode', 'doWake', 'HostName', 'Port', 'MaxWait',
            'SshUser', 'SshKey', 'SshPort', 'TunnelPort', 'MAC', 'ActionArgs'
        ) { $h[$name] = Get-Variable -Name $name -ValueOnly }
        [pscustomobject]$h | Format-List | Out-Host
    }

    & "Invoke-$Action"
} catch {
    Write-Out "`n${RED}ERROR: $($_.Exception.Message)"
    $script:ExitCode = 1
}

exit $script:ExitCode
