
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
