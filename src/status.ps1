
function Invoke-Status {
    $h = [ordered]@{}

    if ($isGCloud) {
        $state = (Invoke-GCloudApi).state
        $color = if ($state -eq 'RUNNING') { $GREEN } else { $RED }
        $h['Cloud Shell'] = "${BOLD}${color}$state${RESET}"
    } else {
        $ssh = Resolve-Target -PortKey 'sshPort'
        $state = if (Test-Ping $ssh.Host) { "${GREEN}REPLIES" } else { "${RED}NO REPLY" }
        $h["$($ssh.Host) (ping)"] = "${BOLD}$state${RESET}"

        foreach ($name in 'sshPort', 'rdpPort') {
            $target = Resolve-Target -PortKey $name
            $up = Test-TcpPort $target.Host $target.Port
            $state = if ($up) { "${GREEN}ONLINE" } else { "${RED}OFFLINE" }
            $h["$($target.Host):$($target.Port)"] = "${BOLD}$state${RESET}"
        }
    }

    [pscustomobject]$h | Format-List | Write-Output
}
