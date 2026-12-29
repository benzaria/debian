param(
    [Parameter(Position = 0)]
    [ValidateSet('lan', 'wan', '')]
    [string]$Mode = '',

    [Alias('h')][string]$HostName,
    [Alias('p')][int]$Port,
    [Alias('m')][string]$MAC,
    [Alias('c')][string]$Config = (Join-Path $PSScriptRoot 'config.json')
    [int]$MaxWait,
)

# --- Load shared config ---
if (-not (Test-Path $Config)) { throw "Config file not found: $Config" }
$cfg = Get-Content -Path $Config -Raw | ConvertFrom-Json

# --- Menu (if no Mode passed and no explicit HostName override) ---
if (-not $Mode -and -not $HostName) {
    Write-Host "Select Wake-On type:"
    Write-Host "  [1] LAN ($($cfg.local.host))"
    Write-Host "  [2] WAN ($($cfg.public.host))"
    Write-Host ""
    Write-Host "Press 1 or 2 (Ctrl+C to cancel): " -NoNewline

    do {
        $key = [Console]::ReadKey($true).KeyChar
    } while ($key -notin '1', '2')
    Write-Host $key

    $Mode = if ($key -eq '1') { 'lan' } else { 'wan' }
}

# --- Apply fallback defaults from config.json ---
if (-not $MAC)     { $MAC     = $cfg.mac }
if (-not $MaxWait) { $MaxWait = $cfg.maxWait }

if ($Mode -eq 'lan') {
    $WOT = 'LAN'
    if (-not $HostName) { $HostName = $cfg.local.host }
    if (-not $Port)     { $Port     = $cfg.local.wolPort }
} elseif ($Mode -eq 'wan') {
    $WOT = 'WAN'
    if (-not $HostName) { $HostName = $cfg.public.host }
    if (-not $Port)     { $Port     = $cfg.public.wolPort }
} else {
    $WOT = 'CUSTOM'
    if (-not $Port)     { $Port     = $cfg.public.wolPort }
}

# --- Send Magic Packet ---
Write-Host "`nSending Wake-On-$WOT magic packet to ${HostName}:${Port}..."
try {
    $macBytes = $MAC -split '[-:]' | ForEach-Object { [byte]("0x$_") }
    $packet   = [byte[]](,0xFF * 6) + ($macBytes * 16)

    $udp = [System.Net.Sockets.UdpClient]::new()
    $udp.Connect($HostName, $Port)
    [void]$udp.Send($packet, $packet.Length)
    $udp.Close()
} catch {
    Write-Error "Failed to send magic packet: $_"
    exit 1
}

# --- Wait for host ---
Write-Host "Waiting for $HostName to respond (max ${MaxWait}s)..."
for ($count = 0; $count -lt $MaxWait; $count++) {
    if (Test-Connection -ComputerName $HostName -Count 1 -Quiet -TimeoutSeconds 1 -ErrorAction SilentlyContinue) {
        Write-Host "`n$HostName is ONLINE! (after ${count}s)" -ForegroundColor Green
        exit 0
    }
    Write-Host "." -NoNewline
    Start-Sleep -Seconds 1
}

Write-Host "`nTimed out waiting for $HostName after ${MaxWait}s." -ForegroundColor Yellow
exit 1
