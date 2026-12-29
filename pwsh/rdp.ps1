param(
    [ValidateSet('lan', 'wan', '')]
    [string]$Mode = '',

    [Alias('h')][string]$HostName,
    [Alias('p')][int]$Port,
    [Alias('c')][string]$Config = (Join-Path $PSScriptRoot 'config.json')
)

# --- Load shared config ---
if (-not (Test-Path $Config)) {
    throw "Config file not found: $Config"
}
$cfg = Get-Content -Path $Config -Raw | ConvertFrom-Json

# --- Menu (if no Mode passed and no explicit HostName override) ---
if (-not $Mode -and -not $HostName) {
    Write-Host "Select RDP connection:"
    Write-Host "  [1] Local  ($($cfg.local.host))"
    Write-Host "  [2] Public ($($cfg.public.host):$($cfg.public.rdpPort))"
    Write-Host ""
    Write-Host "Press 1 or 2 (Ctrl+C to cancel): " -NoNewline

    do {
        $key = [Console]::ReadKey($true).KeyChar
    } while ($key -notin '1', '2')
    Write-Host $key

    $Mode = if ($key -eq '1') { 'lan' } else { 'wan' }
}

# --- Apply fallback host/port from config.json ---
$wowScript = Join-Path $PSScriptRoot 'wow-debian.ps1'

if ($Mode -eq 'lan') {
    if (-not $HostName) { $HostName = $cfg.local.host }
    if (-not $Port)     { $Port     = $cfg.local.rdpPort }
    & $wowScript -Mode lan -Config $Config
} elseif ($Mode -eq 'wan') {
    if (-not $HostName) { $HostName = $cfg.public.host }
    if (-not $Port)     { $Port     = $cfg.public.rdpPort }
    & $wowScript -Mode wan -Config $Config
} else {
    if (-not $Port)     { $Port     = $cfg.local.rdpPort }
    & $wowScript -HostName $HostName -Config $Config
}

# --- Connect ---
$address = if ($Port) { "${HostName}:${Port}" } else { $HostName }
Write-Host "`nConnecting to $address..."
$proc = Start-Process -FilePath 'mstsc' -ArgumentList "/v:$address" -Wait -PassThru
exit $proc.ExitCode
