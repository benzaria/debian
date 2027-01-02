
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

    Write-Output "`nCopying $source -> $dest"

    # Double any trailing backslashes so the closing quote survives
    $source = $source -replace '(\\+)$', '\\'
    $dest   = $dest   -replace '(\\+)$', '\\'

    Start-Bin scp "-r -P $($target.Port) -o `"User=$User`" $Identity $ActionArgs" -TargetHost "`"$source`" `"$dest`""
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

        Write-Output "`nReusing existing tunnel on port $localPort."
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
        Write-Output "`nStarting SSH tunnel to $(Build-Connection $sshHost $effSshPort $User)..." -nl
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
            Write-Output "done`n${GREEN}Tunnel is up."
            return [pscustomobject]@{
                Host    = $rdpHost
                Port    = $localPort
                Process = $proc
            }
        }

        Write-Output "`n${YELLOW}SSH tunnel failed (exit code $($proc.ExitCode))."
        if ((Read-Host "Try again? [Y/n]") -match '^\s*n') { throw "Cancelled: no SSH tunnel." }
    }
}
