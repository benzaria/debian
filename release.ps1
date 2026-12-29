<#
.SYNOPSIS
    Zips debian.ps1, config.json and config.schema.json with a ZIP_PASSWORD from .env and publishes a GitHub release.

.EXAMPLE
    ./release.ps1
.EXAMPLE
    ./release.ps1 -Tag v1.2.0 -Message "Added sleep action"
#>

[CmdletBinding()]
param(
    [Alias('t')][string]$Tag = "v$(Get-Date -Format 'yyyy.MM.dd-HHmm')",
    [Alias('m')][string]$Message = "Release $Tag",
    [Alias('n')][string]$Notes = "Encrypted package (open with 7-Zip)."
)

$ErrorActionPreference = 'Stop'

function Assert-LastExit {
    param([string]$What)
    if ($LASTEXITCODE -ne 0) { throw "$What failed (exit code $LASTEXITCODE)." }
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
$zip = Join-Path ([IO.Path]::GetTempPath()) 'debian.zip'
try {
    # --- Files ---
    $files = foreach ($name in 'debian.ps1', 'config.json', 'config.schema.json') {
        $path = Join-Path $PSScriptRoot $name
        if (-not (Test-Path -LiteralPath $path)) { throw "Missing file: $path" }
        $path
    }

    # --- Password from .env ---
    $envFile = Join-Path $PSScriptRoot '.env'
    if (-not (Test-Path -LiteralPath $envFile)) { throw "Missing .env file (add a line: ZIP_PASSWORD=...)" }
    if (git ls-files -- .env) { throw ".env is tracked by git. Run 'git rm --cached .env', add it to .gitignore and change the password." }

    $password = $null
    foreach ($line in Get-Content -LiteralPath $envFile -Encoding UTF8) {
        if ($line -match '^\s*ZIP_PASSWORD\s*=\s*(.*?)\s*$') {
            $password = $Matches[1] -replace '^(["''])(.*)\1$', '$2'
        }
    }
    if (-not $password) { throw "ZIP_PASSWORD is missing or empty in .env" }
    if (git ls-files -- config.json) { Write-Warning "config.json is tracked by git, so it is readable without the password." }

    # --- Zip (AES-256) ---
    if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip }   # 7z would add to an old zip
    & $sevenZip a -tzip -mem=AES256 "-p$password" $zip $files >$null
    Assert-LastExit 'Creating the zip'
    & $sevenZip t "-p$password" $zip >$null
    Assert-LastExit 'Testing the zip'

    # --- Commit and push the source ---
    git add .
    Assert-LastExit 'Staging the source'

    git diff --cached --quiet
    if ($LASTEXITCODE -ne 0) {
        git commit -m $Message
        Assert-LastExit 'Committing'
    }

    git push -u origin mucho
    Assert-LastExit 'Pushing'

    # --- Release in the current repo ---
    $json = gh release list --limit 1000 --json tagName
    Assert-LastExit 'Listing releases (run "gh auth login" if needed)'
    $existing = @(($json | ConvertFrom-Json) | ForEach-Object { $_.tagName })

    if ($existing -contains $Tag) {
        gh release upload $Tag $zip --clobber
        Assert-LastExit 'Uploading the asset'
    } else {
        $head = git rev-parse HEAD
        Assert-LastExit 'Reading the current commit'
        if (-not (git branch -r --contains $head)) { throw "The current commit isn't pushed. Run 'git push' first." }
        gh release create $Tag $zip --target $head --title $Tag --notes $Notes
        Assert-LastExit 'Creating the release'
    }
    Write-Host "Published debian.zip to release $Tag" -ForegroundColor Green
} finally {
    if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip }
    Pop-Location
}
