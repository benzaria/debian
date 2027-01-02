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

    [Alias('u')]
    [string]$User,

    [Alias('h', 'Host')]
    [string]$HostName,

    [Alias('p')]
    [ValidateRange(1, 65535)]
    [int]$Port,

    [Alias('i', 'Identity')]
    [string]$Key,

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
    [string]$Config,

    [Alias('args')]
    [string]$ActionArgs

    # [switch]$Verbose,
    # [switch]$Debug
)

$ErrorActionPreference = 'Stop'
$script:ExitCode = 0

$script:Params  = $PSBoundParameters
$Verbose = $Params.ContainsKey('Verbose')
$Debug = $Params.ContainsKey('Debug')
if ($Debug) { $DebugPreference = 'Continue' }

# ---------------------------------------------------------
# Helpers
# ---------------------------------------------------------
function Get-Config {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { throw "Config file not found: $Path" }
    try   { return Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json }
    catch { throw "Config file is not valid JSON: $Path`n$_" }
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

    $oldCtrlC = [Console]::TreatControlCAsInput
    try {
        [Console]::TreatControlCAsInput = $true
        do {
            $info   = [Console]::ReadKey($true)
            $choice = $info.KeyChar.ToString()
            $cancel = $info.Key -eq [ConsoleKey]::Escape -or [int]$info.KeyChar -eq <# Ctrl+C #> 3
        } while (-not $cancel -and $choice -notin $validKeys)
    } finally {
        [Console]::TreatControlCAsInput = $oldCtrlC
    }

    $lines = 2 + $Options.Count
    if (-not $Verbose) { Write-Out -nl "$ESC[${lines}F$ESC[J" }

    if ($cancel) { exit 130 }
    return $choice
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

function Build-Connection {
    param([string]$HostName, [int]$Port, [string]$User)

    $ifUser = if ($User) { "${BGREEN}$User${GRAY}@" } else { '' }
    $ifPort = if ($Port) { "${GRAY}:${BMAGENTA}$Port" } else { '' }

    "$ifUser${Cyan}$HostName$ifPort${RESET}"
}

function Write-Connection {
    param([string]$HostName, [int]$Port, [string]$User)
    Write-Out "`nConnecting to $(Build-Connection $HostName $Port $User)..."
}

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

    Write-Out "Waiting for $(Build-Connection $TargetHost $TargetPort) (max ${MaxWait}s)..." -nl
    $timer = [System.Diagnostics.Stopwatch]::StartNew(); $hits = 0
    while ($timer.Elapsed.TotalSeconds -lt $MaxWait) {
        if ((Test-TcpPort $TargetHost $TargetPort) -eq $Open) { $hits++ } else { $hits = 0 }
        if ($hits -ge $Times) {
            $state = if ($Open) { 'ONLINE' } else { 'OFFLINE' }
            Write-Out "done`n$(Build-Connection $TargetHost) ${GREEN}is $state! (after $([int]$timer.Elapsed.TotalSeconds)s)"
            return $true
        }
        Write-Out '.' -nl
        Start-Sleep -Seconds 1
    }

    $state = if ($Open) { 'offline' } else { 'online' }
    Write-Out "done`n${YELLOW}Timed out! $(Build-Connection $TargetHost) ${YELLOW}is still $state."
    return $false
}

$script:GCloudCmd = if ($env:OS -eq 'Windows_NT') { 'gcloud.ps1' } else { 'gcloud' }
$script:GShellCmd = 'true'

function Test-GCloudShell {
    param([string]$TargetHost)
    return ($TargetHost -eq 'gcloud-shell')
}

# True only if the machine at that address has the expected host key and accepts our key
function Test-GCloudLogin {
    param($Shell, [string]$KnownHosts, [string]$Key, [string]$HostKeyCheck)
    Write-Debug "$Shell, $KnownHosts, $Key, $HostKeyCheck"

    $ErrorActionPreference = 'Continue'   # 5.1 would throw on redirected ssh errors
    ssh -i $Key -p $Shell.sshPort -l $Shell.sshUsername -n -T `
        -o BatchMode=yes -o ConnectTimeout=5 -o IdentitiesOnly=yes `
        -o "StrictHostKeyChecking=$HostKeyCheck" -o "UserKnownHostsFile=$KnownHosts" `
        $Shell.sshHost $script:GShellCmd 2>&1 | Write-Verbose

    return $LASTEXITCODE -eq 0
}

function Invoke-GCloudApi {
    param([string]$Suffix = '', [string]$Method = 'Get')

    $token = & $script:GCloudCmd auth print-access-token
    if ($LASTEXITCODE -ne 0) { throw "gcloud isn't logged in. Run 'gcloud auth login'." }

    $request = @{
        Uri         = "https://cloudshell.googleapis.com/v1/users/me/environments/default$Suffix"
        Method      = $Method
        Headers     = @{ Authorization = "Bearer $token" }
        ErrorAction = 'Stop'
    }
    if ($Method -eq 'Post') { $request.Body = '{}'; $request.ContentType = 'application/json' }
    Invoke-RestMethod @request
}

function Get-GCloudEnvironment {
    $ErrorActionPreference = 'Continue'   # gcloud writes progress to stderr
    $output = & $script:GCloudCmd cloud-shell ssh --authorize-session --quiet --command=$script:GShellCmd 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Could not start Cloud Shell:`n$($output -join "`n")" }
    Write-Verbose ($output -join "`n")
    Invoke-GCloudApi
}

# Starts Cloud Shell, then points the normal ssh/scp code at it
function Connect-GCloudShell {
    $cacheFile  = Join-Path $env:TEMP 'gcloud-shell.json'
    $knownHosts = Join-Path $HOME '.ssh/gcloud_known_hosts'
    $key = if ($Params.ContainsKey('Key')) { $script:Key }
         else { Join-Path $HOME '.ssh/google_compute_engine' }

    $shell = $null

    # Fast path: same host key as before, and our SSH key still works
    if ((Test-Path -LiteralPath $cacheFile) -and (Test-Path -LiteralPath $knownHosts) -and (Test-Path -LiteralPath $key)) {
        try { $shell = Get-Content -LiteralPath $cacheFile -Raw | ConvertFrom-Json } catch { }
        if ($shell -and -not (Test-GCloudLogin $shell $knownHosts $key 'yes')) { $shell = $null }
    }

    if (-not $shell) {
        Remove-Item -LiteralPath $cacheFile, $knownHosts -ErrorAction SilentlyContinue

        Write-Out "`nStarting Cloud Shell..."
        $shell = Get-GCloudEnvironment

        if ($shell.state -ne 'RUNNING') { throw "Cloud Shell is $($shell.state), not RUNNING." }
        if (-not (Test-Path -LiteralPath $key)) { throw "SSH key not found: $key" }

        # Save the new host key, then cache the address only if the login works
        if (-not (Test-GCloudLogin $shell $knownHosts $key 'accept-new')) { throw "Cloud Shell started, but SSH login failed." }
        $shell | Select-Object sshHost, sshPort, sshUsername | ConvertTo-Json | Set-Content -LiteralPath $cacheFile -Encoding Unicode
    }

    $script:HostName = $shell.sshHost
    $script:SshPort  = $shell.sshPort
    foreach ($name in 'local', 'public') {
        if ($script:cfg.$name) { $script:cfg.$name | Add-Member -NotePropertyName sshPort -NotePropertyValue $shell.sshPort -Force }
    }
    if (-not $Params.ContainsKey('User')) { $script:User = $shell.sshUsername }
    $script:Identity = "-i `"$key`" -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes -o `"UserKnownHostsFile=$knownHosts`""
}

function Start-Bin {
    param(
        [ValidateSet('ssh', 'scp', 'mstsc', 'gcloud')][string]$Bin,
        [string]$Argument,
        [string]$TargetHost = ''
    )

    $procBin  = if ($Bin -eq 'gcloud') { "$Bin.cmd" } else { $Bin }
    $procArgs = "$Argument $TargetHost"

    Write-Debug "$procBin | $procArgs"
    $proc = Start-Process -FilePath $procBin -ArgumentList $procArgs -NoNewWindow -Wait -PassThru
    $null = $proc.Handle   # without this, ExitCode can be empty on 5.1
    $script:ExitCode = $proc.ExitCode
}

# ---------------------------------------------------------
# Wake / Sleep
# ---------------------------------------------------------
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
    Write-Out "`nSending ${BLUE}${Label}-on-$uMode${RESET} magic packet to $(Build-Connection $destination $Port)..." -nl

    $udp = [System.Net.Sockets.UdpClient]::new()
    try {
        $udp.EnableBroadcast = $true
        [void]$udp.Send($packet, $packet.Length, $destination, $Port)
    } finally {
        $udp.Dispose()
    }

    Write-Out 'done'
}

# Sends Wake packet and returns $true once $ProbePort answers, $false on timeout
function Start-Wake {
    param([int]$ProbePort, [int]$WolPortOverride)

    $target = Resolve-Target -PortKey 'wolPort' -PortOverride $WolPortOverride
    if (Test-TcpPort $target.Host $ProbePort) {
        Write-Out "`n$(Build-Connection $target.Host) ${GREEN}is already online."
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
        Write-Out "`n${GREEN}Cloud Shell start requested."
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
        Write-Out "${YELLOW}Packet sent, but $(Build-Connection $target.Host) ${YELLOW}wasn't answering, so I can't confirm it."
        return
    }

    # Two misses in a row, so one dropped connection doesn't count
    if (-not (Wait-TcpPort $target.Host $probePort -Open $false -Times 2)) { $script:ExitCode = 1 }
}

# Must NOT be captured or return a value, or ssh output gets swallowed
function Invoke-Ssh {
    $target = Resolve-Target -PortKey 'sshPort' -PortOverride $Port
    Invoke-WakeIf -ProbePort $target.Port

    Write-Connection $target.Host $target.Port $User
    Start-Bin ssh "-p $($target.Port) -l `"$User`" $Identity $ActionArgs" -TargetHost $target.Host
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

    Write-Out "`nCopying $source -> $dest"

    # Double any trailing backslashes so the closing quote survives
    $source = $source -replace '(\\+)$', '\\'
    $dest   = $dest   -replace '(\\+)$', '\\'

    Start-Bin scp "-r -P $($target.Port) -o `"User=$User`" $Identity $ActionArgs" -TargetHost "`"$source`" `"$dest`""
}

# Used by rdp/srdp: an .rdp file lets us prefill the username
function Start-Rdp {
    param([string]$TargetHost, [int]$TargetPort, [string]$Argument)

    $address = "${TargetHost}:${TargetPort}"
    $rdpFile = Join-Path $env:TEMP "remote_$PID.rdp"

    # authentication level 2 = warn if the server's identity can't be verified
    @(
        "full address:s:$address"
        "username:s:$User"
        "prompt for credentials:i:0"
        "authentication level:i:2"
    ) | Set-Content -LiteralPath $rdpFile -Encoding Unicode

    Write-Connection $TargetHost $TargetPort $User
    try {
        Start-Bin mstsc "`"$rdpFile`" $Argument"
    } finally {
        Remove-Item -LiteralPath $rdpFile -ErrorAction SilentlyContinue
    }
}

# Ensures an SSH tunnel is listening for RDP (reuses an existing matching one or starts a new one).
# Returns @{ Host; Port; Process } where Process is $null if an existing tunnel was reused.
function Start-Tunnel {
    $sshHost    = Get-Setting $HostName   $cfg.public.host       'public.host'
    $effSshPort = Get-Setting $SshPort    $cfg.public.sshPort    'public.sshPort'
    $localPort  = Get-Setting $TunnelPort $cfg.public.tunnelPort 'public.tunnelPort'
    $remotePort = Get-Setting $Port       $cfg.local.rdpPort     'local.rdpPort'

    # Optional hosts-file alias, only if it points to a loopback address
    $rdpHost   = 'localhost'
    $bindIp    = '127.0.0.1'
    $hostsPath = "$env:SystemRoot\System32\drivers\etc\hosts"
    foreach ($line in (Get-Content -LiteralPath $hostsPath -ErrorAction SilentlyContinue)) {
        if ($line -match '^\s*(127\.\d+\.\d+\.\d+)\s+([^#]*\s)?debian-tunnel(\s|#|$)') {
            $bindIp  = $Matches[1]
            $rdpHost = 'debian-tunnel'
            break
        }
    }

    $forward  = "${bindIp}:${localPort}:localhost:${remotePort}"
    $listener = Get-NetTCPConnection -LocalPort $localPort -State Listen -ErrorAction SilentlyContinue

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
        return [pscustomobject]@{
            Host    = $rdpHost
            Port    = $localPort
            Process = $null
        }
    }

    Invoke-WakeIf -ProbePort $effSshPort

    $procBin  = 'ssh'
    $procArgs = "-N -o ExitOnForwardFailure=yes -o ConnectTimeout=15 -o ServerAliveInterval=30 " +
                "$Identity -L $forward -p $effSshPort -l `"$User`" $ActionArgs $sshHost"

    Write-Debug "$procBin | $procArgs"

    while ($true) {
        Write-Out "`nStarting SSH tunnel to $(Build-Connection $sshHost $effSshPort $User)..." -nl
        $proc = Start-Process -FilePath $procBin -ArgumentList $procArgs -NoNewWindow -PassThru
        $null = $proc.Handle   # without this, ExitCode can be empty on 5.1
        $ready = $false

        try {
            while (-not $proc.HasExited -and -not $ready) {
                Start-Sleep -Milliseconds 500
                $ready = [bool](Get-NetTCPConnection -LocalPort $localPort -State Listen -ErrorAction SilentlyContinue)
            }
        } finally {
            if (-not $ready -and -not $proc.HasExited) { $proc.Kill() }
        }

        if ($ready -and -not $proc.HasExited) {
            Write-Out "done`n${GREEN}Tunnel is up."
            return [pscustomobject]@{
                Host    = $rdpHost
                Port    = $localPort
                Process = $proc
            }
        }

        Write-Out "`n${YELLOW}SSH tunnel failed (exit code $($proc.ExitCode))."
        if ((Read-Host "Try again? [Y/n]") -match '^\s*n') { throw "Cancelled: no SSH tunnel." }
    }
}

# LAN/WAN RDP for exposed ports
function Invoke-Rdp {
    $target = Resolve-Target -PortKey 'rdpPort' -PortOverride $Port
    Invoke-WakeIf -ProbePort $target.Port
    Start-Rdp $target.Host $target.Port $ActionArgs
}

# Only reached in WAN mode (LAN srdp is redirected to rdp)
function Invoke-SRdp {
    $tunnel = Start-Tunnel
    try {
        Start-Rdp -TargetHost $tunnel.Host -TargetPort $tunnel.Port
    } finally {
        # Close only a tunnel that this run started
        if ($tunnel.Process -and -not $tunnel.Process.HasExited) {
            Stop-Process -Id $tunnel.Process.Id
        }
    }
}

function Invoke-Status {
    $h = [ordered]@{}

    if ($isGCloud) {
        $state = (Invoke-GCloudApi).state
        $color = if ($state -eq 'RUNNING') { $GREEN } else { $RED }
        $h['Cloud Shell'] = "${BOLD}${color}$state${RESET}"
    } else {
        $ssh = Resolve-Target -PortKey 'sshPort'
        $state = if (Test-Ping $ssh.Host) { "${GREEN}REPLIES" } else { "${RED}NO REPLY" }
        $h["$($ssh.Host) (ping)"] = "${BOLD}$state${RESET}"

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

    $keys     = @($Params.Keys)
    $wakeAt   = $keys.IndexOf('Wake')
    $noWakeAt = $keys.IndexOf('NoWake')
    $doWake   = if ($wakeAt -gt $noWakeAt) { [bool]$Wake }
            elseif ($noWakeAt -gt $wakeAt) { -not $NoWake }
              else                         { [bool]$cfg.wake }

    if (-not $Params.ContainsKey('MaxWait')) {
        $MaxWait = if ($cfg.maxWait) { $cfg.maxWait } else { 90 }
    }

    $User = Get-Setting $User $cfg.user 'user'
    $Key = if ($Key) { $Key } else { $cfg.key }
    $Identity = if (-not $Key) { '' } else {
        if (-not (Test-Path -LiteralPath $Key)) { throw "SSH key file not found: $Key" }
        "-i `"$Key`""
    }

    if (-not $Action) {
        $menu = [ordered]@{
            wake   = 'Wake-on-LAN/WAN'
            sleep  = 'Sleep-on-LAN/WAN'
            ssh    = "SSH ($User)"
            scp    = "SCP ($User)"
            rdp    = 'RDP (direct)'
            srdp   = 'RDP (tunnel)'
            status = 'Status'
        }
        $choice = Read-Choice -Prompt "Select action:" -Options @($menu.Values)
        $Action = @($menu.Keys)[[int]$choice - 1]
    }

    if (-not $Mode) {
        if (-not $HostName) {
            $choice = Read-Choice -Prompt "Select connection mode:" -Options @(
                "LAN ($($cfg.local.host))",
                "WAN ($($cfg.public.host))"
            )
            $Mode = if ($choice -eq '1') { 'lan' } else { 'wan' }
        }
        elseif (-not (Test-GCloudShell $HostName)) {
            $Mode = Get-HostMode $HostName
            if ($Mode) { Write-Verbose "Auto-detected: ${BOLD}$($Mode.ToUpper())${RESET}" }
        }
    }

    $section    = if ($Mode -eq 'wan') { 'public' } else { 'local' }
    $targetName = if ($HostName) { $HostName } else { $cfg.$section.host }
    $isGCloud   = Test-GCloudShell $targetName

    if ($isGCloud) {
        $doWake = $false
        if ($Action -in 'sleep', 'rdp') { throw "'$Action' doesn't work with Cloud Shell." }
        if ($Action -notin 'status', 'wake') { Connect-GCloudShell }
    } elseif ($Action -eq 'srdp') {
        # On the LAN there is nothing to tunnel through
        if ($Mode -eq 'lan') { $Action = 'rdp' }
        else { $Mode = 'wan'; $section = 'public' }
    }

    # The MAC is only needed when a magic packet can be sent
    if (-not $isGCloud -and ($Action -in 'wake', 'sleep' -or ($doWake -and $Action -ne 'status'))) {
        $MAC = Get-Setting $MAC $cfg.mac 'mac'
    }

    if ($Debug) {
        $h = [ordered]@{}
        foreach ($name in
            'Action', 'Mode', 'doWake', 'HostName', 'Port', 'MaxWait',
            'User', 'Key', 'SshPort', 'TunnelPort', 'MAC', 'ActionArgs'
        ) { $h[$name] = Get-Variable -Name $name -ValueOnly }
        
        Write-Out ''
        Write-Debug ([pscustomobject]$h | Format-List | Out-String)
    }

    & "Invoke-$Action"
} catch {
    Write-Out "`n${RED}ERROR: $($_.Exception.Message)"
    Write-Verbose "`n$($_.ErrorDetails)"

    Write-Debug @"
`n--- Exception Details ---
Type:          $($_.Exception.GetType().FullName)
Message:       $($_.Exception.Message)
Inner:         $($_.Exception.InnerException.Message)
ErrorId:       $($_.FullyQualifiedErrorId)
Category:      $($_.CategoryInfo)

--- Location ---
$($_.InvocationInfo.PositionMessage)

--- Script Stack Trace ---
$($_.ScriptStackTrace)
"@

    $script:ExitCode = 1
}

exit $script:ExitCode
