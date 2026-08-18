#!/bin/sh
# ==============================================================================
# deploy-wg.sh - Trình quản lý máy chủ WireGuard VPN chuyên nghiệp (POSIX Compliant)
# Tính năng: Menu Checklist, Xóa Client an toàn, Đồng bộ runtime (wg syncconf),
#            Giám sát trạng thái Online / Dung lượng, Sao lưu cấu hình tự động.
# ==============================================================================

# Interface WireGuard mặc định (có thể đổi qua --interface wgX)
WG_IF="${WG_IF:-wg0}"

# Khởi tạo các tên file theo Interface tương ứng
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

# --- Hàm sao lưu file an toàn ---
backup_file() {
    file="$1"
    if [ -f "$file" ]; then
        cp -p "$file" "${file}.bak" 2>/dev/null || true
    fi
}

# --- Hàm Ghi Nhật Ký Thao Tác (Audit Log) ---
log_audit() {
    action="$1"
    detail="${2:-}"
    user_exec="${SUDO_USER:-$(whoami 2>/dev/null || echo 'unknown')}"
    timestamp="$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || date)"
    printf "[%s] [%s] [%s] %s %s\n" "$timestamp" "$user_exec" "$WG_IF" "$action" "$detail" >> "$LOG_FILE" 2>/dev/null || true
}

# --- 1. Kiểm tra môi trường và cài đặt WireGuard ---
check_if_wg_is_installed() {
    command -v wg >/dev/null 2>&1 || {
        echo 'Không tìm thấy lệnh "wg". WireGuard chưa được cài đặt.'
        echo 'Bạn có thể chạy "./deploy-wg.sh --install-wg" để cài tự động.'
        exit 1
    }
}

install_wireguard() {
    OS="$(uname -s)"
    echo "Đang cài đặt WireGuard cho $OS..."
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
                echo "Không hỗ trợ trình quản lý gói. Hãy cài WireGuard thủ công."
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
                echo "Cần Homebrew để cài. Hãy cài Homebrew trước."
                exit 1
            fi
            ;;
        *)
            echo "Hệ điều hành $OS không được hỗ trợ cài tự động."
            exit 1
            ;;
    esac
    echo "WireGuard đã được cài đặt thành công."
}

# --- 2. Tự động phát hiện mạng và hệ thống ---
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
    
    # Timeout 2s để tránh treo khi không có internet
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

# --- 3. Đọc & Khởi tạo cấu hình tập trung (deploy-wg.conf / deploy-wgX.conf) ---
write_initial_configuration() {
    init_if_vars
    if [ ! -f "$CONF_FILE" ]; then
        echo "Khởi tạo file cấu hình mới cho interface [$WG_IF]: $CONF_FILE..."
        DETECTED_IF=$(detect_ext_net_if)
        [ -z "$DETECTED_IF" ] && DETECTED_IF="eth0"
        DETECTED_IP=$(detect_ext_net_ip "$DETECTED_IF")
        [ -z "$DETECTED_IP" ] && DETECTED_IP="127.0.0.1"

        # Tính toán subnet và port riêng cho từng interface để tránh xung đột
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
#                 CẤU HÌNH MÁY CHỦ WIREGUARD [$WG_IF] ($CONF_FILE)
# ==============================================================================

# ------------------------------------------------------------------------------
# 1. [SERVER] - Thông tin kết nối mạng ngoài (Public / Endpoint)
# ------------------------------------------------------------------------------
WG_INTERFACE="${WG_IF}"
EXT_NET_IF="${DETECTED_IF}"
EXT_NET_IP="${DETECTED_IP}"
EXT_NET_PORT="${RND_PORT}"

# ------------------------------------------------------------------------------
# 2. [NETWORK_IPV4] - Mạng nội bộ WireGuard VPN (IPv4)
# ------------------------------------------------------------------------------
INT_NET_ADDRESS="10.${RNDNET1}.${RNDNET2}."
INT_NET_MASK="/24"
INT_NET_DNS="1.1.1.1"
INT_NET_ALLOWED_IPS="0.0.0.0/0, ::/0"
CLIENT_INTERNAL_ALLOWED_IPS="10.${RNDNET1}.${RNDNET2}.0/24"
INT_NET_MTU="1280"

# ------------------------------------------------------------------------------
# 3. [SYSTEM] - Tường lửa và Chuyển tiếp gói tin
# ------------------------------------------------------------------------------
FW_TYPE="$(detect_fw_type)"
SYSCTL_TYPE="$(detect_sysctl_type)"

# ------------------------------------------------------------------------------
# 4. [STATE] - Bộ đếm Client tự tăng
# ------------------------------------------------------------------------------
SEQNO="10"
EOF
    fi

    # Đọc biến an toàn từ file cấu hình của interface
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
    echo "Đang khởi tạo khóa máy chủ $HUB_KEY cho interface [$WG_IF]..."
    wg genkey > "$HUB_KEY" || {
        echo "Lỗi: Không thể tạo file $HUB_KEY (Kiểm tra quyền ghi thư mục)."
        exit 1
    }
}

# --- 4. Sinh luật tường lửa (Firewall Rules) ---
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

# --- 5. Tính toán IP và Cấu hình Hub ---
create_hub_conf() {
    echo "Đang tạo file cấu hình $HUB_CONF cho [$WG_IF]..."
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

    echo "Đã tạo $HUB_CONF ($EXT_NET_IP:$EXT_NET_PORT trên interface $EXT_NET_IF)."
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

# --- Hàm Đồng bộ Server WireGuard (syncconf / reload) ---
sync_wg_hub() {
    if ! command -v wg >/dev/null 2>&1; then
        echo "Lỗi: Không tìm thấy công cụ wireguard (wg)."
        return 1
    fi
    
    if [ ! -f "$HUB_CONF" ]; then
        echo "Lỗi: Không tìm thấy file $HUB_CONF để đồng bộ."
        return 1
    fi

    # Kiểm tra interface có đang hoạt động hay không (chuẩn POSIX)
    if wg show interfaces 2>/dev/null | grep -E -q "(^|[[:space:]])${WG_IF}([[:space:]]|$)"; then
        if wg syncconf "$WG_IF" "$HUB_CONF" 2>/dev/null; then
            echo "Đã đồng bộ trực tiếp cấu hình $HUB_CONF vào interface $WG_IF (wg syncconf thành công)."
        else
            echo "Cảnh báo: wg syncconf thất bại. Thử tải lại danh sách peer..."
            tmp_peers=$(mktemp 2>/dev/null || echo "/tmp/wg_peers_$$.$(date +%s)")
            awk '/^[[:space:]]*\[Peer\]/ {p=1} p {print}' "$HUB_CONF" > "$tmp_peers" 2>/dev/null
            if [ -s "$tmp_peers" ]; then
                wg syncconf "$WG_IF" "$tmp_peers" 2>/dev/null || echo "Lỗi khi nạp peer vào $WG_IF."
            fi
            rm -f "$tmp_peers"
        fi
    else
        echo "Interface $WG_IF chưa chạy. Bạn có thể bật bằng lệnh: wg-quick up ./$HUB_CONF"
    fi
}

# --- 6. Quản lý Client (Thêm / Xóa / QR Code / Hết hạn) ---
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
            echo "Client $CLIENT_NAME [$WG_IF] đã hết hạn. Đang tự động xóa..."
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
        echo "Client '$CLIENT_NAME' không tồn tại trên interface [$WG_IF]."
        return 1
    fi

    # Lấy public key
    CLIENT_PUBKEY=""
    if [ -f "$CLIENT_KEY" ]; then
        CLIENT_PUBKEY=$(wg pubkey < "$CLIENT_KEY" 2>/dev/null)
    elif [ -f "$CLIENT_CONF" ]; then
        CLIENT_PRIVKEY=$(grep -E '^[[:space:]]*PrivateKey' "$CLIENT_CONF" | awk -F '=' '{gsub(/[ \t]/,"",$2); print $2}')
        [ -n "$CLIENT_PRIVKEY" ] && CLIENT_PUBKEY=$(echo "$CLIENT_PRIVKEY" | wg pubkey 2>/dev/null)
    fi

    # Gỡ peer khỏi interface runtime nếu đang hoạt động
    if [ -n "$CLIENT_PUBKEY" ] && wg show interfaces 2>/dev/null | grep -E -q "(^|[[:space:]])${WG_IF}([[:space:]]|$)"; then
        wg set "$WG_IF" peer "$CLIENT_PUBKEY" remove 2>/dev/null || true
    fi

    # Sao lưu HUB_CONF trước khi xóa
    backup_file "$HUB_CONF"

    # Xóa block [Peer] khỏi HUB_CONF bằng bộ lọc dòng an toàn
    if [ -f "$HUB_CONF" ]; then
        if [ -n "$CLIENT_PUBKEY" ]; then
            # Xóa block [Peer] theo Public Key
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
            # Fallback xóa theo comment "# <SEQNO>: <CLIENT_NAME>"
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

    echo "Đã xóa thành công client '$CLIENT_NAME' khỏi interface [$WG_IF]."
    log_audit "DELETE" "client '$CLIENT_NAME'"
    sync_wg_hub
}

create_new_client_conf_wg_quick() {
    SEQNO="$1"
    CONF_NAME="$2"

    privkey=$(wg genkey) || { echo "Lỗi: Không thể sinh private key"; exit 1; }
    psk=$(wg genpsk) || { echo "Lỗi: Không thể sinh preshared key"; exit 1; }

    echo "$privkey" > "${CLIENT_PREFIX}$CONF_NAME.key"
    echo "$psk" > "${CLIENT_PREFIX}$CONF_NAME.psk"

    hub_pubkey=$(wg pubkey < "$HUB_KEY" 2>/dev/null) || { echo "Lỗi: Không đọc được $HUB_KEY"; exit 1; }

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

    # Sao lưu HUB_CONF
    backup_file "$HUB_CONF"

    cat >> "$HUB_CONF" << EOF

# $SEQNO: $CONF_NAME
[Peer]
PublicKey = $CLIENT_PUBKEY
PresharedKey = $CLIENT_PSK
AllowedIPs = $CLIENT_ALLOWEDIPS_ARG
EOF
    
    # Nạp trực tiếp vào interface runtime
    if wg show interfaces 2>/dev/null | grep -E -q "(^|[[:space:]])${WG_IF}([[:space:]]|$)"; then
        wg set "$WG_IF" peer "$CLIENT_PUBKEY" preshared-key "${CLIENT_PREFIX}$CONF_NAME.psk" allowed-ips "$CLIENT_ALLOWEDIPS_ARG" 2>/dev/null && \
            echo "Đã nạp peer $CONF_NAME vào runtime interface $WG_IF."
    fi
}

print_client_qrcode() {
    cname="$1"
    conf_file="${CLIENT_PREFIX}${cname}.conf"
    qr_txt="${CLIENT_PREFIX}${cname}.qrcode.txt"
    qr_png="${CLIENT_PREFIX}${cname}.png"

    if [ ! -f "$conf_file" ]; then
        echo "Lỗi: Không tìm thấy file cấu hình $conf_file"
        return 1
    fi

    if command -v qrencode >/dev/null 2>&1; then
        # Xuất mã QR dạng ảnh PNG để tiện copy/gửi qua điện thoại
        qrencode -o "$qr_png" < "$conf_file" 2>/dev/null || true
        # Xuất mã QR dạng text ANSI/UTF-8
        qrencode -t ansiutf8 < "$conf_file" > "$qr_txt" 2>/dev/null || qrencode -t utf8 < "$conf_file" > "$qr_txt" 2>/dev/null || true
        
        if [ -s "$qr_txt" ]; then
            cat "$qr_txt"
        else
            qrencode -t ansiutf8 < "$conf_file" 2>/dev/null || true
        fi
        echo ""
        echo "================================================================="
        echo " Mã QR cho client: $cname [$WG_IF]"
        [ -f "$qr_png" ] && echo "  - File ảnh QR Code PNG: $qr_png"
        echo "  - File cấu hình VPN:    $conf_file"
        echo "  - Quét mã QR trực tiếp từ màn hình bằng app WireGuard trên điện thoại."
        echo "================================================================="
    else
        echo "================================================================="
        echo " Cấu hình Client: $conf_file"
        echo " (Cài đặt 'qrencode' để hiển thị mã QR trực tiếp)"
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

# --- Hàm Cập nhật Endpoint Máy chủ cho toàn bộ Client ---
update_server_endpoint() {
    NEW_ENDPOINT="$1"
    NEW_PORT="${2:-$EXT_NET_PORT}"

    if [ -z "$NEW_ENDPOINT" ]; then
        echo "Lỗi: Cần cung cấp địa chỉ IP hoặc Domain mới (ví dụ: $0 --update-endpoint 103.x.x.x)."
        return 1
    fi

    echo "Đang cập nhật Endpoint thành: $NEW_ENDPOINT:$NEW_PORT cho tất cả client trên [$WG_IF]..."

    # 1. Cập nhật file cấu hình deploy-<if>.conf
    if [ -f "$CONF_FILE" ]; then
        awk -v nip="$NEW_ENDPOINT" -v nport="$NEW_PORT" '
            /^[[:space:]]*EXT_NET_IP=/   { print "EXT_NET_IP=\"" nip "\""; next }
            /^[[:space:]]*EXT_NET_PORT=/ { print "EXT_NET_PORT=\"" nport "\""; next }
            { print }
        ' "$CONF_FILE" > "${CONF_FILE}.tmp" && mv "${CONF_FILE}.tmp" "$CONF_FILE"
    fi

    # 2. Cập nhật tất cả các file cấu hình client và tái sinh mã QR / ảnh PNG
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

        # Tái sinh mã QR text & ảnh PNG
        if command -v qrencode >/dev/null 2>&1; then
            qrencode -o "${CLIENT_PREFIX}${cname}.png" < "$f" 2>/dev/null || true
            qrencode -t ansiutf8 < "$f" > "${CLIENT_PREFIX}${cname}.qrcode.txt" 2>/dev/null || true
        fi
        UPDATED_COUNT=$((UPDATED_COUNT + 1))
        echo "  - Đã cập nhật: $f (và tái tạo QR PNG)"
    done

    # 3. Ghi audit log
    log_audit "UPDATE_ENDPOINT" "new endpoint '$NEW_ENDPOINT:$NEW_PORT' ($UPDATED_COUNT clients updated)"

    echo "================================================================="
    echo " Hoàn tất! Đã cập nhật Endpoint cho $UPDATED_COUNT client trên [$WG_IF]."
    echo " File cấu hình máy chủ: $CONF_FILE"
    echo "================================================================="
}

# --- 7. Xem trạng thái kết nối Online / Lưu lượng & Ping Health Check (Độ phức tạp O(N)) ---
show_wg_status() {
    DO_PING="${1:-0}"
    if ! command -v wg >/dev/null 2>&1; then
        echo "Lệnh 'wg' không khả dụng."
        return 1
    fi

    if ! wg show interfaces 2>/dev/null | grep -E -q "(^|[[:space:]])${WG_IF}([[:space:]]|$)"; then
        echo "Interface $WG_IF chưa chạy hoặc chưa được kích hoạt."
        return 1
    fi

    DUMP_FILE=$(mktemp 2>/dev/null || echo "/tmp/wg_dump_$$.$(date +%s)")
    wg show "$WG_IF" dump 2>/dev/null | tail -n +2 > "$DUMP_FILE"

    NOW=$(date +%s)
    printf "=== TRẠNG THÁI KẾT NỐI CLIENTS [%s] ===\n" "$WG_IF"
    printf "Server Port: %s | Endpoint: %s\n" "$EXT_NET_PORT" "$EXT_NET_IP"
    [ "$DO_PING" = "1" ] && printf "Chế độ: Ping Health Check (Kiểm tra phản hồi thực tế)\n"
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
                            st = sprintf("[ONLINE] (%ds trước)", diff)
                            on = 1
                        } else {
                            st = sprintf("[OFFLINE] (%d phút trước)", int(diff/60))
                            on = 0
                        }
                    } else {
                        st = "[ĐÃ NẠP - CHƯA BẮT TAY KẾT NỐI]"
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
                    # Ping 1 gói với timeout 1 giây (-c 1 -W 1 trên Linux, -c 1 -t 1 trên BSD/macOS)
                    if ping -c 1 -W 1 "$client_ip" >/dev/null 2>&1 || ping -c 1 -t 1 "$client_ip" >/dev/null 2>&1; then
                        ping_info="[PING: OK]"
                        PING_SUCCESS_COUNT=$((PING_SUCCESS_COUNT + 1))
                    else
                        ping_info="[PING: KHÔNG PHẢN HỒI]"
                    fi
                fi

                printf "Client: %s (VPN IP: %s)\n" "$cname" "${client_ip:-N/A}"
                if [ -n "$ping_info" ]; then
                    printf "  - Trạng thái: %s | Ping: %s\n" "$st" "$ping_info"
                else
                    printf "  - Trạng thái: %s\n" "$st"
                fi
                printf "  - Endpoint:   %s\n" "$ep"
                printf "  - Dung lượng: Nhận %s | Gửi %s\n\n" "$rx_mb" "$tx_mb"
            else
                printf "Client: %s (VPN IP: %s)\n" "$cname" "${client_ip:-N/A}"
                printf "  - Trạng thái: [CHƯA NẠP TRÊN INTERFACE %s]\n\n" "$WG_IF"
            fi
        else
            printf "Client: %s\n" "$cname"
            printf "  - Trạng thái: [LỖI KHÓA CLIENT]\n\n"
        fi
    done

    rm -f "$DUMP_FILE"
    printf "-------------------------------------------\n"
    if [ "$DO_PING" = "1" ]; then
        printf "Tổng client [%s]: %s | Online: %s | Ping OK: %s\n" "$WG_IF" "$TOTAL_CLIENTS" "$ONLINE_CLIENTS" "$PING_SUCCESS_COUNT"
    else
        printf "Tổng client [%s]: %s | Đang Online: %s\n" "$WG_IF" "$TOTAL_CLIENTS" "$ONLINE_CLIENTS"
    fi
}

# --- 8. Sao lưu và Khôi phục (Backup & Restore) ---
backup_all_configs() {
    OUT_FILE="${1:-}"
    if [ -z "$OUT_FILE" ]; then
        TIMESTAMP=$(date +%Y%m%d_%H%M%S 2>/dev/null || date +%s)
        OUT_FILE="wireguard_${WG_IF}_backup_${TIMESTAMP}.tar.gz"
    fi

    # Gom danh sách các file cần sao lưu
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
        echo "Không có file cấu hình nào thuộc [$WG_IF] để sao lưu."
        return 1
    fi

    if tar -czf "$OUT_FILE" "$@" 2>/dev/null; then
        echo "=========================================="
        echo " Sao lưu [$WG_IF] thành công vào: $OUT_FILE"
        echo " Danh sách file đã nén ($# files):"
        for item in "$@"; do
            echo "  - $item"
        done
        echo "=========================================="
        log_audit "BACKUP" "to '$OUT_FILE' ($# files)"
        return 0
    else
        echo "Lỗi: Tạo file nén sao lưu thất bại."
        return 1
    fi
}

restore_all_configs() {
    IN_FILE="${1:-}"
    if [ -z "$IN_FILE" ] || [ ! -f "$IN_FILE" ]; then
        echo "Lỗi: Không tìm thấy file sao lưu '$IN_FILE'."
        return 1
    fi

    # Kiểm tra tính hợp lệ của file tar.gz
    if ! tar -tzf "$IN_FILE" >/dev/null 2>&1; then
        echo "Lỗi: File '$IN_FILE' không phải định dạng nén tar.gz hợp lệ."
        return 1
    fi

    # Tự động sao lưu trạng thái hiện tại trước khi khôi phục đè
    AUTO_BAK="wireguard_pre_restore_$(date +%Y%m%d_%H%M%S 2>/dev/null || date +%s).tar.gz"
    backup_all_configs "$AUTO_BAK" >/dev/null 2>&1 || true

    echo "Đang khôi phục dữ liệu từ $IN_FILE..."
    if tar -xzf "$IN_FILE" 2>/dev/null; then
        echo "Khôi phục thành công các file cấu hình!"
        log_audit "RESTORE" "from '$IN_FILE'"
        # Tự động đồng bộ lại vào wg0 runtime nếu interface đang chạy
        sync_wg_hub
        return 0
    else
        echo "Lỗi: Quá trình giải nén khôi phục thất bại."
        return 1
    fi
}

show_audit_logs() {
    if [ ! -f "$LOG_FILE" ] || [ ! -s "$LOG_FILE" ]; then
        echo "Chưa có nhật ký hoạt động (Audit Log trống)."
        return 0
    fi

    printf "=== NHẬT KÝ THAO TÁC (%s) ===\n" "$LOG_FILE"
    tail -n 50 "$LOG_FILE"
}

# --- 9. Giao diện Menu tương tác ---
interactive_menu() {
    if command -v whiptail >/dev/null 2>&1 || command -v dialog >/dev/null 2>&1; then
        DIALOG="whiptail"
        command -v whiptail >/dev/null 2>&1 || DIALOG="dialog"
        while true; do
            CHOICE=$($DIALOG --menu "Quản lý WireGuard VPN Server [Interface: $WG_IF]" 22 70 11 \
                "1" "Thêm client mới" \
                "2" "Xóa client (Hỗ trợ chọn nhiều)" \
                "3" "Hiển thị QR code / Cấu hình" \
                "4" "Danh sách client hiện có" \
                "5" "Xem Client đang kết nối (Online / Traffic)" \
                "6" "Đồng bộ / Tải lại cấu hình (Reload syncconf)" \
                "7" "Chuyển đổi Interface / Hub (Hiện tại: $WG_IF)" \
                "8" "Cập nhật IP/Endpoint Server cho Client" \
                "9" "Sao lưu cấu hình (Export .tar.gz)" \
                "10" "Khôi phục cấu hình từ file (Import Backup)" \
                "11" "Xem nhật ký thao tác (Audit Logs)" \
                "12" "Thoát" 3>&1 1>&2 2>&3)
            [ $? -ne 0 ] && break
            case $CHOICE in
                1)
                    CLIENT_NAME=$($DIALOG --inputbox "Nhập tên client (để trống sẽ tự đặt theo số):" 10 50 3>&1 1>&2 2>&3)
                    [ $? -ne 0 ] && continue

                    EXPIRY_DAYS=$($DIALOG --inputbox "Số ngày hiệu lực (0 = vĩnh viễn):" 10 50 "0" 3>&1 1>&2 2>&3)
                    [ $? -ne 0 ] && continue

                    SPLIT_MODE=$($DIALOG --menu "Chọn chế độ AllowedIPs:" 12 55 2 \
                        "full" "Toàn bộ Internet (0.0.0.0/0, ::/0)" \
                        "internal" "Chỉ mạng nội bộ (${CLIENT_INTERNAL_ALLOWED_IPS:-10.48.88.0/24})" 3>&1 1>&2 2>&3)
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
                        $DIALOG --msgbox -- "Tên '$CLIENT_NAME' không hợp lệ (chỉ dùng a-z, A-Z, 0-9, _, -)." 10 50
                        continue
                    }
                    if [ -f "${CLIENT_PREFIX}${CLIENT_NAME}.conf" ]; then
                        $DIALOG --msgbox -- "Client '$CLIENT_NAME' đã tồn tại trên [$WG_IF]." 10 50
                        continue
                    fi

                    create_new_client "$SEQNO" "$CLIENT_NAME"

                    if [ "${EXPIRY_DAYS:-0}" -gt 0 ] 2>/dev/null; then
                        EXPIRY_DATE=$(get_expiry_timestamp "$EXPIRY_DAYS")
                        echo "$EXPIRY_DATE" > "${CLIENT_PREFIX}${CLIENT_NAME}.expiry"
                    fi

                    $DIALOG --msgbox -- "Client $CLIENT_NAME [$WG_IF] đã được tạo thành công." 10 50
                    ;;
                2)
                    set --
                    for f in "${CLIENT_PREFIX}"*.conf; do
                        [ -f "$f" ] || continue
                        cname=$(echo "$f" | sed -e "s/^${CLIENT_PREFIX}//" -e 's/\.conf$//')
                        [ -n "$cname" ] && set -- "$@" "$cname" "$cname" "OFF"
                    done

                    if [ $# -eq 0 ]; then
                        $DIALOG --msgbox -- "Không có client nào trong interface [$WG_IF]." 10 50
                        continue
                    fi

                    SELECTED_CLIENTS=$($DIALOG --checklist "Chọn Client cần xóa (Phím Space: chọn, Enter: đồng ý):" 18 60 10 -- "$@" 3>&1 1>&2 2>&3)
                    
                    if [ $? -eq 0 ] && [ -n "$SELECTED_CLIENTS" ]; then
                        DELETED_NAMES=""
                        for c in $(echo "$SELECTED_CLIENTS" | tr -d '"'); do
                            delete_client "$c"
                            DELETED_NAMES="$DELETED_NAMES $c"
                        done
                        $DIALOG --msgbox -- "Đã xóa thành công các client [$WG_IF]:\n$DELETED_NAMES" 12 55
                    fi
                    ;;
                3)
                    set --
                    for f in "${CLIENT_PREFIX}"*.conf; do
                        [ -f "$f" ] || continue
                        cname=$(echo "$f" | sed -e "s/^${CLIENT_PREFIX}//" -e 's/\.conf$//')
                        [ -n "$cname" ] && set -- "$@" "$cname" "$cname"
                    done
                    [ $# -eq 0 ] && { $DIALOG --msgbox -- "Không có client nào trong [$WG_IF]." 10 50; continue; }

                    CLIENT_NAME=$($DIALOG --menu "Chọn client xem QR / Thông tin [$WG_IF]:" 16 50 8 -- "$@" 3>&1 1>&2 2>&3)
                    if [ $? -eq 0 ] && [ -n "$CLIENT_NAME" ]; then
                        clear
                        print_client_qrcode "$CLIENT_NAME"
                        read -r -p "Nhấn Enter để tiếp tục..." _
                    fi
                    ;;
                4)
                    CLIENT_LIST=""
                    for f in "${CLIENT_PREFIX}"*.conf; do
                        [ -f "$f" ] || continue
                        cname=$(echo "$f" | sed -e "s/^${CLIENT_PREFIX}//" -e 's/\.conf$//')
                        [ -n "$cname" ] && CLIENT_LIST="$CLIENT_LIST\n - $cname"
                    done
                    [ -z "$CLIENT_LIST" ] && CLIENT_LIST=" (Trống)"
                    $DIALOG --msgbox -- "Danh sách Client [$WG_IF]:$CLIENT_LIST" 16 55
                    ;;
                5)
                    $DIALOG --yesno "Bạn có muốn gửi gói tin Ping thử (Health Check) tới từng Client không?" 10 60
                    if [ $? -eq 0 ]; then
                        STATUS_INFO=$(show_wg_status 1 2>&1)
                    else
                        STATUS_INFO=$(show_wg_status 0 2>&1)
                    fi
                    $DIALOG --title "Trạng Thái Kết Nối [$WG_IF]" --msgbox -- "$STATUS_INFO" 22 75
                    ;;
                6)
                    sync_wg_hub
                    $DIALOG --msgbox -- "Đã đồng bộ lại cấu hình $HUB_CONF vào interface $WG_IF (syncconf)." 10 55
                    ;;
                7)
                    NEW_IF=$($DIALOG --inputbox "Nhập tên Interface / Hub cần chuyển (ví dụ: wg0, wg1, wg2):" 10 55 "$WG_IF" 3>&1 1>&2 2>&3)
                    if [ $? -eq 0 ] && [ -n "$NEW_IF" ]; then
                        WG_IF="$NEW_IF"
                        write_initial_configuration
                        [ -f "$HUB_CONF" ] || create_hub_conf
                        $DIALOG --msgbox -- "Đã chuyển sang quản lý interface [$WG_IF]." 10 50
                    fi
                    ;;
                8)
                    NEW_EP=$($DIALOG --inputbox "Nhập IP Public hoặc Domain DDNS mới cho Endpoint:" 10 60 "$EXT_NET_IP" 3>&1 1>&2 2>&3)
                    if [ $? -eq 0 ] && [ -n "$NEW_EP" ]; then
                        NEW_P=$($DIALOG --inputbox "Nhập Listen Port (Cổng UDP):" 10 50 "$EXT_NET_PORT" 3>&1 1>&2 2>&3)
                        [ $? -eq 0 ] && [ -n "$NEW_P" ] || NEW_P="$EXT_NET_PORT"
                        EP_RES=$(update_server_endpoint "$NEW_EP" "$NEW_P" 2>&1)
                        $DIALOG --msgbox -- "$EP_RES" 16 65
                    fi
                    ;;
                9)
                    DEFAULT_BAK="wireguard_${WG_IF}_backup_$(date +%Y%m%d_%H%M%S 2>/dev/null || date +%s).tar.gz"
                    BAK_DEST=$($DIALOG --inputbox "Tên file sao lưu (.tar.gz):" 10 55 "$DEFAULT_BAK" 3>&1 1>&2 2>&3)
                    if [ $? -eq 0 ] && [ -n "$BAK_DEST" ]; then
                        BAK_RES=$(backup_all_configs "$BAK_DEST" 2>&1)
                        $DIALOG --msgbox -- "$BAK_RES" 16 60
                    fi
                    ;;
                10)
                    REST_SRC=$($DIALOG --inputbox "Nhập đường dẫn file sao lưu (.tar.gz) cần khôi phục:" 10 60 "wireguard_backup.tar.gz" 3>&1 1>&2 2>&3)
                    if [ $? -eq 0 ] && [ -n "$REST_SRC" ]; then
                        if [ ! -f "$REST_SRC" ]; then
                            $DIALOG --msgbox -- "Không tìm thấy file: $REST_SRC" 10 50
                        else
                            REST_RES=$(restore_all_configs "$REST_SRC" 2>&1)
                            $DIALOG --msgbox -- "$REST_RES" 14 60
                        fi
                    fi
                    ;;
                11)
                    LOG_CONTENT=$(show_audit_logs 2>&1)
                    $DIALOG --title "Nhật Ký Thao Tác (Audit Logs)" --msgbox -- "$LOG_CONTENT" 20 72
                    ;;
                12|*) break ;;
            esac
        done
        return 0
    fi

    # Fallback Menu Text thuần
    while true; do
        echo ""
        echo "=========================================="
        printf "     QUẢN LÝ WIREGUARD VPN [%s]\n" "$WG_IF"
        echo "=========================================="
        echo "1. Thêm client mới"
        echo "2. Xóa client (Hỗ trợ chọn nhiều)"
        echo "3. Hiển thị QR code / Cấu hình"
        echo "4. Danh sách client hiện có"
        echo "5. Xem Client đang kết nối (Online / Traffic)"
        echo "6. Ping Health Check Client thực tế"
        echo "7. Đồng bộ / Tải lại cấu hình (Reload syncconf)"
        echo "8. Chuyển đổi Interface / Hub (Hiện tại: $WG_IF)"
        echo "9. Cập nhật IP/Endpoint Server cho toàn bộ Client"
        echo "10. Sao lưu cấu hình (Export .tar.gz)"
        echo "11. Khôi phục cấu hình (Import Backup)"
        echo "12. Xem nhật ký thao tác (Audit Logs)"
        echo "13. Thoát"
        printf "Vui lòng chọn [1-13]: "
        read -r CHOICE
        case "$CHOICE" in
            1)
                printf "Nhập tên client (để trống sẽ tự đặt theo số): "
                read -r CLIENT_NAME
                printf "Số ngày hiệu lực (0 = vĩnh viễn): "
                read -r EXPIRY_DAYS
                printf "Chế độ AllowedIPs (1: Toàn bộ Internet | 2: Chỉ mạng nội bộ) [1]: "
                read -r SPLIT_CHOICE
                
                [ "$SPLIT_CHOICE" = "2" ] && CLIENT_ALLOWEDIPS=$(get_internal_allowed_ips) || CLIENT_ALLOWEDIPS="0.0.0.0/0, ::/0"
                export CLIENT_ALLOWEDIPS

                SEQNO=$(get_seq_no)
                [ -z "$CLIENT_NAME" ] && CLIENT_NAME="$SEQNO"
                validate_client_name "$CLIENT_NAME" || {
                    echo "Tên không hợp lệ (chỉ dùng a-z, A-Z, 0-9, _, -)."
                    continue
                }
                if [ -f "${CLIENT_PREFIX}${CLIENT_NAME}.conf" ]; then
                    echo "Client '$CLIENT_NAME' đã tồn tại trên [$WG_IF]."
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
                [ -z "$CLIENTS" ] && { echo "Không có client nào trong [$WG_IF]."; continue; }
                echo "Các client: $CLIENTS"
                printf "Nhập tên các client cần xóa (cách nhau bởi dấu cách): "
                read -r DEL_NAMES
                for dc in $DEL_NAMES; do
                    [ -z "$dc" ] && continue
                    printf "Bạn có chắc chắn muốn xóa client '%s' khỏi [%s]? [y/N]: " "$dc" "$WG_IF"
                    read -r confirm_del
                    case "$confirm_del" in
                        y|Y|yes|YES) delete_client "$dc" ;;
                        *) echo "Bỏ qua '$dc'." ;;
                    esac
                done
                ;;
            3)
                CLIENTS=$(ls "${CLIENT_PREFIX}"*.conf 2>/dev/null | sed "s/^${CLIENT_PREFIX}//; s/\.conf$//")
                [ -z "$CLIENTS" ] && { echo "Không có client nào trong [$WG_IF]."; continue; }
                printf "Nhập tên client muốn xem: "
                read -r QR_NAME
                [ -f "${CLIENT_PREFIX}${QR_NAME}.conf" ] && print_client_qrcode "$QR_NAME" || echo "Không tìm thấy."
                ;;
            4)
                ls "${CLIENT_PREFIX}"*.conf 2>/dev/null | sed "s/^${CLIENT_PREFIX}/ - /; s/\.conf$//" || echo "(Trống)"
                ;;
            5)
                echo ""
                show_wg_status 0
                echo ""
                read -r -p "Nhấn Enter để tiếp tục..." _
                ;;
            6)
                echo ""
                show_wg_status 1
                echo ""
                read -r -p "Nhấn Enter để tiếp tục..." _
                ;;
            7)
                sync_wg_hub
                echo "Đã đồng bộ lại toàn bộ cấu hình vào interface $WG_IF."
                ;;
            8)
                printf "Nhập tên interface muốn chuyển đến (ví dụ: wg0, wg1, wg2) [%s]: " "$WG_IF"
                read -r NEW_IF
                if [ -n "$NEW_IF" ]; then
                    WG_IF="$NEW_IF"
                    write_initial_configuration
                    [ -f "$HUB_CONF" ] || create_hub_conf
                    echo "Đã chuyển sang quản lý interface [$WG_IF]."
                fi
                ;;
            9)
                printf "Nhập IP Public hoặc DDNS Domain mới: "
                read -r NEW_EP
                if [ -n "$NEW_EP" ]; then
                    printf "Nhập Cổng UDP [%s]: " "$EXT_NET_PORT"
                    read -r NEW_P
                    [ -z "$NEW_P" ] && NEW_P="$EXT_NET_PORT"
                    update_server_endpoint "$NEW_EP" "$NEW_P"
                fi
                ;;
            10)
                DEFAULT_BAK="wireguard_${WG_IF}_backup_$(date +%Y%m%d_%H%M%S 2>/dev/null || date +%s).tar.gz"
                printf "Nhập tên file sao lưu [%s]: " "$DEFAULT_BAK"
                read -r BAK_IN
                [ -z "$BAK_IN" ] && BAK_IN="$DEFAULT_BAK"
                backup_all_configs "$BAK_IN"
                ;;
            11)
                printf "Nhập đường dẫn file sao lưu (.tar.gz): "
                read -r REST_IN
                [ -n "$REST_IN" ] && restore_all_configs "$REST_IN"
                ;;
            12)
                echo ""
                show_audit_logs
                echo ""
                read -r -p "Nhấn Enter để tiếp tục..." _
                ;;
            13) break ;;
        esac
    done
}

print_usage() {
    echo "Cách dùng: $0 [options] [client_name]"
    echo ""
    echo "Tùy chọn đa Interface (Multi-Hub):"
    echo "  --interface, -if <wgX>      Chỉ định interface WireGuard (Mặc định: wg0)"
    echo ""
    echo "Các lệnh thao tác:"
    echo "  [client_name]               Tạo client mới trên interface chỉ định"
    echo "  -i, --init                  Khởi tạo file cấu hình cho interface (deploy-<if>.conf)"
    echo "  -m, --menu                  Mở menu quản lý tương tác (Hỗ trợ chuyển đổi interface)"
    echo "  -s, --status                Xem nhanh trạng thái kết nối các client trên interface"
    echo "  -p, --ping                  Kiểm tra trạng thái kèm Ping Health Check client"
    echo "  -l, --log                   Xem nhật ký thao tác (Audit Logs)"
    echo "  -r, --remove <tên>          Xóa client khỏi interface"
    echo "  --update-endpoint <ip/ddns> Cập nhật IP/Domain Endpoint mới cho tất cả client"
    echo "  --reload                    Đồng bộ cấu hình vào kernel interface (wg syncconf)"
    echo "  --backup [file.tar.gz]      Sao lưu server key, conf và toàn bộ client của interface"
    echo "  --restore <file.tar.gz>     Khôi phục cấu hình và client từ bản sao lưu"
    echo "  --clear                     Xóa toàn bộ cấu hình và client của interface hiện tại"
    echo "  --install-wg                Cài đặt WireGuard tự động"
    echo ""
    echo "Ví dụ:"
    echo "  $0 --update-endpoint 103.12.34.56   # Cập nhật IP mới cho tất cả client trên wg0"
    echo "  $0 -if wg1 --update-endpoint vpn.mydomain.com"
    exit 1
}

# --- 10. Hàm Main ---
main() {
    umask 077

    # Xử lý cờ --interface / -if trước tiên nếu có
    ARGS=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --interface|-if)
                if [ -n "${2:-}" ]; then
                    WG_IF="$2"
                    shift 2
                else
                    echo "Lỗi: Cần truyền tên interface (ví dụ: --interface wg1)"
                    exit 1
                fi
                ;;
            *)
                ARGS="$ARGS \"$1\""
                shift
                ;;
        esac
    done

    # Khởi tạo các biến file theo WG_IF
    init_if_vars

    eval "set -- $ARGS"

    if [ "${1:-}" = "--install-wg" ]; then
        install_wireguard
        exit 0
    fi

    if [ "$(id -u)" -ne 0 ]; then
        echo "Cần quyền root (hoặc sudo) để chạy WireGuard."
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
            echo "Khởi tạo thành công file cấu hình [$WG_IF]: $CONF_FILE"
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
            [ -z "${2:-}" ] && { echo "Cần truyền IP/Domain mới: $0 --update-endpoint <new_endpoint> [port]"; exit 1; }
            update_server_endpoint "$2" "${3:-}"
            exit 0
            ;;
        -m|--menu) interactive_menu; exit 0 ;;
        -r|--remove)
            [ -z "${2:-}" ] && { echo "Cần tên client: $0 [-if <wgX>] -r <tên>"; exit 1; }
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
            [ -z "${2:-}" ] && { echo "Cần chỉ định file sao lưu: $0 [-if <wgX>] --restore <file.tar.gz>"; exit 1; }
            restore_all_configs "$2"
            exit 0
            ;;
        -c|--clear)
            printf "CẢNH BÁO: Bạn có chắc chắn muốn xóa toàn bộ server key, file conf và clients thuộc [%s]? [y/N]: " "$WG_IF"
            read -r ans
            case "$ans" in
                y|Y|yes|YES)
                    rm -f "${HUB_CONF}"* "${HUB_KEY}" "${CLIENT_PREFIX}"* "$CONF_FILE" 2>/dev/null
                    echo "Đã xóa toàn bộ cấu hình WireGuard thuộc [$WG_IF]."
                    log_audit "CLEAR" "wiped all configurations and clients of $WG_IF"
                    ;;
                *)
                    echo "Đã hủy thao tác."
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

    # Tạo HUB_CONF nếu chưa có
    if [ ! -f "$HUB_CONF" ]; then
        create_hub_conf
    fi

    validate_client_name "$CONF_NAME" || {
        echo "Tên không hợp lệ (chỉ dùng a-z, A-Z, 0-9, _, -)."
        exit 1
    }

    if [ -f "${CLIENT_PREFIX}${CONF_NAME}.conf" ]; then
        echo "Client '$CONF_NAME' đã tồn tại trên interface [$WG_IF]."
        exit 1
    fi

    create_new_client "$SEQNO" "$CONF_NAME"
}

main "$@"