
# SSH Port Forwarding

SSH port forwarding always follows the same core rule: **the first half is where SSH listens, and the second half is where the traffic goes.**

There are three types, depending on which direction the tunnel goes:

![cheatsheet](ssh-tunnels-cheat-sheet.png)

## Quick Cheat Sheet

| Flag | Syntax | Listens On | Forwards To | Best For |
| --- | --- | --- | --- | --- |
| **`-L`** | `local_port:dest_host:dest_port` | Your PC | Remote side | Accessing a remote service (RDP, DB, internal web app) |
| **`-R`** | `remote_port:dest_host:dest_port` | Remote server | Your PC side | Exposing a local dev server to a remote machine |
| **`-D`** | `local_port` | Your PC | Anywhere (SOCKS5) | Routing browser/app traffic through the server |

---

## 1. Local Forwarding (`-L`) — *Pull a remote service to your PC*

This is the one your `debian-man.ps1` `srdp` command uses.

**Syntax:**

```bash
ssh -L [bind_address:]local_port:target_host:target_port user@ssh_server

```

* **`[bind_address:]local_port`** → The address and port SSH opens **on your PC** (defaults to `127.0.0.1` if omitted).
* **`target_host:target_port`** → Where the **SSH server** forwards that traffic after it exits the encrypted tunnel. Notice that `target_host` (`localhost`) is evaluated from the **server's** point of view, not your PC's.

**Your `srdp` example:**

```bash
ssh -L 127.0.0.2:3390:localhost:3389 benzn_dev@debian-server

```

1. Your RDP client (`mstsc`) connects to `127.0.0.2:3390` on your PC.
2. SSH encrypts it and sends it through the SSH connection to `debian-server`.
3. `debian-server` delivers it to `localhost:3389` (its own `xrdp` service).

---

## 2. Remote Forwarding (`-R`) — *Expose a local service on the remote server*

The exact opposite of `-L`: SSH listens on the **remote server** and sends traffic back to your PC.

**Syntax:**

```bash
ssh -R [remote_bind:]remote_port:local_target_host:local_target_port user@ssh_server

```

* Useful when your PC is behind a firewall/NAT and you want someone on the remote server to reach a web server or app running on your PC (e.g., `ssh -R 8080:localhost:3000 user@server` exposes your PC's port `3000` on the server's port `8080`).

---

## 3. Dynamic Forwarding (`-D`) — *Turn SSH into a SOCKS proxy*

Instead of locking the tunnel to one destination host/port, SSH opens a **SOCKS5 proxy** on your PC and routes any app configured to use it out through the remote server.

**Syntax:**

```bash
ssh -D [bind_address:]local_port user@ssh_server

```

* Example: `ssh -D 1080 user@server` lets you point your browser's SOCKS proxy at `localhost:1080` so all your web traffic exits from the remote server.
