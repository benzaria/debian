
function Show-Help {
    Write-Host @"
Usage: $($script:File.Name) [action] [lan|wan] [options]
       $($script:File.Name) scp [lan|wan] <source> <dest>

Actions:
  wake        Send a magic packet to wake host
  sleep       Send a magic packet to suspend host
  ssh         Connect via SSH
  scp         Copy files or folders to/from the host (':' marks a host path)
  rdp         Connect via RDP
  srdp        wan: RDP through an SSH tunnel; lan: same as rdp
  status      Show whether the SSH and RDP ports are reachable (never wakes)
  help        Show this help (examples: Get-Help $($script:File.FullName) -Examples)

Use -h gcloud-shell for Google Cloud Shell (no 'sleep' or direct 'rdp').

Options:
  -Lan, -Wan             Same as the positional lan / wan
  -u, -User <user>       Override SSH username (and RDP, in srdp)
  -h, -Host <host>       Override target hostname or IP
  -p, -Port <port>       wake/sleep: WOL port; ssh/scp: SSH port; rdp/srdp: RDP port
  -m, -MAC <mac>         Override MAC address
  -i, -Key <file>        Path to SSH private key
  -From <path>           SCP source file or folder
  -To <path>             SCP destination file or folder
  -[No]Wake              Wake (or don't) before connecting; default: config "wake", else off
  -MaxWait <seconds>     wake/sleep timeout (default: config maxWait, else 90)
  -Args <string>         Extra flags for ssh, scp, mstsc or the tunnel, e.g. -Args '-v'
  -SshPort <port>        SSH port for tunnel and wake/sleep check
  -TunnelPort <port>     Local port for the srdp SSH tunnel
  -c, -Config <path>     Config JSON (default: config.json beside the script)
  -Debug                 Show debug outputs
  -Verbose               Show verbose outputs
"@
}
