
# debian.ps1

Control a personal Debian server from Windows with one PowerShell script: wake it, suspend it, open SSH, copy files and start a remote desktop, over LAN or the internet.

## Features

- Wake-on-LAN and Wake-on-WAN, with a wait until the server is reachable
- Sleep-on-LAN/WAN using a reversed-MAC magic packet
- SSH and SCP
- Remote desktop, direct or through an SSH tunnel
- Google Cloud Shell support
- Interactive menus when you leave out the action or mode

## Requirements

**Your Windows PC**

- PowerShell >5 (7 recommended)
- OpenSSH client (`ssh`, `scp`) and Remote Desktop (`mstsc`)
- Google Cloud CLI, only for Cloud Shell

**The server**

- An SSH server
- `xrdp` and a desktop environment, for remote desktop
- Wake-on-LAN enabled in the BIOS and on the network card
- A daemon that suspends the machine when it receives the reversed-MAC packet, for `sleep`

For WAN use, your router must forward the SSH and Wake-on-LAN ports.

## Setup

1. Clone the repository or a release
2. Unlock the script: `Unblock-File .\debian.ps1`
3. Create `config.json` next to `debian.ps1`:

```json
{
  "$schema": "./config.schema.json",
  "user": "your-user",
  "key": null,
  "mac": "AA:BB:CC:DD:EE:FF",
  "broadcast": "192.168.1.255",
  "maxWait": 90,
  "wake": false,
  "local": {
    "host": "192.168.1.5",
    "wolPort": 9,
    "sshPort": 22,
    "rdpPort": 3389
  },
  "public": {
    "host": "example.ddns.net",
    "wolPort": 9999,
    "sshPort": 2222,
    "rdpPort": 3333,
    "tunnelPort": 3390
  }
}
```

| Key | Meaning |
| --- | --- |
| `broadcast` | LAN broadcast address for wake and sleep packets |
| `maxWait` | Seconds to wait for wake or sleep |
| `wake` | Wake the server before connecting, by default |
| `key` | Optional path to an SSH private key |

## Usage

```pwsh
.\debian.ps1 [action] -?[lan|wan] [options]
```

| Action | What it does |
| --- | --- |
| `wake` | Wake the server |
| `sleep` | Suspend the server |
| `ssh` | Open an SSH session |
| `scp` | Copy files or folders |
| `rdp` | Direct remote desktop |
| `srdp` | Remote desktop through an SSH tunnel (same as `rdp` on LAN) |
| `status` | Check whether the SSH and RDP ports are open |
| `help` | Show all options |

### Examples

```powershell
.\debian.ps1                          # menus
.\debian.ps1 wake lan
.\debian.ps1 ssh wan -Wake
.\debian.ps1 srdp -wan -u debian
.\debian.ps1 scp lan .\notes.txt :~/  # upload
.\debian.ps1 scp -wan :~/log.txt .    # download
.\debian.ps1 status -lan
```

In `scp`, a path that starts with `:` is on the server.

### Common options

| Option | Meaning |
| --- | --- |
| `-u <user>` | Username |
| `-h <host>` | Host name or IP |
| `-p <port>` | Port for the chosen action |
| `-i <file>` | SSH private key |
| `-Wake` / `-NoWake` | Wake, or don't, before connecting |
| `-c <file>` | Another config file |
| `-Debug` | Show the resolved settings |

## Google Cloud Shell

Sign in once with `gcloud auth login`, then use `gcloud-shell` as the host:

```powershell
.\debian.ps1 ssh -h gcloud-shell
```

`sleep` and direct `rdp` are not available. `srdp` needs a desktop and `xrdp` running in Cloud Shell.

## Security

- Never commit `config.json` or `.env`.
- Use SSH keys rather than passwords.
- Don't expose the RDP port to the internet. Use `srdp`.
- Magic packets have no password. Anyone who knows your MAC address and can reach the port can wake or suspend the server.

## Building a release

`release.ps1` builds a single-file script, zips it with your config using AES-256, commits and pushes the source, and publishes a GitHub release. It needs `git`, `gh` and 7-Zip.

Add a `.env` file:

```ini
ZIP_PASSWORD=use-a-long-random-password
```

Add `.env`, `config.json` and `dist/` to `.gitignore`, then run:

```powershell
.\release.ps1 -Build   # build the script into dist\
.\release.ps1 -Zip     # build and zip
.\release.ps1          # publish
```
