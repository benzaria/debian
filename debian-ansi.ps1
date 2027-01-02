
$ESC = [char]27

$RESET = "$ESC[0m"
$BOLD = "$ESC[1m"
$ITALIC = "$ESC[3m"
$UNDER = "$ESC[4m"
$BLINK = "$ESC[5m"
$GRAY = "$ESC[90m"

$RED = "$ESC[31m"
$GREEN = "$ESC[32m"
$YELLOW = "$ESC[33m"
$BLUE = "$ESC[34m"
$MAGENTA = "$ESC[35m"
$CYAN = "$ESC[36m"

$BRED = "$ESC[91m"
$BGREEN = "$ESC[92m"
$BYELLOW = "$ESC[93m"
$BBLUE = "$ESC[94m"
$BMAGENTA = "$ESC[95m"
$BCYAN = "$ESC[96m"

function Write-Out {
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

