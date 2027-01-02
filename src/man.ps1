<#
.SYNOPSIS
    Remote control utility for a personal Debian server (Wake/Sleep, SSH, SCP, RDP, and SSH-tunneled RDP).

.DESCRIPTION
    Manages power state and remote connections to a Debian host over LAN or WAN.
    Reads defaults from a config.json file located beside the script (unless -Config
    is specified). When run without an action or connection mode, it displays an
    interactive menu.

    On LAN, Wake-on-LAN sends a magic packet to the broadcast address if configured.
    On WAN, 'srdp' creates a local SSH port-forward tunnel (reusing an existing one
    if it matches the same target and forward) and launches RDP through it.

.PARAMETER Action
    Operation to perform: wake, sleep, ssh, rdp, scp, srdp, status, or help.
    Omit to open the interactive action menu.

.PARAMETER Mode
    Connection mode: 'lan' or 'wan'. Overrides the default unless -Lan, -Wan,
    or -HostName is supplied.

.PARAMETER From
    Source path for 'scp'. Prefix remote host paths with a colon (e.g., ':/etc/hosts').

.PARAMETER To
    Destination path for 'scp'. Prefix remote host paths with a colon (e.g., ':~/backups/').

.PARAMETER SshUser
    Username for SSH, SCP, and the RDP session created by 'srdp'.
    Aliases: -u, -User

.PARAMETER HostName
    Override the target hostname or IP address from config.json.
    Aliases: -h, -Host

.PARAMETER Port
    Context-sensitive port override:
      - wake / sleep : WOL/Sleep UDP port
      - ssh / scp    : SSH port
      - rdp          : RDP port
      - srdp (wan)   : Remote RDP port on the host
    Aliases: -p

.PARAMETER MAC
    Target MAC address for 'wake' and 'sleep' magic packets.
    Aliases: -m

.PARAMETER MaxWait
    Maximum seconds to wait for the host to come online (wake) or go offline (sleep).
    Valid range: 0–3600. Defaults to config.maxWait, or 90 if unset.

.PARAMETER SshPort
    SSH port used for the 'srdp' tunnel and as the readiness probe port for wake/sleep.

.PARAMETER TunnelPort
    Local listening port for the 'srdp' SSH tunnel.

.PARAMETER Lan
    Force connection mode to LAN (equivalent to passing 'lan' as the second positional argument).

.PARAMETER Wan
    Force connection mode to WAN (equivalent to passing 'wan' as the second positional argument).

.PARAMETER Wake
    Send a Wake-on-LAN packet and wait for the host before connecting (ssh, rdp, scp, srdp).

.PARAMETER NoWake
    Skip automatic Wake-on-LAN even if "wake": true is set in config.json.

.PARAMETER Config
    Path to an alternative JSON configuration file. Defaults to config.json beside the script.
    Aliases: -c

.EXAMPLE
    ./debian.ps1
    Launches the interactive menu to choose an action and connection mode (LAN/WAN).

.EXAMPLE
    ./debian.ps1 -Lan wake
    Sends a Wake-on-LAN magic packet on the local network and waits until the host responds.

.EXAMPLE
    ./debian.ps1 ssh wan -Wake
    Wakes the server over WAN, waits for SSH to come online, then opens an SSH session.

.EXAMPLE
    ./debian.ps1 -Wan srdp -u debian
    Opens an SSH tunnel over WAN and connects via RDP with the username prefilled as 'debian'.

.EXAMPLE
    ./debian.ps1 scp lan -From ./file.txt -To :~/uploads/
    Copies a local file to the remote host over LAN using SCP.

.EXAMPLE
    ./debian.ps1 status wan
    Checks whether the configured WAN SSH and RDP ports are reachable without waking the host.

.EXAMPLE
    ./debian.ps1 ssh -h gcloud-shell
    Opens an SSH to gcloud-shell. Sign in once with `gcloud auth login`, then use `gcloud-shell` as the host:

.EXAMPLE
    ./debian.ps1 srdp -h gcloud-shell
    Opens an RDP to gcloud-shell. Sign in once with `gcloud auth login`, then use `gcloud-shell` as the host:

.NOTES
    Requirements : OpenSSH client (ssh, scp), Remote Desktop (mstsc), and a valid config.json.
    Optional     : Add a loopback entry named 'debian-tunnel' in the hosts file to use it for srdp.
#>