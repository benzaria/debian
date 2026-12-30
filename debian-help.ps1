
function Show-Help {
    Write-Host @"
Usage: $($script:File.Name) [action] [lan|wan] [options]

Actions:
  wake        Send a magic packet to wake host
  sleep       Send a magic packet to suspend host
  ssh         Connect via SSH
  scp         Copy files or folders to/from the host (':' marks a host path)
  rdp         Connect via RDP
  srdp        wan: RDP through an SSH tunnel; lan: same as rdp
  status      Show whether the SSH and RDP ports are reachable (never wakes)
  help        Show this help (for usage examples run: Get-Help $($script:File.Name))

Options:
  -u, -User <user>       Override SSH username (and RDP, in srdp)
  -h, -Host <host>       Override target hostname or IP
  -p, -Port <port>       wake/sleep: WOL port; ssh/scp: SSH port; rdp/srdp: RDP port
  -m, -MAC <mac>         Override MAC address
  -Lan, -Wan             Same as the positional lan / wan
  -From <path>           SCP source file or folder
  -To <path>             SCP destination file or folder
  -[No]Wake              Wake (or don't) before connecting; default: config "wake", else off
  -MaxWait <seconds>     wake/sleep timeout (default: config maxWait, else 90)
  -SshPort <port>        SSH port for tunnel and wake/sleep check
  -TunnelPort <port>     SSH Local tunnel port for wan RDP server
  -c, -Config <path>     Config JSON (default: config.json beside the script)
  -Debug                 Show the resolved settings
"@
}
