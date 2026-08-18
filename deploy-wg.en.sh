#!/bin/sh
# ==============================================================================
# deploy-wg.en.sh - Professional WireGuard VPN Server Manager (POSIX Compliant)
# Features: Checklist Menu, Safe Client Deletion, Runtime Sync (wg syncconf),
#           Online / Traffic Monitoring, Automated Configuration Backups.
# ==============================================================================

# Default WireGuard interface (can be changed via --interface wgX)
WG_IF="${WG_IF:-wg0}"

# Initialize file names based on active Interface
init_if_vars() {
    if [ "$WG_IF" = "wg0" ]; then
        CONF_FILE="deploy-wg.conf"
        HUB_CONF="wghub.conf"
        HUB_KEY="wghub.key"
        CLIENT_PREFIX="wgclient_"
    else
        CONF_FILE="deploy-${WG_IF}.conf"
        HUB_CONF="${WG_IF}.conf"
        HUB_KEY="${WG_IF}.key"
        CLIENT_PREFIX="${WG_IF}_client_"
    fi
    LOG_FILE="deploy-wg.log"
}

# --- Safe File Backup Helper ---
backup_file() {
    file="$1"
    if [ -f "$file" ]; then
        cp -p "$file" "${file}.bak" 2>/dev/null || true
    fi
}

# --- Operation Audit Log Helper ---
log_audit() {
    action="$1"
    detail="${2:-}"
    user_exec="${SUDO_USER:-$(whoami 2>/dev/null || echo 'unknown')}"
    timestamp="$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || date)"
    printf "[%s] [%s] [%s] %s %s\n" "$timestamp" "$user_exec" "$WG_IF" "$action" "$detail" >> "$LOG_FILE" 2>/dev/null || true
}

# --- 1. Environment & WireGuard Installation Check ---
check_if_wg_is_installed() {
    command -v wg >/dev/null 2>&1 || {
        echo 'Command "wg" not found. WireGuard is not installed.'
        echo 'You can run "./deploy-wg.en.sh --install-wg" to install automatically.'
        exit 1
    }
}

install_wireguard() {
    OS="$(uname -s)"
    echo "Installing WireGuard for $OS..."
    case "$OS" in
        Linux)
            if command -v apt-get >/dev/null; then
                apt-get update && apt-get install -y wireguard wireguard-tools qrencode iptables curl
            elif command -v yum >/dev/null; then
                yum install -y epel-release && yum install -y wireguard-tools qrencode iptables curl
            elif command -v dnf >/dev/null; then
                dnf install -y wireguard-tools qrencode iptables curl
            elif command -v pacman >/dev/null; then
                pacman -S --noconfirm wireguard-tools qrencode iptables curl
            else
                echo "Package manager not supported. Please install WireGuard manually."
                exit 1
            fi
            ;;
        FreeBSD)
            pkg install -y wireguard qrencode
            ;;
        Darwin)
            if command -v brew >/dev/null; then
                brew install wireguard-tools qrencode
            else
                echo "Homebrew is required. Please install Homebrew first."
                exit 1
            fi
            ;;
        *)
            echo "Operating system $OS is not automatically supported."
            exit 1
            ;;
    esac
    echo "WireGuard has been installed successfully."
}

# --- 2. Automatic Network & System Detection ---
detect_ext_net_if() {
    if [ "$(uname -s)" = "FreeBSD" ] || [ "$(uname -s)" = "Darwin" ]; then
        route get default 2>/dev/null | awk '$1 == "interface:" { print $2 }'
    elif [ "$(uname -s)" = "Linux" ]; then
        ip route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}' | head -n 1
    fi
}

detect_ext_net_ip() {
    dev_if="$1"
    WAN_IP=""
    
    # 2s timeout to avoid hanging if internet is unavailable
    if command -v curl >/dev/null; then
        WAN_IP=$(curl -s4m 2 https://ifconfig.me 2>/dev/null || curl -s4m 2 https://api.ipify.org 2>/dev/null || curl -s4m 2 https://icanhazip.com 2>/dev/null)
    elif command -v wget >/dev/null; then
        WAN_IP=$(wget -qO- -T 2 https://ifconfig.me 2>/dev/null || wget -qO- -T 2 https://api.ipify.org 2>/dev/null)
    fi

    if [ -n "$WAN_IP" ]; then
        echo "$WAN_IP"
    elif [ "$(uname -s)" = "Linux" ]; then
        ip -4 addr show dev "$dev_if" 2>/dev/null | awk '$1 == "inet" { print $2; exit }' | cut -d/ -f1
    elif [ "$(uname -s)" = "FreeBSD" ] || [ "$(uname -s)" = "Darwin" ]; then
        ifconfig "$dev_if" 2>/dev/null | awk '$1 == "inet" { print $2; exit }'
    fi
}

detect_fw_type() {
    if [ "$(uname -s)" = "FreeBSD" ] || [ "$(uname -s)" = "Darwin" ]; then
        echo "pf"
    elif [ "$(uname -s)" = "Linux" ]; then
        echo "iptables"
    fi
}

detect_sysctl_type() {
    if [ "$(uname -s)" = "FreeBSD" ] || [ "$(uname -s)" = "Darwin" ]; then
        echo "freebsd"
    elif [ "$(uname -s)" = "Linux" ]; then
        echo "linux"
    fi
}

check_if_ipv6_is_available() {
    if [ -f forceipv6.txt ]; then
        return 0
    elif [ "$(uname -s)" = "FreeBSD" ] || [ "$(uname -s)" = "Darwin" ]; then
        IPV6ADR=$(ifconfig "$1" 2>/dev/null | awk '$1 == "inet6" { print $2 }' | grep -v "%$1$")
        [ -n "$IPV6ADR" ] && return 0
    elif [ "$(uname -s)" = "Linux" ]; then
        ip -6 addr 2>/dev/null | grep -i 'scope global' > /dev/null 2>&1 && return 0
    fi
    return 1
}

# --- 3. Read & Initialize Central Configuration (deploy-wg.conf / deploy-wgX.conf) ---
write_initial_configuration() {
    init_if_vars
    if [ ! -f "$CONF_FILE" ]; then
        echo "Initializing new configuration file for interface [$WG_IF]: $CONF_FILE..."
        DETECTED_IF=$(detect_ext_net_if)
        [ -z "$DETECTED_IF" ] && DETECTED_IF="eth0"
        DETECTED_IP=$(detect_ext_net_ip "$DETECTED_IF")
        [ -z "$DETECTED_IP" ] && DETECTED_IP="127.0.0.1"

        # Calculate unique subnet and port for each interface to avoid conflict
        if_num=$(echo "$WG_IF" | tr -dc '0-9')
        if_num="${if_num:-0}"
        
        RND_PORT=$(( 51820 + if_num ))
        if [ "$if_num" = "0" ]; then
            RND_PORT="$( (shuf -i 1025-65535 -n 1 2>/dev/null || jot -r 1 1025 65535 2>/dev/null || echo 64967) )"
        fi
        RNDNET1="48"
        RNDNET2=$(( 88 + if_num ))

        cat > "$CONF_FILE" << EOF
# ==============================================================================
#                 WIREGUARD SERVER CONFIGURATION [$WG_IF] ($CONF_FILE)
# ==============================================================================

# ------------------------------------------------------------------------------
# 1. [SERVER] - External Network Information (Public / Endpoint)
# ------------------------------------------------------------------------------
WG_INTERFACE="${WG_IF}"
EXT_NET_IF="${DETECTED_IF}"
EXT_NET_IP="${DETECTED_IP}"
EXT_NET_PORT="${RND_PORT}"

# ------------------------------------------------------------------------------
# 2. [NETWORK_IPV4] - Internal WireGuard VPN Network (IPv4)
# ------------------------------------------------------------------------------
INT_NET_ADDRESS="10.${RNDNET1}.${RNDNET2}."
INT_NET_MASK="/24"
INT_NET_DNS="1.1.1.1"
INT_NET_ALLOWED_IPS="0.0.0.0/0, ::/0"
CLIENT_INTERNAL_ALLOWED_IPS="10.${RNDNET1}.${RNDNET2}.0/24"
INT_NET_MTU="1280"

# ------------------------------------------------------------------------------
# 3. [SYSTEM] - Firewall & Packet Forwarding
# ------------------------------------------------------------------------------
FW_TYPE="$(detect_fw_type)"
SYSCTL_TYPE="$(detect_sysctl_type)"

# ------------------------------------------------------------------------------
# 4. [STATE] - Client Sequence Counter (Auto-incrementing)
# ------------------------------------------------------------------------------
SEQNO="10"
EOF
    fi

    # Read variables safely from interface configuration file
    . "./$CONF_FILE"

    INT_NET_ADDRESS_MASK="/32"
    INT_NET_HUB_IP="${INT_NET_ADDRESS}1"
    INT_NET_CLIENT_ALLOWEDIPS="${INT_NET_ALLOWED_IPS}"

    NET6=false
    if check_if_ipv6_is_available "$EXT_NET_IF"; then
        NET6=true
        NET6MODE="masquerade"
        INT_NET6_MASK="/64"
        INT_NET6_DNS="2606:4700:4700::1111"
        if_hex=$(printf "%x" "$if_num" 2>/dev/null || echo "1")
        INT_NET6_ADDRESS="fd48:8888:9999:000${if_hex}::"
        INT_NET6_ADDRESS_MASK="/128"
        INT_NET6_HUB_IP="${INT_NET6_ADDRESS}1"
    fi

    check_if_wg_is_installed
    [ -f "$HUB_KEY" ] || create_hub_key
}

get_seq_no() {
    CURRENT_SEQ=$(grep -E '^[[:space:]]*SEQNO=' "$CONF_FILE" 2>/dev/null | awk -F '=' '{gsub(/["'\'' ]/,"",$2); print $2}')
    CURRENT_SEQ="${CURRENT_SEQ:-10}"
    NEXT_SEQ=$((CURRENT_SEQ + 1))

    awk -v next_seq="$NEXT_SEQ" '
        BEGIN { updated = 0 }
        /^[[:space:]]*SEQNO=/ {
            print "SEQNO=\"" next_seq "\""
            updated = 1
            next
        }
        { print }
        END {
            if (updated == 0) print "SEQNO=\"" next_seq "\""
        }
    ' "$CONF_FILE" > "${CONF_FILE}.tmp" && mv "${CONF_FILE}.tmp" "$CONF_FILE"

    echo "$CURRENT_SEQ"
}

get_internal_allowed_ips() {
    ips=$(grep -E '^[[:space:]]*CLIENT_INTERNAL_ALLOWED_IPS=' "$CONF_FILE" 2>/dev/null | awk -F '=' '{gsub(/["'\'' ]/,"",$2); print $2}')
    if [ -z "$ips" ]; then
        int_addr=$(grep -E '^[[:space:]]*INT_NET_ADDRESS=' "$CONF_FILE" 2>/dev/null | awk -F '=' '{gsub(/["'\'' ]/,"",$2); print $2}')
        ips="${int_addr:-10.48.88.}0/24"
    fi
    echo "$ips"
}

create_hub_key() {
    echo "Generating server key $HUB_KEY for interface [$WG_IF]..."
    wg genkey > "$HUB_KEY" || {
        echo "Error: Cannot create file $HUB_KEY (Check directory write permissions)."
        exit 1
    }
}

# --- 4. Firewall Rule Generation ---
generate_firewall_rules() {
    FW_TYPE="${1:-iptables}"
    case "$FW_TYPE" in
        iptables)
            cat << EOF
PostUp = iptables -t nat -A POSTROUTING -o $EXT_NET_IF -j MASQUERADE || true
PostUp = iptables -I FORWARD -i %i -j ACCEPT || true
PostUp = iptables -A FORWARD -o %i -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT || true
PostUp = iptables -t mangle -A POSTROUTING -p tcp --tcp-flags SYN,RST SYN -o $EXT_NET_IF -j TCPMSS --clamp-mss-to-pmtu || true
EOF
            if $NET6; then
                cat << EOF
PostUp = ip6tables -t nat -A POSTROUTING -o $EXT_NET_IF -j MASQUERADE || true
PostUp = ip6tables -I FORWARD -i %i -j ACCEPT || true
PostUp = ip6tables -A FORWARD -o %i -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT || true
PostUp = ip6tables -t mangle -A POSTROUTING -p tcp --tcp-flags SYN,RST SYN -o $EXT_NET_IF -j TCPMSS --clamp-mss-to-pmtu || true
EOF
            fi
            cat << EOF
PostDown = iptables -t nat -D POSTROUTING -o $EXT_NET_IF -j MASQUERADE || true
PostDown = iptables -D FORWARD -i %i -j ACCEPT || true
PostDown = iptables -D FORWARD -o %i -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT || true
PostDown = iptables -t mangle -D POSTROUTING -p tcp --tcp-flags SYN,RST SYN -o $EXT_NET_IF -j TCPMSS --clamp-mss-to-pmtu || true
EOF
            if $NET6; then
                cat << EOF
PostDown = ip6tables -t nat -D POSTROUTING -o $EXT_NET_IF -j MASQUERADE || true
PostDown = ip6tables -D FORWARD -i %i -j ACCEPT || true
PostDown = ip6tables -D FORWARD -o %i -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT || true
PostDown = ip6tables -t mangle -D POSTROUTING -p tcp --tcp-flags SYN,RST SYN -o $EXT_NET_IF -j TCPMSS --clamp-mss-to-pmtu || true
EOF
            fi
            ;;
        nft)
            cat << EOF
PostUp = nft add table inet wg_%i 2>/dev/null || true
PostUp = nft add chain inet wg_%i fwd '{ type filter hook forward priority 0; }' 2>/dev/null || true
PostUp = nft add rule inet wg_%i fwd iifname %i accept 2>/dev/null || true
PostUp = nft add rule inet wg_%i fwd oifname %i ct state related,established accept 2>/dev/null || true
PostUp = nft add table ip wg_%i 2>/dev/null || true
PostUp = nft add chain ip wg_%i nat '{ type nat hook postrouting priority 0; }' 2>/dev/null || true
PostUp = nft add rule ip wg_%i nat oifname $EXT_NET_IF masquerade 2>/dev/null || true
PostDown = nft delete table inet wg_%i 2>/dev/null || true
PostDown = nft delete table ip wg_%i 2>/dev/null || true
EOF
            ;;
        none)
            echo '# Firewall rules disabled ("none" in deploy-wg.conf)'
            ;;
        *)
            echo "# Unknown firewall type: $FW_TYPE"
            ;;
    esac
}

# --- 5. IP Calculation & Hub Configuration ---
create_hub_conf() {
    echo "Creating configuration file $HUB_CONF for [$WG_IF]..."
    backup_file "$HUB_CONF"

    cat > "$HUB_CONF" << EOF
# Hub configuration for interface [$WG_IF] on $(hostname 2>/dev/null || echo "server") on $(date)
[Interface]
Address = $INT_NET_HUB_IP$INT_NET_MASK$($NET6 && echo ", $INT_NET6_HUB_IP$INT_NET6_MASK")
ListenPort = $EXT_NET_PORT
PrivateKey = $(cat "$HUB_KEY")
SaveConfig = false
MTU = $INT_NET_MTU
EOF

    generate_firewall_rules "$FW_TYPE" >> "$HUB_CONF"

    case "$SYSCTL_TYPE" in
        linux)
            cat >> "$HUB_CONF" << EOF
PostUp = sysctl -q -w net.ipv4.ip_forward=1 net.ipv6.conf.all.forwarding=1 || true
PostDown = sysctl -q -w net.ipv4.ip_forward=0 net.ipv6.conf.all.forwarding=0 || true
EOF
            ;;
        freebsd)
            cat >> "$HUB_CONF" << EOF
PostUp = sysctl net.inet.ip.forwarding=1 net.inet6.ip6.forwarding=1 || true
PostDown = sysctl net.inet.ip.forwarding=0 net.inet6.ip6.forwarding=0 || true
EOF
            ;;
    esac

    echo "Created $HUB_CONF ($EXT_NET_IP:$EXT_NET_PORT on interface $EXT_NET_IF)."
}

ip2int() {
    IFS=. read -r a b c d << EOF
$1
EOF
    echo $(( (a << 24) | (b << 16) | (c << 8) | d ))
}

int2ip() {
    echo "$(( ($1 >> 24) & 255 )).$(( ($1 >> 16) & 255 )).$(( ($1 >> 8) & 255 )).$(( $1 & 255 ))"
}

create_new_client_ip() {
    IFS=/ read -r base_ip netmask << EOF
$1
EOF
    seqno=$2
    bitmask=$(( 0xffffffff << (32 - netmask) ))
    calc_ip="$(int2ip $(( ($(ip2int "$base_ip") & bitmask) + seqno )))"

    [ "${3:-full}" = "ip" ] && echo "$calc_ip" || echo "$calc_ip/$netmask"
}

# --- WireGuard Server Synchronization Helper (syncconf / reload) ---
sync_wg_hub() {
    if ! command -v wg >/dev/null 2>&1; then
        echo "Error: WireGuard tool (wg) not found."
        return 1
    fi
    
    if [ ! -f "$HUB_CONF" ]; then
        echo "Error: Configuration file $HUB_CONF not found to sync."
        return 1
    fi

    # Check if interface is currently active (POSIX standard)
    if wg show interfaces 2>/dev/null | grep -E -q "(^|[[:space:]])${WG_IF}([[:space:]]|$)"; then
        if wg syncconf "$WG_IF" "$HUB_CONF" 2>/dev/null; then
            echo "Successfully synchronized $HUB_CONF into interface $WG_IF (wg syncconf success)."
        else
            echo "Warning: wg syncconf failed. Attempting peer-only reload..."
            tmp_peers=$(mktemp 2>/dev/null || echo "/tmp/wg_peers_$$.$(date +%s)")
            awk '/^[[:space:]]*\[Peer\]/ {p=1} p {print}' "$HUB_CONF" > "$tmp_peers" 2>/dev/null
            if [ -s "$tmp_peers" ]; then
                wg syncconf "$WG_IF" "$tmp_peers" 2>/dev/null || echo "Error loading peers into $WG_IF."
            fi
            rm -f "$tmp_peers"
        fi
    else
        echo "Interface $WG_IF is not active. You can start it with: wg-quick up ./$HUB_CONF"
    fi
}

# --- 6. Client Management (Add / Delete / QR Code / Expiry) ---
validate_client_name() {
    [ -z "${1:-}" ] && return 1
    case "$1" in
        *[!a-zA-Z0-9_-]*) return 1 ;;
        *) return 0 ;;
    esac
}

get_expiry_timestamp() {
    days=$1
    case "$(uname -s)" in
        Darwin|FreeBSD) date -v+${days}d +%s 2>/dev/null || date -d "+${days} days" +%s 2>/dev/null ;;
        *)              date -d "+${days} days" +%s 2>/dev/null ;;
    esac
}

check_expired_clients() {
    for expfile in "${CLIENT_PREFIX}"*.expiry; do
        [ -f "$expfile" ] || continue
        CLIENT_NAME=$(basename "$expfile" .expiry | sed "s/^${CLIENT_PREFIX}//")
        EXPIRY=$(cat "$expfile" 2>/dev/null)
        NOW=$(date +%s)
        if [ -n "$EXPIRY" ] && [ "$NOW" -gt "$EXPIRY" ]; then
            echo "Client $CLIENT_NAME [$WG_IF] has expired. Automatically removing..."
            delete_client "$CLIENT_NAME"
        fi
    done
}

delete_client() {
    CLIENT_NAME="$1"
    CLIENT_CONF="${CLIENT_PREFIX}${CLIENT_NAME}.conf"
    CLIENT_KEY="${CLIENT_PREFIX}${CLIENT_NAME}.key"
    CLIENT_PSK="${CLIENT_PREFIX}${CLIENT_NAME}.psk"
    CLIENT_EXPIRY="${CLIENT_PREFIX}${CLIENT_NAME}.expiry"

    if [ ! -f "$CLIENT_CONF" ]; then
        echo "Client '$CLIENT_NAME' does not exist on interface [$WG_IF]."
        return 1
    fi

    # Retrieve public key
    CLIENT_PUBKEY=""
    if [ -f "$CLIENT_KEY" ]; then
        CLIENT_PUBKEY=$(wg pubkey < "$CLIENT_KEY" 2>/dev/null)
    elif [ -f "$CLIENT_CONF" ]; then
        CLIENT_PRIVKEY=$(grep -E '^[[:space:]]*PrivateKey' "$CLIENT_CONF" | awk -F '=' '{gsub(/[ \t]/,"",$2); print $2}')
        [ -n "$CLIENT_PRIVKEY" ] && CLIENT_PUBKEY=$(echo "$CLIENT_PRIVKEY" | wg pubkey 2>/dev/null)
    fi

    # Remove peer from runtime interface if currently running
    if [ -n "$CLIENT_PUBKEY" ] && wg show interfaces 2>/dev/null | grep -E -q "(^|[[:space:]])${WG_IF}([[:space:]]|$)"; then
        wg set "$WG_IF" peer "$CLIENT_PUBKEY" remove 2>/dev/null || true
    fi

    # Backup HUB_CONF before editing
    backup_file "$HUB_CONF"

    # Remove [Peer] block from HUB_CONF using safe line-filtering awk
    if [ -f "$HUB_CONF" ]; then
        if [ -n "$CLIENT_PUBKEY" ]; then
            # Delete [Peer] block by matching Public Key
            awk -v pk="$CLIENT_PUBKEY" '
                /^[[:space:]]*\[Peer\]/ {
                    if (in_peer) {
                        if (peer_block !~ pk) printf "%s", peer_block
                    }
                    in_peer = 1
                    peer_block = $0 "\n"
                    next
                }
                in_peer {
                    peer_block = peer_block $0 "\n"
                    next
                }
                { print }
                END {
                    if (in_peer && peer_block !~ pk) printf "%s", peer_block
                }
            ' "$HUB_CONF" > "${HUB_CONF}.tmp" && mv "${HUB_CONF}.tmp" "$HUB_CONF"
        else
            # Fallback delete by comment "# <SEQNO>: <CLIENT_NAME>"
            awk -v cn=": $CLIENT_NAME" '
                /^[[:space:]]*\[Peer\]/ {
                    if (in_peer) {
                        if (peer_block !~ cn) printf "%s", peer_block
                    }
                    in_peer = 1
                    peer_block = $0 "\n"
                    next
                }
                in_peer {
                    peer_block = peer_block $0 "\n"
                    next
                }
                { print }
                END {
                    if (in_peer && peer_block !~ cn) printf "%s", peer_block
                }
            ' "$HUB_CONF" > "${HUB_CONF}.tmp" && mv "${HUB_CONF}.tmp" "$HUB_CONF"
        fi
    fi

    rm -f "$CLIENT_CONF" "$CLIENT_KEY" "$CLIENT_PSK" "$CLIENT_EXPIRY" \
          "${CLIENT_PREFIX}${CLIENT_NAME}.qrcode.txt" "${CLIENT_PREFIX}${CLIENT_NAME}.uci.txt" 2>/dev/null

    echo "Successfully deleted client '$CLIENT_NAME' from interface [$WG_IF]."
    log_audit "DELETE" "client '$CLIENT_NAME'"
    sync_wg_hub
}

create_new_client_conf_wg_quick() {
    SEQNO="$1"
    CONF_NAME="$2"

    privkey=$(wg genkey) || { echo "Error: Failed to generate private key"; exit 1; }
    psk=$(wg genpsk) || { echo "Error: Failed to generate preshared key"; exit 1; }

    echo "$privkey" > "${CLIENT_PREFIX}$CONF_NAME.key"
    echo "$psk" > "${CLIENT_PREFIX}$CONF_NAME.psk"

    hub_pubkey=$(wg pubkey < "$HUB_KEY" 2>/dev/null) || { echo "Error: Unable to read $HUB_KEY"; exit 1; }

    cat > "${CLIENT_PREFIX}$CONF_NAME.conf" << EOF
# $SEQNO: $CONF_NAME ($WG_IF)
[Interface]
Address = $(create_new_client_ip "${INT_NET_ADDRESS}0$INT_NET_MASK" "$SEQNO")$($NET6 && echo ", $INT_NET6_ADDRESS$SEQNO$INT_NET6_MASK")
DNS = $INT_NET_DNS$($NET6 && echo ", $INT_NET6_DNS")
PrivateKey = $privkey
MTU = $INT_NET_MTU

[Peer]
PublicKey = $hub_pubkey
PresharedKey = $psk
AllowedIPs = ${CLIENT_ALLOWEDIPS:-$INT_NET_CLIENT_ALLOWEDIPS}
Endpoint = $EXT_NET_IP:$EXT_NET_PORT
PersistentKeepalive = 25
EOF
}

add_client_to_hub_conf() {
    SEQNO="$1"
    CONF_NAME="$2"

    CLIENT_PUBKEY=$(wg pubkey < "${CLIENT_PREFIX}$CONF_NAME.key" 2>/dev/null)
    CLIENT_PSK=$(cat "${CLIENT_PREFIX}$CONF_NAME.psk" 2>/dev/null)
    CLIENT_IPV4="$(create_new_client_ip "${INT_NET_ADDRESS}0$INT_NET_MASK" "$SEQNO" "ip")$INT_NET_ADDRESS_MASK"
    CLIENT_ALLOWEDIPS_ARG="$CLIENT_IPV4"
    if $NET6; then
        CLIENT_ALLOWEDIPS_ARG="$CLIENT_ALLOWEDIPS_ARG,$INT_NET6_ADDRESS$1$INT_NET6_ADDRESS_MASK"
    fi

    # Backup HUB_CONF
    backup_file "$HUB_CONF"

    cat >> "$HUB_CONF" << EOF

# $SEQNO: $CONF_NAME
[Peer]
PublicKey = $CLIENT_PUBKEY
PresharedKey = $CLIENT_PSK
AllowedIPs = $CLIENT_ALLOWEDIPS_ARG
EOF
    
    # Load directly into runtime interface
    if wg show interfaces 2>/dev/null | grep -E -q "(^|[[:space:]])${WG_IF}([[:space:]]|$)"; then
        wg set "$WG_IF" peer "$CLIENT_PUBKEY" preshared-key "${CLIENT_PREFIX}$CONF_NAME.psk" allowed-ips "$CLIENT_ALLOWEDIPS_ARG" 2>/dev/null && \
            echo "Loaded peer $CONF_NAME into runtime interface $WG_IF."
    fi
}

print_client_qrcode() {
    cname="$1"
    conf_file="${CLIENT_PREFIX}${cname}.conf"
    qr_txt="${CLIENT_PREFIX}${cname}.qrcode.txt"
    qr_png="${CLIENT_PREFIX}${cname}.png"

    if [ ! -f "$conf_file" ]; then
        echo "Error: Configuration file $conf_file not found."
        return 1
    fi

    if command -v qrencode >/dev/null 2>&1; then
        # Export QR code as PNG image for convenient file transfer
        qrencode -o "$qr_png" < "$conf_file" 2>/dev/null || true
        # Export QR code as ANSI/UTF-8 terminal text
        qrencode -t ansiutf8 < "$conf_file" > "$qr_txt" 2>/dev/null || qrencode -t utf8 < "$conf_file" > "$qr_txt" 2>/dev/null || true
        
        if [ -s "$qr_txt" ]; then
            cat "$qr_txt"
        else
            qrencode -t ansiutf8 < "$conf_file" 2>/dev/null || true
        fi
        echo ""
        echo "================================================================="
        echo " QR Code for client: $cname [$WG_IF]"
        [ -f "$qr_png" ] && echo "  - PNG QR Code image:  $qr_png"
        echo "  - VPN Config file:    $conf_file"
        echo "  - Scan this QR code with the WireGuard mobile app."
        echo "================================================================="
    else
        echo "================================================================="
        echo " Client Configuration: $conf_file"
        echo " (Install 'qrencode' to display QR code directly on terminal)"
        echo "================================================================="
        cat "$conf_file"
        echo "================================================================="
    fi
}

create_new_client() {
    SEQNO="$1"
    CONF_NAME="$2"

    create_new_client_conf_wg_quick "$SEQNO" "$CONF_NAME"
    add_client_to_hub_conf "$SEQNO" "$CONF_NAME"
    print_client_qrcode "$CONF_NAME"
    rm -f "${CLIENT_PREFIX}$CONF_NAME.key"
    log_audit "ADD" "client '$CONF_NAME' (IP: ${INT_NET_ADDRESS}${SEQNO})"
}

# --- Server Endpoint Update Helper for All Clients ---
update_server_endpoint() {
    NEW_ENDPOINT="$1"
    NEW_PORT="${2:-$EXT_NET_PORT}"

    if [ -z "$NEW_ENDPOINT" ]; then
        echo "Error: New IP address or Domain is required (e.g., $0 --update-endpoint 103.x.x.x)."
        return 1
    fi

    echo "Updating Endpoint to: $NEW_ENDPOINT:$NEW_PORT for all clients on [$WG_IF]..."

    # 1. Update deploy-<if>.conf config file
    if [ -f "$CONF_FILE" ]; then
        awk -v nip="$NEW_ENDPOINT" -v nport="$NEW_PORT" '
            /^[[:space:]]*EXT_NET_IP=/   { print "EXT_NET_IP=\"" nip "\""; next }
            /^[[:space:]]*EXT_NET_PORT=/ { print "EXT_NET_PORT=\"" nport "\""; next }
            { print }
        ' "$CONF_FILE" > "${CONF_FILE}.tmp" && mv "${CONF_FILE}.tmp" "$CONF_FILE"
    fi

    # 2. Update all client config files and regenerate QR code & PNG
    UPDATED_COUNT=0
    for f in "${CLIENT_PREFIX}"*.conf; do
        [ -f "$f" ] || continue
        cname=$(echo "$f" | sed -e "s/^${CLIENT_PREFIX}//" -e 's/\.conf$//')

        awk -v ep="${NEW_ENDPOINT}:${NEW_PORT}" '
            /^[[:space:]]*Endpoint[[:space:]]*=/ {
                print "Endpoint = " ep
                next
            }
            { print }
        ' "$f" > "${f}.tmp" && mv "${f}.tmp" "$f"

        # Regenerate QR text & PNG image
        if command -v qrencode >/dev/null 2>&1; then
            qrencode -o "${CLIENT_PREFIX}${cname}.png" < "$f" 2>/dev/null || true
            qrencode -t ansiutf8 < "$f" > "${CLIENT_PREFIX}${cname}.qrcode.txt" 2>/dev/null || true
        fi
        UPDATED_COUNT=$((UPDATED_COUNT + 1))
        echo "  - Updated: $f (and regenerated QR PNG)"
    done

    # 3. Log audit event
    log_audit "UPDATE_ENDPOINT" "new endpoint '$NEW_ENDPOINT:$NEW_PORT' ($UPDATED_COUNT clients updated)"

    echo "================================================================="
    echo " Complete! Updated Endpoint for $UPDATED_COUNT clients on [$WG_IF]."
    echo " Server configuration file: $CONF_FILE"
    echo "================================================================="
}

# --- 7. View Online Status / Traffic & Ping Health Check (O(N) Complexity) ---
show_wg_status() {
    DO_PING="${1:-0}"
    if ! command -v wg >/dev/null 2>&1; then
        echo "Command 'wg' is not available."
        return 1
    fi

    if ! wg show interfaces 2>/dev/null | grep -E -q "(^|[[:space:]])${WG_IF}([[:space:]]|$)"; then
        echo "Interface $WG_IF is not running or not active."
        return 1
    fi

    DUMP_FILE=$(mktemp 2>/dev/null || echo "/tmp/wg_dump_$$.$(date +%s)")
    wg show "$WG_IF" dump 2>/dev/null | tail -n +2 > "$DUMP_FILE"

    NOW=$(date +%s)
    printf "=== CLIENT CONNECTION STATUS [%s] ===\n" "$WG_IF"
    printf "Server Port: %s | Endpoint: %s\n" "$EXT_NET_PORT" "$EXT_NET_IP"
    [ "$DO_PING" = "1" ] && printf "Mode: Ping Health Check (Active Tunnel Verification)\n"
    printf "\n"

    TOTAL_CLIENTS=0
    ONLINE_CLIENTS=0
    PING_SUCCESS_COUNT=0

    for f in "${CLIENT_PREFIX}"*.conf; do
        [ -f "$f" ] || continue
        cname=$(echo "$f" | sed -e "s/^${CLIENT_PREFIX}//" -e 's/\.conf$//')
        TOTAL_CLIENTS=$((TOTAL_CLIENTS + 1))

        cpriv=$(grep -E '^[[:space:]]*PrivateKey' "$f" | awk -F '=' '{gsub(/[ \t]/,"",$2); print $2}')
        client_ip=$(grep -E '^[[:space:]]*Address' "$f" | awk -F '=' '{gsub(/[ \t]/,"",$2); print $2}' | cut -d/ -f1 | cut -d, -f1)
        cpub=""
        [ -n "$cpriv" ] && cpub=$(echo "$cpriv" | wg pubkey 2>/dev/null)

        if [ -n "$cpub" ]; then
            awk_res=$(awk -v pk="$cpub" -v now="$NOW" '
                $1 == pk {
                    ep = $3
                    lhand = $5
                    rx = $6
                    tx = $7
                    if (lhand > 0) {
                        diff = now - lhand
                        if (diff < 180) {
                            st = sprintf("[ONLINE] (%ds ago)", diff)
                            on = 1
                        } else {
                            st = sprintf("[OFFLINE] (%d min ago)", int(diff/60))
                            on = 0
                        }
                    } else {
                        st = "[REGISTERED - NO HANDSHAKE YET]"
                        on = 0
                    }
                    printf "%s|%s|%.2f MB|%.2f MB|%d\n", st, ep, rx/1048576, tx/1048576, on
                    found = 1
                    exit
                }
                END { if (!found) print "NOT_FOUND" }
            ' "$DUMP_FILE")

            if [ "$awk_res" != "NOT_FOUND" ] && [ -n "$awk_res" ]; then
                IFS='|' read -r st ep rx_mb tx_mb on_flag << EOF
$awk_res
EOF
                [ "$on_flag" = "1" ] && ONLINE_CLIENTS=$((ONLINE_CLIENTS + 1))

                ping_info=""
                if [ "$DO_PING" = "1" ] && [ -n "$client_ip" ]; then
                    # Send 1 packet with 1s timeout (-c 1 -W 1 on Linux, -c 1 -t 1 on BSD/macOS)
                    if ping -c 1 -W 1 "$client_ip" >/dev/null 2>&1 || ping -c 1 -t 1 "$client_ip" >/dev/null 2>&1; then
                        ping_info="[PING: OK]"
                        PING_SUCCESS_COUNT=$((PING_SUCCESS_COUNT + 1))
                    else
                        ping_info="[PING: NO RESPONSE]"
                    fi
                fi

                printf "Client: %s (VPN IP: %s)\n" "$cname" "${client_ip:-N/A}"
                if [ -n "$ping_info" ]; then
                    printf "  - Status:   %s | Ping: %s\n" "$st" "$ping_info"
                else
                    printf "  - Status:   %s\n" "$st"
                fi
                printf "  - Endpoint: %s\n" "$ep"
                printf "  - Traffic:  Rx %s | Tx %s\n\n" "$rx_mb" "$tx_mb"
            else
                printf "Client: %s (VPN IP: %s)\n" "$cname" "${client_ip:-N/A}"
                printf "  - Status:   [NOT LOADED ON INTERFACE %s]\n\n" "$WG_IF"
            fi
        else
            printf "Client: %s\n" "$cname"
            printf "  - Status:   [CLIENT KEY ERROR]\n\n"
        fi
    done

    rm -f "$DUMP_FILE"
    printf "-------------------------------------------\n"
    if [ "$DO_PING" = "1" ]; then
        printf "Total clients [%s]: %s | Online: %s | Ping OK: %s\n" "$WG_IF" "$TOTAL_CLIENTS" "$ONLINE_CLIENTS" "$PING_SUCCESS_COUNT"
    else
        printf "Total clients [%s]: %s | Currently Online: %s\n" "$WG_IF" "$TOTAL_CLIENTS" "$ONLINE_CLIENTS"
    fi
}

# --- 8. Backup & Restore ---
backup_all_configs() {
    OUT_FILE="${1:-}"
    if [ -z "$OUT_FILE" ]; then
        TIMESTAMP=$(date +%Y%m%d_%H%M%S 2>/dev/null || date +%s)
        OUT_FILE="wireguard_${WG_IF}_backup_${TIMESTAMP}.tar.gz"
    fi

    # Collect list of files to backup
    set --
    [ -f "$CONF_FILE" ] && set -- "$@" "$CONF_FILE"
    [ -f "$HUB_CONF" ] && set -- "$@" "$HUB_CONF"
    [ -f "$HUB_KEY" ] && set -- "$@" "$HUB_KEY"

    for f in "${CLIENT_PREFIX}"*; do
        [ -f "$f" ] || continue
        case "$f" in
            *.bak|*.tmp) continue ;;
            *) set -- "$@" "$f" ;;
        esac
    done

    if [ $# -eq 0 ]; then
        echo "No configuration files found for [$WG_IF] to backup."
        return 1
    fi

    if tar -czf "$OUT_FILE" "$@" 2>/dev/null; then
        echo "=========================================="
        echo " Successfully backed up [$WG_IF] to: $OUT_FILE"
        echo " Compressed files list ($# files):"
        for item in "$@"; do
            echo "  - $item"
        done
        echo "=========================================="
        log_audit "BACKUP" "to '$OUT_FILE' ($# files)"
        return 0
    else
        echo "Error: Failed to create backup archive."
        return 1
    fi
}

restore_all_configs() {
    IN_FILE="${1:-}"
    if [ -z "$IN_FILE" ] || [ ! -f "$IN_FILE" ]; then
        echo "Error: Backup file '$IN_FILE' not found."
        return 1
    fi

    # Verify tar.gz integrity
    if ! tar -tzf "$IN_FILE" >/dev/null 2>&1; then
        echo "Error: File '$IN_FILE' is not a valid tar.gz archive."
        return 1
    fi

    # Automatically create pre-restore snapshot before overwriting
    AUTO_BAK="wireguard_pre_restore_$(date +%Y%m%d_%H%M%S 2>/dev/null || date +%s).tar.gz"
    backup_all_configs "$AUTO_BAK" >/dev/null 2>&1 || true

    echo "Restoring configuration from $IN_FILE..."
    if tar -xzf "$IN_FILE" 2>/dev/null; then
        echo "Successfully restored configuration files!"
        log_audit "RESTORE" "from '$IN_FILE'"
        # Automatically sync into runtime if interface is active
        sync_wg_hub
        return 0
    else
        echo "Error: Extraction and restore failed."
        return 1
    fi
}

show_audit_logs() {
    if [ ! -f "$LOG_FILE" ] || [ ! -s "$LOG_FILE" ]; then
        echo "No activity recorded yet (Audit Log is empty)."
        return 0
    fi

    printf "=== OPERATION AUDIT LOGS (%s) ===\n" "$LOG_FILE"
    tail -n 50 "$LOG_FILE"
}

# --- 9. Interactive Management Menu ---
interactive_menu() {
    if command -v whiptail >/dev/null 2>&1 || command -v dialog >/dev/null 2>&1; then
        DIALOG="whiptail"
        command -v whiptail >/dev/null 2>&1 || DIALOG="dialog"
        while true; do
            CHOICE=$($DIALOG --menu "WireGuard VPN Server Manager [Interface: $WG_IF]" 22 70 11 \
                "1" "Add new client" \
                "2" "Delete clients (Multi-selection)" \
                "3" "Show QR Code / Configuration" \
                "4" "List existing clients" \
                "5" "View Connected Clients (Online / Traffic)" \
                "6" "Sync / Reload configuration (Reload syncconf)" \
                "7" "Switch Interface / Hub (Current: $WG_IF)" \
                "8" "Update Server IP/Endpoint for Clients" \
                "9" "Backup configuration (Export .tar.gz)" \
                "10" "Restore configuration (Import Backup)" \
                "11" "View Audit Logs" \
                "12" "Exit" 3>&1 1>&2 2>&3)
            [ $? -ne 0 ] && break
            case $CHOICE in
                1)
                    CLIENT_NAME=$($DIALOG --inputbox "Enter client name (leave blank for auto number):" 10 50 3>&1 1>&2 2>&3)
                    [ $? -ne 0 ] && continue

                    EXPIRY_DAYS=$($DIALOG --inputbox "Validity period in days (0 = perpetual):" 10 50 "0" 3>&1 1>&2 2>&3)
                    [ $? -ne 0 ] && continue

                    SPLIT_MODE=$($DIALOG --menu "Choose AllowedIPs mode:" 12 55 2 \
                        "full" "Full Internet Tunnel (0.0.0.0/0, ::/0)" \
                        "internal" "Internal Network Only (${CLIENT_INTERNAL_ALLOWED_IPS:-10.48.88.0/24})" 3>&1 1>&2 2>&3)
                    [ $? -ne 0 ] && continue

                    if [ "$SPLIT_MODE" = "internal" ]; then
                        CLIENT_ALLOWEDIPS=$(get_internal_allowed_ips 2>/dev/null)
                        [ -z "$CLIENT_ALLOWEDIPS" ] && CLIENT_ALLOWEDIPS="10.48.88.0/24"
                    else
                        CLIENT_ALLOWEDIPS="0.0.0.0/0, ::/0"
                    fi
                    export CLIENT_ALLOWEDIPS

                    SEQNO=$(get_seq_no)
                    [ -z "$CLIENT_NAME" ] && CLIENT_NAME="$SEQNO"
                    validate_client_name "$CLIENT_NAME" || {
                        $DIALOG --msgbox -- "Invalid name '$CLIENT_NAME' (use only a-z, A-Z, 0-9, _, -)." 10 50
                        continue
                    }
                    if [ -f "${CLIENT_PREFIX}${CLIENT_NAME}.conf" ]; then
                        $DIALOG --msgbox -- "Client '$CLIENT_NAME' already exists on [$WG_IF]." 10 50
                        continue
                    fi

                    create_new_client "$SEQNO" "$CLIENT_NAME"

                    if [ "${EXPIRY_DAYS:-0}" -gt 0 ] 2>/dev/null; then
                        EXPIRY_DATE=$(get_expiry_timestamp "$EXPIRY_DAYS")
                        echo "$EXPIRY_DATE" > "${CLIENT_PREFIX}${CLIENT_NAME}.expiry"
                    fi

                    $DIALOG --msgbox -- "Client $CLIENT_NAME [$WG_IF] created successfully." 10 50
                    ;;
                2)
                    set --
                    for f in "${CLIENT_PREFIX}"*.conf; do
                        [ -f "$f" ] || continue
                        cname=$(echo "$f" | sed -e "s/^${CLIENT_PREFIX}//" -e 's/\.conf$//')
                        [ -n "$cname" ] && set -- "$@" "$cname" "$cname" "OFF"
                    done

                    if [ $# -eq 0 ]; then
                        $DIALOG --msgbox -- "No clients found on interface [$WG_IF]." 10 50
                        continue
                    fi

                    SELECTED_CLIENTS=$($DIALOG --checklist "Select clients to delete (Space: select, Enter: confirm):" 18 60 10 -- "$@" 3>&1 1>&2 2>&3)
                    
                    if [ $? -eq 0 ] && [ -n "$SELECTED_CLIENTS" ]; then
                        DELETED_NAMES=""
                        for c in $(echo "$SELECTED_CLIENTS" | tr -d '"'); do
                            delete_client "$c"
                            DELETED_NAMES="$DELETED_NAMES $c"
                        done
                        $DIALOG --msgbox -- "Successfully deleted clients on [$WG_IF]:\n$DELETED_NAMES" 12 55
                    fi
                    ;;
                3)
                    set --
                    for f in "${CLIENT_PREFIX}"*.conf; do
                        [ -f "$f" ] || continue
                        cname=$(echo "$f" | sed -e "s/^${CLIENT_PREFIX}//" -e 's/\.conf$//')
                        [ -n "$cname" ] && set -- "$@" "$cname" "$cname"
                    done
                    [ $# -eq 0 ] && { $DIALOG --msgbox -- "No clients found on [$WG_IF]." 10 50; continue; }

                    CLIENT_NAME=$($DIALOG --menu "Select client to view QR / Configuration [$WG_IF]:" 16 50 8 -- "$@" 3>&1 1>&2 2>&3)
                    if [ $? -eq 0 ] && [ -n "$CLIENT_NAME" ]; then
                        clear
                        print_client_qrcode "$CLIENT_NAME"
                        read -r -p "Press Enter to continue..." _
                    fi
                    ;;
                4)
                    CLIENT_LIST=""
                    for f in "${CLIENT_PREFIX}"*.conf; do
                        [ -f "$f" ] || continue
                        cname=$(echo "$f" | sed -e "s/^${CLIENT_PREFIX}//" -e 's/\.conf$//')
                        [ -n "$cname" ] && CLIENT_LIST="$CLIENT_LIST\n - $cname"
                    done
                    [ -z "$CLIENT_LIST" ] && CLIENT_LIST=" (Empty)"
                    $DIALOG --msgbox -- "Client List [$WG_IF]:$CLIENT_LIST" 16 55
                    ;;
                5)
                    $DIALOG --yesno "Would you like to run an active Ping Health Check to all clients?" 10 60
                    if [ $? -eq 0 ]; then
                        STATUS_INFO=$(show_wg_status 1 2>&1)
                    else
                        STATUS_INFO=$(show_wg_status 0 2>&1)
                    fi
                    $DIALOG --title "Connection Status [$WG_IF]" --msgbox -- "$STATUS_INFO" 22 75
                    ;;
                6)
                    sync_wg_hub
                    $DIALOG --msgbox -- "Synchronized $HUB_CONF into interface $WG_IF (syncconf)." 10 55
                    ;;
                7)
                    NEW_IF=$($DIALOG --inputbox "Enter Interface / Hub name to switch (e.g., wg0, wg1, wg2):" 10 55 "$WG_IF" 3>&1 1>&2 2>&3)
                    if [ $? -eq 0 ] && [ -n "$NEW_IF" ]; then
                        WG_IF="$NEW_IF"
                        write_initial_configuration
                        [ -f "$HUB_CONF" ] || create_hub_conf
                        $DIALOG --msgbox -- "Switched to interface [$WG_IF]." 10 50
                    fi
                    ;;
                8)
                    NEW_EP=$($DIALOG --inputbox "Enter new Public IP or DDNS Domain for Endpoint:" 10 60 "$EXT_NET_IP" 3>&1 1>&2 2>&3)
                    if [ $? -eq 0 ] && [ -n "$NEW_EP" ]; then
                        NEW_P=$($DIALOG --inputbox "Enter Listen UDP Port:" 10 50 "$EXT_NET_PORT" 3>&1 1>&2 2>&3)
                        [ $? -eq 0 ] && [ -n "$NEW_P" ] || NEW_P="$EXT_NET_PORT"
                        EP_RES=$(update_server_endpoint "$NEW_EP" "$NEW_P" 2>&1)
                        $DIALOG --msgbox -- "$EP_RES" 16 65
                    fi
                    ;;
                9)
                    DEFAULT_BAK="wireguard_${WG_IF}_backup_$(date +%Y%m%d_%H%M%S 2>/dev/null || date +%s).tar.gz"
                    BAK_DEST=$($DIALOG --inputbox "Backup archive filename (.tar.gz):" 10 55 "$DEFAULT_BAK" 3>&1 1>&2 2>&3)
                    if [ $? -eq 0 ] && [ -n "$BAK_DEST" ]; then
                        BAK_RES=$(backup_all_configs "$BAK_DEST" 2>&1)
                        $DIALOG --msgbox -- "$BAK_RES" 16 60
                    fi
                    ;;
                10)
                    REST_SRC=$($DIALOG --inputbox "Enter path to backup archive (.tar.gz) to restore:" 10 60 "wireguard_backup.tar.gz" 3>&1 1>&2 2>&3)
                    if [ $? -eq 0 ] && [ -n "$REST_SRC" ]; then
                        if [ ! -f "$REST_SRC" ]; then
                            $DIALOG --msgbox -- "File not found: $REST_SRC" 10 50
                        else
                            REST_RES=$(restore_all_configs "$REST_SRC" 2>&1)
                            $DIALOG --msgbox -- "$REST_RES" 14 60
                        fi
                    fi
                    ;;
                11)
                    LOG_CONTENT=$(show_audit_logs 2>&1)
                    $DIALOG --title "Operation Audit Logs" --msgbox -- "$LOG_CONTENT" 20 72
                    ;;
                12|*) break ;;
            esac
        done
        return 0
    fi

    # Pure Text-based Fallback Menu
    while true; do
        echo ""
        echo "=========================================="
        printf "     WIREGUARD VPN MANAGER [%s]\n" "$WG_IF"
        echo "=========================================="
        echo "1. Add new client"
        echo "2. Delete clients (Multi-selection)"
        echo "3. Show QR Code / Configuration"
        echo "4. List existing clients"
        echo "5. View Connected Clients (Online / Traffic)"
        echo "6. Ping Health Check Clients"
        echo "7. Sync / Reload configuration (Reload syncconf)"
        echo "8. Switch Interface / Hub (Current: $WG_IF)"
        echo "9. Update Server IP/Endpoint for all Clients"
        echo "10. Backup configuration (Export .tar.gz)"
        echo "11. Restore configuration (Import Backup)"
        echo "12. View Audit Logs"
        echo "13. Exit"
        printf "Please select [1-13]: "
        read -r CHOICE
        case "$CHOICE" in
            1)
                printf "Enter client name (leave blank for auto number): "
                read -r CLIENT_NAME
                printf "Validity period in days (0 = perpetual): "
                read -r EXPIRY_DAYS
                printf "AllowedIPs mode (1: Full Internet | 2: Internal network only) [1]: "
                read -r SPLIT_CHOICE
                
                [ "$SPLIT_CHOICE" = "2" ] && CLIENT_ALLOWEDIPS=$(get_internal_allowed_ips) || CLIENT_ALLOWEDIPS="0.0.0.0/0, ::/0"
                export CLIENT_ALLOWEDIPS

                SEQNO=$(get_seq_no)
                [ -z "$CLIENT_NAME" ] && CLIENT_NAME="$SEQNO"
                validate_client_name "$CLIENT_NAME" || {
                    echo "Invalid name (use only a-z, A-Z, 0-9, _, -)."
                    continue
                }
                if [ -f "${CLIENT_PREFIX}${CLIENT_NAME}.conf" ]; then
                    echo "Client '$CLIENT_NAME' already exists on [$WG_IF]."
                    continue
                fi
                create_new_client "$SEQNO" "$CLIENT_NAME"

                if [ "${EXPIRY_DAYS:-0}" -gt 0 ] 2>/dev/null; then
                    EXPIRY_DATE=$(get_expiry_timestamp "$EXPIRY_DAYS")
                    echo "$EXPIRY_DATE" > "${CLIENT_PREFIX}${CLIENT_NAME}.expiry"
                fi
                ;;
            2)
                CLIENTS=$(ls "${CLIENT_PREFIX}"*.conf 2>/dev/null | sed "s/^${CLIENT_PREFIX}//; s/\.conf$//")
                [ -z "$CLIENTS" ] && { echo "No clients found on [$WG_IF]."; continue; }
                echo "Available clients: $CLIENTS"
                printf "Enter names of clients to delete (space-separated): "
                read -r DEL_NAMES
                for dc in $DEL_NAMES; do
                    [ -z "$dc" ] && continue
                    printf "Are you sure you want to delete client '%s' from [%s]? [y/N]: " "$dc" "$WG_IF"
                    read -r confirm_del
                    case "$confirm_del" in
                        y|Y|yes|YES) delete_client "$dc" ;;
                        *) echo "Skipped '$dc'." ;;
                    esac
                done
                ;;
            3)
                CLIENTS=$(ls "${CLIENT_PREFIX}"*.conf 2>/dev/null | sed "s/^${CLIENT_PREFIX}//; s/\.conf$//")
                [ -z "$CLIENTS" ] && { echo "No clients found on [$WG_IF]."; continue; }
                printf "Enter client name to view: "
                read -r QR_NAME
                [ -f "${CLIENT_PREFIX}${QR_NAME}.conf" ] && print_client_qrcode "$QR_NAME" || echo "Not found."
                ;;
            4)
                ls "${CLIENT_PREFIX}"*.conf 2>/dev/null | sed "s/^${CLIENT_PREFIX}/ - /; s/\.conf$//" || echo "(Empty)"
                ;;
            5)
                echo ""
                show_wg_status 0
                echo ""
                read -r -p "Press Enter to continue..." _
                ;;
            6)
                echo ""
                show_wg_status 1
                echo ""
                read -r -p "Press Enter to continue..." _
                ;;
            7)
                sync_wg_hub
                echo "Synchronized full configuration into interface $WG_IF."
                ;;
            8)
                printf "Enter interface name to switch (e.g., wg0, wg1, wg2) [%s]: " "$WG_IF"
                read -r NEW_IF
                if [ -n "$NEW_IF" ]; then
                    WG_IF="$NEW_IF"
                    write_initial_configuration
                    [ -f "$HUB_CONF" ] || create_hub_conf
                    echo "Switched to interface [$WG_IF]."
                fi
                ;;
            9)
                printf "Enter new Public IP or DDNS Domain: "
                read -r NEW_EP
                if [ -n "$NEW_EP" ]; then
                    printf "Enter UDP Port [%s]: " "$EXT_NET_PORT"
                    read -r NEW_P
                    [ -z "$NEW_P" ] && NEW_P="$EXT_NET_PORT"
                    update_server_endpoint "$NEW_EP" "$NEW_P"
                fi
                ;;
            10)
                DEFAULT_BAK="wireguard_${WG_IF}_backup_$(date +%Y%m%d_%H%M%S 2>/dev/null || date +%s).tar.gz"
                printf "Enter backup file name [%s]: " "$DEFAULT_BAK"
                read -r BAK_IN
                [ -z "$BAK_IN" ] && BAK_IN="$DEFAULT_BAK"
                backup_all_configs "$BAK_IN"
                ;;
            11)
                printf "Enter path to backup file (.tar.gz): "
                read -r REST_IN
                [ -n "$REST_IN" ] && restore_all_configs "$REST_IN"
                ;;
            12)
                echo ""
                show_audit_logs
                echo ""
                read -r -p "Press Enter to continue..." _
                ;;
            13) break ;;
        esac
    done
}

print_usage() {
    echo "Usage: $0 [options] [client_name]"
    echo ""
    echo "Multi-Interface (Multi-Hub) Options:"
    echo "  --interface, -if <wgX>      Specify WireGuard interface (Default: wg0)"
    echo ""
    echo "Commands & Operations:"
    echo "  [client_name]               Create a new client on the specified interface"
    echo "  -i, --init                  Initialize interface config file (deploy-<if>.conf)"
    echo "  -m, --menu                  Open interactive management menu"
    echo "  -s, --status                Quick view of client connections and traffic"
    echo "  -p, --ping                  Check status with active Ping Health Check"
    echo "  -l, --log                   View operation audit logs"
    echo "  -r, --remove <name>         Remove a client from the interface"
    echo "  --update-endpoint <ip/ddns> Batch update server IP/Domain endpoint for all clients"
    echo "  --reload                    Sync configuration into kernel interface (wg syncconf)"
    echo "  --backup [file.tar.gz]      Backup server keys, configs, and all clients"
    echo "  --restore <file.tar.gz>     Restore server keys, configs, and clients from backup"
    echo "  --clear                     Wipe all configurations and clients of active interface"
    echo "  --install-wg                Automatically install WireGuard and tools"
    echo ""
    echo "Examples:"
    echo "  $0 --update-endpoint 103.12.34.56   # Update server IP for all clients on wg0"
    echo "  $0 -if wg1 --update-endpoint vpn.mydomain.com"
    exit 1
}

# --- 10. Main Entry Point ---
main() {
    umask 077

    # Parse --interface / -if flags first
    ARGS=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --interface|-if)
                if [ -n "${2:-}" ]; then
                    WG_IF="$2"
                    shift 2
                else
                    echo "Error: Interface name required (e.g., --interface wg1)"
                    exit 1
                fi
                ;;
            *)
                ARGS="$ARGS \"$1\""
                shift
                ;;
        esac
    done

    # Initialize file variables based on WG_IF
    init_if_vars

    eval "set -- $ARGS"

    if [ "${1:-}" = "--install-wg" ]; then
        install_wireguard
        exit 0
    fi

    if [ "$(id -u)" -ne 0 ]; then
        echo "Root (or sudo) permissions required to run WireGuard."
        exit 1
    fi

    check_expired_clients

    case "${1:-}" in
        -h|--help|-c|--clear|--install-wg|--restore|--backup|--log|-l|--status|-s|--ping|-p|--update-endpoint)
            ;;
        *)
            write_initial_configuration
            ;;
    esac

    case "${1:-}" in
        -h|--help) print_usage ;;
        -i|--init)
            echo "Successfully initialized configuration file [$WG_IF]: $CONF_FILE"
            log_audit "INIT" "created config $CONF_FILE"
            exit 0
            ;;
        -s|--status)
            show_wg_status 0
            exit 0
            ;;
        -p|--ping)
            show_wg_status 1
            exit 0
            ;;
        -l|--log)
            show_audit_logs
            exit 0
            ;;
        --update-endpoint)
            [ -z "${2:-}" ] && { echo "New IP/Domain required: $0 --update-endpoint <new_endpoint> [port]"; exit 1; }
            update_server_endpoint "$2" "${3:-}"
            exit 0
            ;;
        -m|--menu) interactive_menu; exit 0 ;;
        -r|--remove)
            [ -z "${2:-}" ] && { echo "Client name required: $0 [-if <wgX>] -r <name>"; exit 1; }
            delete_client "$2"; exit 0 ;;
        --reload)
            sync_wg_hub
            log_audit "RELOAD" "synced $HUB_CONF to $WG_IF"
            exit 0
            ;;
        --backup)
            backup_all_configs "${2:-}"
            exit 0
            ;;
        --restore)
            [ -z "${2:-}" ] && { echo "Backup file required: $0 [-if <wgX>] --restore <file.tar.gz>"; exit 1; }
            restore_all_configs "$2"
            exit 0
            ;;
        -c|--clear)
            printf "WARNING: Are you sure you want to wipe all server keys, configs, and clients belonging to [%s]? [y/N]: " "$WG_IF"
            read -r ans
            case "$ans" in
                y|Y|yes|YES)
                    rm -f "${HUB_CONF}"* "${HUB_KEY}" "${CLIENT_PREFIX}"* "$CONF_FILE" 2>/dev/null
                    echo "Wiped all WireGuard configurations belonging to [$WG_IF]."
                    log_audit "CLEAR" "wiped all configurations and clients of $WG_IF"
                    ;;
                *)
                    echo "Operation cancelled."
                    ;;
            esac
            exit 0
            ;;
        "")
            interactive_menu
            exit 0
            ;;
        *)
            CONF_NAME="${1:-}"
            ;;
    esac

    # Generate HUB_CONF if missing
    if [ ! -f "$HUB_CONF" ]; then
        create_hub_conf
    fi

    validate_client_name "$CONF_NAME" || {
        echo "Invalid name (use only a-z, A-Z, 0-9, _, -)."
        exit 1
    }

    if [ -f "${CLIENT_PREFIX}${CONF_NAME}.conf" ]; then
        echo "Client '$CONF_NAME' already exists on interface [$WG_IF]."
        exit 1
    fi

    create_new_client "$SEQNO" "$CONF_NAME"
}

main "$@"
