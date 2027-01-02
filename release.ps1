<#
.SYNOPSIS
    Builds a single-file debian.ps1, zips it with the config files (ZIP_PASSWORD from .env) and publishes a GitHub release.

.EXAMPLE
    ./release.ps1
.EXAMPLE
    ./release.ps1 -Tag v1.2.0 -Message "Added sleep action"
#>

[CmdletBinding()]
param(
    [Alias('t')][string]$Tag = "v$(Get-Date -Format 'yyyy.MM.dd')",
    [Alias('m')][string]$Message = "Release $Tag",
    [Alias('n')][string]$Notes = '`debian.ps1` is ready to use. The zip is private.',

    [switch]$Build,     # only build the script, into ./dist
    [switch]$Zip        # build and zip into ./dist, no git or release
)

$ErrorActionPreference = 'Stop'

function Assert-LastExit {
    param([string]$What)
    if ($LASTEXITCODE -ne 0) { throw "$What failed (exit code $LASTEXITCODE)." }
}

# Replaces each line tagged "# .MAN <file>" or "# .HELP <file>" with that file's content
function Build-Script {
    param([string]$Source, [string]$Destination)

    $code = Get-Content -LiteralPath $Source -Raw -Encoding UTF8
    $pattern = "(?m)^.*#[ \t]*\.INCLUDE\b[ \t]*(?:#>)?[ \t]*(?<q>['`"]?)(?<file>[^\s'`"#()]+)\k<q>[ \t]*(?:#>)?[ \t)]*(?=\r?$)"
    $found = @([regex]::Matches($code, $pattern))
    [array]::Reverse($found)   # bottom-up, so earlier positions stay valid

    foreach ($line in $found) {
        $part = Join-Path (Split-Path -Parent $Source) $line.Groups['file'].Value
        if (-not (Test-Path -LiteralPath $part)) { throw "Included file not found: $part" }
        $text = "$((Get-Content -LiteralPath $part -Raw -Encoding UTF8).Trim())`n"
        $code = $code.Substring(0, $line.Index) + $text + $code.Substring($line.Index + $line.Length)
    }

    if (-not $found -or $code -match '#[ \t]*\.INCLUDE\b') {
        throw "Some .INCLUDE lines were not replaced in $Source."
    }

    Set-Content -LiteralPath $Destination -Value $code -Encoding UTF8 -NoNewline

    $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($Destination, [ref]$null, [ref]$errors)
    if ($errors) { throw "The built script has syntax errors: $($errors[0].Message)" }
}

# --- Tools ---
foreach ($tool in 'git', 'gh') {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { throw "'$tool' is not installed or not in PATH." }
}
$sevenZip = (Get-Command 7z -ErrorAction SilentlyContinue).Source
if (-not $sevenZip -and $env:ProgramFiles) { $sevenZip = Join-Path $env:ProgramFiles '7-Zip\7z.exe' }
if (-not $sevenZip -or -not (Test-Path -LiteralPath $sevenZip)) {
    throw "7-Zip not found. Install it with: winget install 7zip.7zip"
}

Push-Location -LiteralPath $PSScriptRoot
# -Build / -Zip keep their output; publishing uses a temp folder that 'git add .' can't see
$keep    = $Build -or $Zip
$stage   = if ($keep) { Join-Path $PSScriptRoot 'dist' }
           else       { Join-Path ([IO.Path]::GetTempPath()) "debian-release-$PID" }
$zipPath = Join-Path $stage 'debian.zip'
try {
    [void](New-Item -ItemType Directory -Path $stage -Force)

    # --- Build the release copy ---
    $built = Join-Path $stage 'debian.ps1'
    Build-Script -Source (Join-Path $PSScriptRoot 'debian.ps1') -Destination $built
    if ($Build) { Write-Host "Built $built" -ForegroundColor Green; return }

    $files = @($built) + @(foreach ($name in 'config.json', 'config.schema.json') {
        $path = Join-Path $PSScriptRoot $name
        if (-not (Test-Path -LiteralPath $path)) { throw "Missing file: $path" }
        $path
    })

    # --- Secrets must be ignored, because 'git add .' takes everything else ---
    foreach ($secret in '.env', 'config.json') {
        if (-not (git check-ignore -- $secret)) {
            throw "$secret is not ignored or is already tracked. Add it to .gitignore (and 'git rm --cached $secret')."
        }
    }

    # --- Password from .env ---
    $envFile = Join-Path $PSScriptRoot '.env'
    if (-not (Test-Path -LiteralPath $envFile)) { throw "Missing .env file (add a line: ZIP_PASSWORD=...)" }
    $password = $null
    foreach ($line in Get-Content -LiteralPath $envFile -Encoding UTF8) {
        if ($line -match '^\s*ZIP_PASSWORD\s*=\s*(.*?)\s*$') {
            $password = $Matches[1] -replace '^(["''])(.*)\1$', '$2'
        }
    }
    if (-not $password) { throw "ZIP_PASSWORD is missing or empty in .env" }

    # --- Zip (AES-256) ---
    if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath }   # 7z would add to an old zip
    & $sevenZip a -tzip -mem=AES256 "-p$password" $zipPath $files >$null
    Assert-LastExit 'Creating the zip'
    & $sevenZip t "-p$password" $zipPath >$null
    Assert-LastExit 'Testing the zip'
    if ($Zip) { Write-Host "Created $zipPath" -ForegroundColor Green; return }

    # --- Commit and push the source ---
    git add .
    Assert-LastExit 'Staging the source'

    git diff --cached --quiet
    if ($LASTEXITCODE -ne 0) {
        git commit -m $Message
        Assert-LastExit 'Committing'
    }

    git push -u origin HEAD
    Assert-LastExit 'Pushing'

    # Public assets: the built script, plus config templates if they exist
    $assets = @($zipPath, $built)
    foreach ($name in 'config.example.json', 'config.schema.json') {
        $path = Join-Path $PSScriptRoot $name
        if (Test-Path -LiteralPath $path) { $assets += $path }
    }

    # --- Release in the current repo ---
    $json = gh release list --limit 1000 --json tagName
    Assert-LastExit 'Listing releases (run "gh auth login" if needed)'
    $existing = @(($json | ConvertFrom-Json) | ForEach-Object { $_.tagName })

    if ($existing -contains $Tag) {
        gh release upload $Tag $assets --clobber
        Assert-LastExit 'Uploading the asset'
    } else {
        $head = git rev-parse HEAD
        Assert-LastExit 'Reading the current commit'
        gh release create $Tag $assets --target $head --title $Tag --notes $Notes
        Assert-LastExit 'Creating the release'
    }
    Write-Host "Published $($assets.Count) files to release $Tag" -ForegroundColor Green
} finally {
    if (-not $keep -and (Test-Path -LiteralPath $stage)) { Remove-Item -LiteralPath $stage -Recurse -Force }
    Pop-Location
}
