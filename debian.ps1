# .INCLUDE  'src/man.ps1'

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
$script:Verbose = $Params.ContainsKey('Verbose')
$script:Debug = $Params.ContainsKey('Debug')
if ($Debug) { $DebugPreference = 'Continue' }

# Follow all symlinks to the final real file (falls back to itself if not a symlink)
$item = Get-Item -LiteralPath $PSCommandPath
$script:File = if ($item.LinkTarget) { $item.ResolveLinkTarget($true) } else { $item }
$script:Root = Split-Path -Parent $script:File.FullName

. (Join-Path $script:Root <# .INCLUDE #> 'src/ansi.ps1')
. (Join-Path $script:Root <# .INCLUDE #> 'src/help.ps1')
. (Join-Path $script:Root <# .INCLUDE #> 'src/tui.ps1')
. (Join-Path $script:Root <# .INCLUDE #> 'src/config.ps1')
. (Join-Path $script:Root <# .INCLUDE #> 'src/net.ps1')
. (Join-Path $script:Root <# .INCLUDE #> 'src/power.ps1')
. (Join-Path $script:Root <# .INCLUDE #> 'src/ssh.ps1')
. (Join-Path $script:Root <# .INCLUDE #> 'src/rdp.ps1')
. (Join-Path $script:Root <# .INCLUDE #> 'src/status.ps1')
. (Join-Path $script:Root <# .INCLUDE #> 'src/gcloud.ps1')

$completer = $MyInvocation.MyCommand.Parameters['Action'].Attributes |
    Where-Object { $_ -is [System.Management.Automation.ArgumentCompleterAttribute] }

# An empty word matches everything, so this returns the whole list
$valid = & $completer.ScriptBlock

# Dot-sourced: only load the functions
if ($MyInvocation.InvocationName -eq '.') { return }

if ($Action -and $Action -notin $valid) {
    Write-Output "${RED}Unknown action '$Action'.`n"
    Show-Help; exit 1
}

if ($Action -eq 'help') { Show-Help; exit 0 }

function Main {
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
        $script:MaxWait = if ($cfg.maxWait) { $cfg.maxWait } else { 90 }
    }

    $User = Get-Setting $User $cfg.user 'user'
    $Key = if ($Key) { $Key } else { $cfg.key }
    $script:Identity = if (-not $Key) { '' } else {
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
            if ($Mode) { Write-Verbose "Auto-detected: $($Mode.ToUpper())" }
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
        
        Write-Output ''
        Write-Debug ([pscustomobject]$h | Format-List | Out-String)
    }

    & "Invoke-$Action"
}

try {
    . Main
} catch {
    Write-Output "`n${RED}ERROR: $($_.Exception.Message)"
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
