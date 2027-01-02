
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
