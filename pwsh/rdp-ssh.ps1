param(
    [ValidateSet('lan', 'wan', '')]
    [string]$Mode = '',

    [Parameter(Position = 0)]
    [Alias('u')][string]$SshUser,
    [Alias('h')][string]$HostName,
    [Alias('p')][int]$Port,
    [int]$SshPort,
    [int]$TunnelPort,
    [Alias('c')][string]$Config = (Join-Path $PSScriptRoot 'config.json')
)

# --- Load shared config ---
if (-not (Test-Path $Config)) {
    throw "Config file not found: $Config"
}
$cfg = Get-Content -Path $Config -Raw | ConvertFrom-Json

# --- Apply fallback user ---
if (-not $SshUser) { $SshUser = $cfg.user }

# --- Menu (if no Mode passed and no explicit HostName override) ---
if (-not $Mode -and -not $HostName) {
    Write-Host "Select RDP connection (User: $SshUser):"
    Write-Host "  [1] Local  ($($cfg.local.host))"
    Write-Host "  [2] Public ($($cfg.public.host):$($cfg.public.sshPort) -> $($cfg.local.host):$($cfg.public.tunnelPort))"
    Write-Host ""
    Write-Host "Press 1 or 2 (Ctrl+C to cancel): " -NoNewline

    do {
        $key = [Console]::ReadKey($true).KeyChar
    } while ($key -notin '1', '2')
    Write-Host $key

    $Mode = if ($key -eq '1') { 'lan' } else { 'wan' }
}

$wowScript = Join-Path $PSScriptRoot 'wow-debian.ps1'

if ($Mode -eq 'lan') {
    if (-not $HostName) { $HostName = $cfg.local.host }
    if (-not $Port)     { $Port     = $cfg.local.rdpPort }
    & $wowScript -Mode lan -Config $Config
} else {
    $sshTargetHost = if ($HostName) { $HostName } else { $cfg.public.host }
    if (-not $SshPort)    { $SshPort    = $cfg.public.sshPort }
    if (-not $TunnelPort) { $TunnelPort = $cfg.public.tunnelPort }

    $rdpHost   = 'localhost'
    $hostsPath = "$env:SystemRoot\System32\drivers\etc\hosts"
    if ((Get-Content $hostsPath -ErrorAction SilentlyContinue) -match '^[^#]*[ \t]debian-tunnel\b') {
        $rdpHost = 'debian-tunnel'
    }

    if ($Mode -eq 'wan') {
        & $wowScript -Mode wan -Config $Config
    } else {
        & $wowScript -HostName $sshTargetHost -Config $Config
    }

    # --- Check if an SSH tunnel is already listening on TunnelPort ---
    $existingTunnel = Get-NetTCPConnection -LocalPort $TunnelPort -State Listen -ErrorAction SilentlyContinue
    if ($existingTunnel) {
        Write-Host "`nExisting tunnel detected on port $TunnelPort! Reusing it..."
    } else {
        Write-Host "`nStarting SSH tunnel to $SshUser@${sshTargetHost}:${SshPort}..."
        Write-Host "(Enter your SSH password in the new window, and keep it open while using RDP.)"

        $sshArgs = "-N -L ${TunnelPort}:localhost:$($cfg.local.rdpPort) -p $SshPort $SshUser@$sshTargetHost"
        Start-Process -FilePath 'ssh' -ArgumentList $sshArgs -WindowStyle Normal

        Write-Host "`nPress any key ONCE you have entered your SSH password in the tunnel window..."
        [void][Console]::ReadKey($true)
    }

    $HostName = $rdpHost
    $Port     = $TunnelPort
}

# --- Create temp .rdp file to pre-fill the username ---
$address = if ($Port) { "${HostName}:${Port}" } else { $HostName }
$rdpFile = Join-Path $env:TEMP 'debian_temp.rdp'

@"
full address:s:$address
username:s:$SshUser
prompt for credentials:i:1
authentication level:i:0
"@ | Set-Content -Path $rdpFile -Encoding ASCII

Write-Host "`nConnecting to $SshUser@$address..."
$proc = Start-Process -FilePath 'mstsc' -ArgumentList "`"$rdpFile`"" -Wait -PassThru
exit $proc.ExitCode
