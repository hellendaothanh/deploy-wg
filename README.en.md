# 🛡️ WireGuard VPN Server Manager (`deploy-wg.sh`)

[🇻🇳 Tiếng Việt](README.md) | [🇬🇧 English](README.en.md)

---

A professional, lightweight, $O(N)$-optimized **WireGuard VPN** server management toolset, 100% compliant with **POSIX Shell** (`sh`, `dash`, `bash`, `ash`, `zsh`) standards across Linux (Ubuntu/Debian, CentOS/RHEL/AlmaLinux, Arch), FreeBSD, and macOS.

Full bilingual support:
- **Vietnamese**: `deploy-wg.sh`, `install-wg.sh`, `README.md`
- **English**: `deploy-wg.en.sh`, `install-wg.en.sh`, `README.en.md`

---

## ✨ Key Features

- ⚙️ **Centralized Configuration File (`deploy-wg.conf`)**: Consolidates all previously scattered settings into a single, well-documented configuration file.
- 🔀 **Multi-Hub / Multi-Interface Support (`wg0`, `wg1`, `wg2`, ...)**: Manage multiple independent VPN networks on a single server (e.g., `wg0` for internal use, `wg1` for partners/guests).
- ⚡ **Zero-Downtime Hot Reload (`wg syncconf`)**: Add, delete, or modify clients without interrupting active client connections.
- 📊 **Real-Time Monitoring & Ping Health Check**:
  - Measures received/transmitted traffic (Rx/Tx MB) and latest handshake time.
  - Automatically pings client tunnel IPs to test real-world responsiveness.
- 🖼️ **Automated QR Code & PNG Export**: Generates PNG image files (`.png`) and ANSI text codes (`.qrcode.txt`) for easy sharing and mobile scanning.
- 🌐 **Batch Endpoint / Server IP Updates (`--update-endpoint`)**: Automatically updates the server endpoint across all client configurations when migrating servers or updating public IPs.
- 📦 **Comprehensive Backup & Restore**: Bundles and extracts all server configurations, keys, and client files to/from `.tar.gz` archives.
- 📝 **Audit Logging**: Fully traces all add, delete, and update operations, including timestamp and operator, in `deploy-wg.log`.
- ⏳ **Client Expiration Support**: Automatically removes VPN accounts when their validity period expires.
- 🖥️ **Interactive Menu & Flexible CLI**: Supports terminal graphical dialogs (`whiptail` / `dialog`) as well as a pure text-based interactive menu and rich CLI flags.
- 🌐 **Bilingual Support**: Complete Vietnamese (`deploy-wg.sh`) and English (`deploy-wg.en.sh`) script versions.

---

## 🚀 Getting Started

### 1. Automatic WireGuard Installation:
```bash
# Using the English installer
sudo ./deploy-wg.en.sh --install-wg

# Or Vietnamese installer
sudo ./deploy-wg.sh --install-wg
```

### 2. Initialize Server Configuration:
```bash
# Initialize default interface wg0 (deploy-wg.conf)
sudo ./deploy-wg.en.sh -i

# Or initialize a separate interface wg1 (deploy-wg1.conf)
sudo ./deploy-wg.en.sh -if wg1 -i
```

---

## 📖 Usage Guide

### 1. Interactive Menu:
```bash
# Open management menu in English (wg0)
sudo ./deploy-wg.en.sh -m

# Open management menu in Vietnamese (wg0)
sudo ./deploy-wg.sh -m

# Open management menu for interface wg1
sudo ./deploy-wg.en.sh -if wg1 -m
```

The menu provides comprehensive functions:
1. **Add new client** *(Full Tunnel or Split Tunnel options, expiration date)*
2. **Remove client** *(Checklist to select and delete multiple clients at once)*
3. **Show QR code / Configuration** *(Draws QR code and shows PNG file path)*
4. **List existing clients**
5. **View Connected Clients (Online / Traffic)**
6. **Sync / Reload configuration (Reload syncconf)**
7. **Switch Interface / Hub (Current: `wgX`)**
8. **Update Server IP/Endpoint for Clients**
9. **Backup Configuration (Export .tar.gz)**
10. **Restore Configuration (Import Backup)**
11. **View Audit Logs**
12. **Exit**

---

### 2. Command Line Interface (CLI):

#### ➕ Client Management:
```bash
# Create a new client (auto-incremented name/sequence)
sudo ./deploy-wg.en.sh

# Create client with custom name (e.g., macbook_pro)
sudo ./deploy-wg.en.sh macbook_pro

# Create client on interface wg1
sudo ./deploy-wg.en.sh -if wg1 user_partner

# Delete a client
sudo ./deploy-wg.en.sh -r macbook_pro
sudo ./deploy-wg.en.sh -if wg1 -r user_partner
```

#### 📊 Monitoring & Health Check:
```bash
# View connection status & traffic (Handshake + Traffic)
sudo ./deploy-wg.en.sh -s
sudo ./deploy-wg.en.sh -if wg1 -s

# View status with real-time Ping Health Check
sudo ./deploy-wg.en.sh -p
# or
sudo ./deploy-wg.en.sh --ping
```

#### 🔄 Update Endpoint / Change Server IP:
```bash
# Update new Public IP for all clients
sudo ./deploy-wg.en.sh --update-endpoint 103.74.254.40

# Update DDNS domain with custom UDP port
sudo ./deploy-wg.en.sh --update-endpoint vpn.mydomain.com 51820

# Update endpoint for interface wg1
sudo ./deploy-wg.en.sh -if wg1 --update-endpoint 103.74.254.40 51821
```

#### 📦 Backup & Restore:
```bash
# Backup to .tar.gz (timestamped filename automatically generated)
sudo ./deploy-wg.en.sh --backup
sudo ./deploy-wg.en.sh -if wg1 --backup

# Backup to a specific file
sudo ./deploy-wg.en.sh --backup backup_wg0_2026.tar.gz

# Restore from backup file
sudo ./deploy-wg.en.sh --restore backup_wg0_2026.tar.gz
```

#### 📝 View Audit Logs:
```bash
sudo ./deploy-wg.en.sh -l
# or
sudo ./deploy-wg.en.sh --log
```

#### ⚡ Hot Reload Configuration:
```bash
sudo ./deploy-wg.en.sh --reload
sudo ./deploy-wg.en.sh -if wg1 --reload
```

---

## ⚙️ Configuration File Structure (`deploy-wg.conf`)

```ini
# ------------------------------------------------------------------------------
# 1. [SERVER] - External network connection info (Public / Endpoint)
# ------------------------------------------------------------------------------
EXT_NET_IF="eth0"               # Physical network interface connected to the Internet
EXT_NET_IP="103.74.254.40"      # Public IP (WAN) or DDNS Domain
EXT_NET_PORT="64967"            # WireGuard Server UDP listening port

# ------------------------------------------------------------------------------
# 2. [NETWORK_IPV4] - Internal WireGuard VPN network (IPv4)
# ------------------------------------------------------------------------------
INT_NET_ADDRESS="10.48.88."     # VPN subnet assigned to clients (Prefix)
INT_NET_MASK="/24"              # Server Subnet Mask
INT_NET_DNS="1.1.1.1"           # DNS server assigned to clients
INT_NET_ALLOWED_IPS="0.0.0.0/0, ::/0" # Full Tunnel
CLIENT_INTERNAL_ALLOWED_IPS="192.168.1.0/24, 10.48.88.0/24" # Split Tunnel
INT_NET_MTU="1280"              # Optimal packet MTU

# ------------------------------------------------------------------------------
# 3. [SYSTEM] - Firewall and IP Forwarding
# ------------------------------------------------------------------------------
FW_TYPE="iptables"              # Firewall type: iptables, nftables, pf, none
SYSCTL_TYPE="linux"             # IP forwarding config: linux, freebsd, none

# ------------------------------------------------------------------------------
# 4. [STATE] - Client sequence tracker (Auto-incrementing)
# ------------------------------------------------------------------------------
SEQNO="12"
```

---

## 📁 Directory & Generated Files Structure

```text
├── deploy-wg.sh                # Main administration script (Vietnamese)
├── deploy-wg.en.sh             # Main administration script (English)
├── install-wg.sh               # WireGuard installation script (Vietnamese)
├── install-wg.en.sh            # WireGuard installation script (English)
├── README.md                   # Vietnamese Documentation
├── README.en.md                # English Documentation
├── deploy-wg.conf              # Central configuration for wg0
├── deploy-wg1.conf             # Configuration for wg1 (if using Multi-Hub)
├── deploy-wg.log               # Operation audit log
├── wghub.conf                  # Server interface config for wg0
├── wghub.key                   # Server private key for wg0
├── wgclient_<name>.conf        # VPN configuration file for client
├── wgclient_<name>.psk         # Additional pre-shared encryption key
├── wgclient_<name>.png         # Client QR code image file
└── wgclient_<name>.qrcode.txt   # Client QR code in ANSI text
```

---

## 🔒 Security & Data Integrity
- All configuration files and private keys are protected with `umask 077` permissions (only `root` has read/write access).
- Any client modification or deletion automatically creates `.bak` backups before execution.
- Precise `[Peer]` block removal using `awk` matched strictly against the Public Key, preventing accidental deletion of comments or unrelated configurations.
