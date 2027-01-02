
$script:GCloudCmd = if ($env:OS -eq 'Windows_NT') { 'gcloud.ps1' } else { 'gcloud' }
$script:GShellCmd = 'true'

function Test-GCloudShell {
    param([string]$TargetHost)
    return ($TargetHost -eq 'gcloud-shell')
}

# True only if the machine at that address has the expected host key and accepts our key
function Test-GCloudLogin {
    param($Shell, [string]$KnownHosts, [string]$Key, [string]$HostKeyCheck)
    Write-Debug "$Shell, $KnownHosts, $Key, $HostKeyCheck"

    $ErrorActionPreference = 'Continue'   # 5.1 would throw on redirected ssh errors
    ssh -i $Key -p $Shell.sshPort -l $Shell.sshUsername -n -T `
        -o BatchMode=yes -o ConnectTimeout=5 -o IdentitiesOnly=yes `
        -o "StrictHostKeyChecking=$HostKeyCheck" -o "UserKnownHostsFile=$KnownHosts" `
        $Shell.sshHost $script:GShellCmd 2>&1 | Write-Verbose

    return $LASTEXITCODE -eq 0
}

function Invoke-GCloudApi {
    param([string]$Suffix = '', [string]$Method = 'Get')

    $token = & $script:GCloudCmd auth print-access-token
    if ($LASTEXITCODE -ne 0) { throw "gcloud isn't logged in. Run 'gcloud auth login'." }

    $request = @{
        Uri         = "https://cloudshell.googleapis.com/v1/users/me/environments/default$Suffix"
        Method      = $Method
        Headers     = @{ Authorization = "Bearer $token" }
        ErrorAction = 'Stop'
    }
    if ($Method -eq 'Post') { $request.Body = '{}'; $request.ContentType = 'application/json' }
    Invoke-RestMethod @request
}

function Get-GCloudEnvironment {
    $ErrorActionPreference = 'Continue'   # gcloud writes progress to stderr
    $output = & $script:GCloudCmd cloud-shell ssh --authorize-session --quiet --command=$script:GShellCmd 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Could not start Cloud Shell:`n$($output -join "`n")" }
    Write-Verbose ($output -join "`n")
    Invoke-GCloudApi
}

# Starts Cloud Shell, then points the normal ssh/scp code at it
function Connect-GCloudShell {
    $cacheFile  = Join-Path $env:TEMP 'gcloud-shell.json'
    $knownHosts = Join-Path $HOME '.ssh/gcloud_known_hosts'
    $key = if ($Params.ContainsKey('Key')) { $script:Key }
         else { Join-Path $HOME '.ssh/google_compute_engine' }

    $shell = $null

    # Fast path: same host key as before, and our SSH key still works
    if ((Test-Path -LiteralPath $cacheFile) -and (Test-Path -LiteralPath $knownHosts) -and (Test-Path -LiteralPath $key)) {
        try { $shell = Get-Content -LiteralPath $cacheFile -Raw | ConvertFrom-Json } catch { }
        if ($shell -and -not (Test-GCloudLogin $shell $knownHosts $key 'yes')) { $shell = $null }
    }

    if (-not $shell) {
        Remove-Item -LiteralPath $cacheFile, $knownHosts -ErrorAction SilentlyContinue

        Write-Output "`nStarting Cloud Shell..."
        $shell = Get-GCloudEnvironment

        if ($shell.state -ne 'RUNNING') { throw "Cloud Shell is $($shell.state), not RUNNING." }
        if (-not (Test-Path -LiteralPath $key)) { throw "SSH key not found: $key" }

        # Save the new host key, then cache the address only if the login works
        if (-not (Test-GCloudLogin $shell $knownHosts $key 'accept-new')) { throw "Cloud Shell started, but SSH login failed." }
        $shell | Select-Object sshHost, sshPort, sshUsername | ConvertTo-Json | Set-Content -LiteralPath $cacheFile -Encoding Unicode
    }

    $script:HostName = $shell.sshHost
    $script:SshPort  = $shell.sshPort
    foreach ($name in 'local', 'public') {
        if ($script:cfg.$name) { $script:cfg.$name | Add-Member -NotePropertyName sshPort -NotePropertyValue $shell.sshPort -Force }
    }
    if (-not $Params.ContainsKey('User')) { $script:User = $shell.sshUsername }
    $script:Identity = "-i `"$key`" -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes -o `"UserKnownHostsFile=$knownHosts`""
}
