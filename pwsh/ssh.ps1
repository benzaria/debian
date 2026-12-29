param(
    [ValidateSet('lan', 'wan', '')]
    [string]$Mode = '',

    [Parameter(Position = 0)]
    [Alias('u')][string]$SshUser,
    [Alias('h')][string]$HostName,
    [Alias('p')][int]$Port,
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
    Write-Host "Select SSH connection (User: $SshUser):"
    Write-Host "  [1] Local  ($SshUser@$($cfg.local.host))"
    Write-Host "  [2] Public ($SshUser@$($cfg.public.host):$($cfg.public.sshPort))"
    Write-Host ""
    Write-Host "Press 1 or 2 (Ctrl+C to cancel): " -NoNewline

    do {
        $key = [Console]::ReadKey($true).KeyChar
    } while ($key -notin '1', '2')
    Write-Host $key

    $Mode = if ($key -eq '1') { 'lan' } else { 'wan' }
}

# --- Apply fallback host/port from config.json ---
if ($Mode -eq 'lan') {
    if (-not $HostName) { $HostName = $cfg.local.host }
    if (-not $Port)     { $Port     = $cfg.local.sshPort }
} elseif ($Mode -eq 'wan') {
    if (-not $HostName) { $HostName = $cfg.public.host }
    if (-not $Port)     { $Port     = $cfg.public.sshPort }
} else {
    if (-not $Port)     { $Port     = $cfg.local.sshPort }
}

# --- Connect ---
Write-Host "`nConnecting to $SshUser@${HostName}:${Port}..."
ssh -p $Port "$SshUser@$HostName"
$exitCode = $LASTEXITCODE

if ($exitCode -eq 0) {
    Clear-Host
}
exit $exitCode
