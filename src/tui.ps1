
function Read-Choice {
    param([string]$Prompt, [string[]]$Options)

    Write-Output $Prompt
    $validKeys = [string[]](1..$Options.Count)
    foreach ($i in $validKeys) { Write-Output "  [${GREEN}${BOLD}$i${RESET}] $($Options[$i-1])" }
    Write-Output "`nPress a number (or ${BRED}${BOLD}Esc${RESET} to cancel): " -nl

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
    if (-not $Verbose) { Write-Output -nl "$ESC[${lines}F$ESC[J" }

    if ($cancel) { exit 130 }
    return $choice
}

function Build-Connection {
    param([string]$HostName, [int]$Port, [string]$User)

    $ifUser = if ($User) { "${BGREEN}$User${GRAY}@" } else { '' }
    $ifPort = if ($Port) { "${GRAY}:${BMAGENTA}$Port" } else { '' }

    "$ifUser${Cyan}$HostName$ifPort${RESET}"
}

function Write-Connection {
    param([string]$HostName, [int]$Port, [string]$User)
    Write-Output "`nConnecting to $(Build-Connection $HostName $Port $User)..."
}

function Write-Output {
    [CmdletBinding()]
    param(
        [Parameter(Position = 0, ValueFromPipeline = $true, ValueFromRemainingArguments = $true)]
        [Alias('Msg')]
        [object]$InputObject,

        [switch]$Paging,

        [Alias('nl')]
        [switch]$NoNewline,

        [Alias('sp')]
        [object]$Separator = ' '
    )

    begin {
        $isPiped = $MyInvocation.ExpectingInput
        if ($isPiped) {
            $outHostParams = @{}
            if ($Paging) { $outHostParams['Paging'] = $true }
            $steppablePipeline = { Out-Host @outHostParams }.GetSteppablePipeline($MyInvocation.CommandOrigin)
            $steppablePipeline.Begin($PSCmdlet)
        }
    }

    process {
        if ($isPiped) {
            $steppablePipeline.Process($InputObject)
        }
        else {
            $text = if ($null -eq $InputObject) {
                ''
            } elseif ($InputObject -is [System.Array]) {
                $InputObject -join [string]$Separator
            } else {
                [string]$InputObject
            }
            Write-Host "${text}${RESET}" -NoNewline:$NoNewline
        }
    }

    end {
        if ($isPiped) {
            $steppablePipeline.End()
            [Console]::Write($RESET)
        }
    }
}

function Write-Debug {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline, Position = 0)]
        [string]$Message
    )
    process {
        $caller = (Get-PSCallStack)[1].FunctionName
        Microsoft.PowerShell.Utility\Write-Debug "[$caller] $Message"
    }
}

function Write-Verbose {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline, Position = 0)]
        [string]$Message
    )
    process {
        $caller = (Get-PSCallStack)[1].FunctionName
        Microsoft.PowerShell.Utility\Write-Verbose "[$caller] $Message"
    }
}
