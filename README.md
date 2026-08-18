# 🛡️ WireGuard VPN Server Manager (`deploy-wg.sh`)

[🇻🇳 Tiếng Việt](README.md) | [🇬🇧 English](README.en.md)

---

Bộ công cụ quản lý máy chủ **WireGuard VPN** chuyên nghiệp, gọn nhẹ, tối ưu hóa hiệu năng $O(N)$, tương thích 100% chuẩn **POSIX Shell** (`sh`, `dash`, `bash`, `ash`, `zsh`) trên Linux (Ubuntu/Debian, CentOS/RHEL/AlmaLinux, Arch), FreeBSD và macOS.

Hỗ trợ đầy đủ cả hai phiên bản ngôn ngữ:
- **Tiếng Việt**: `deploy-wg.sh`, `install-wg.sh`, `README.md`
- **English**: `deploy-wg.en.sh`, `install-wg.en.sh`, `README.en.md`

---

## ✨ Tính Năng Nổi Bật

- ⚙️ **Cấu hình tập trung một file duy nhất (`deploy-wg.conf`)**: Gom toàn bộ cấu hình rời rạc trước đây thành một file cấu hình duy nhất, có chú thích chi tiết từng mục.
- 🔀 **Hỗ trợ Multi-Hub / Multi-Interface (`wg0`, `wg1`, `wg2`, ...)**: Quản lý nhiều mạng VPN độc lập trên cùng một server (vd: `wg0` cho nội bộ, `wg1` cho đối tác/khách).
- ⚡ **Zero-Downtime Hot Reload (`wg syncconf`)**: Thêm, xóa hoặc sửa client mà **không ngắt kết nối mạng** của các client đang hoạt động.
- 📊 **Giám sát thời gian thực & Ping Health Check**:
  - Đo lường dung lượng gửi/nhận (Rx/Tx MB) và thời gian bắt tay (Handshake time).
  - Tự động Ping kiểm tra độ phản hồi thực tế của máy client.
- 🖼️ **Xuất mã QR & File ảnh PNG tự động**: Tự tạo file ảnh PNG (`.png`) và mã ANSI text (`.qrcode.txt`) để tiện gửi qua điện thoại hoặc quét trực tiếp từ màn hình.
- 🌐 **Cập nhật IP Server / Endpoint hàng loạt (`--update-endpoint`)**: Tự động sửa lại Endpoint trong cấu hình tất cả client khi chuyển VPS hoặc đổi IP Public.
- 📦 **Sao lưu & Khôi phục toàn diện (Backup & Restore)**: Đóng gói và giải nén toàn bộ cấu hình máy chủ, khóa bảo mật và client thành file `.tar.gz`.
- 📝 **Audit Log (Nhật ký thao tác)**: Ghi vết đầy đủ mọi hành động thêm, xóa, cập nhật, người thực hiện và thời gian vào file `deploy-wg.log`.
- ⏳ **Hỗ trợ Client có thời hạn (Expiry)**: Tự động xóa các tài khoản VPN khi hết hạn.
- 🖥️ **Giao diện Menu trực quan & Dòng lệnh (CLI) linh hoạt**: Hỗ trợ giao diện đồ họa Terminal (`whiptail` / `dialog`) và Menu text thuần.
- 🌐 **Hỗ trợ Song Ngữ (Bilingual)**: Cung cấp đầy đủ script tiếng Việt (`deploy-wg.sh`) và tiếng Anh (`deploy-wg.en.sh`).

---

## 🚀 Cài Đặt Ban Đầu

### 1. Tự động cài đặt WireGuard:
```bash
# Tiếng Việt
sudo ./deploy-wg.sh --install-wg

# Hoặc Tiếng Anh (English)
sudo ./deploy-wg.en.sh --install-wg
```

### 2. Khởi tạo file cấu hình máy chủ:
```bash
# Khởi tạo interface mặc định wg0 (deploy-wg.conf)
sudo ./deploy-wg.sh -i

# Hoặc khởi tạo interface riêng wg1 (deploy-wg1.conf)
sudo ./deploy-wg.sh -if wg1 -i
```

---

## 📖 Hướng Dẫn Sử Dụng

### 1. Giao diện Menu Tương Tác:
```bash
# Mở Menu quản lý cho interface mặc định (wg0)
sudo ./deploy-wg.sh -m

# Mở Menu quản lý tiếng Anh
sudo ./deploy-wg.en.sh -m

# Mở Menu quản lý cho interface wg1
sudo ./deploy-wg.sh -if wg1 -m
```

Menu cung cấp đầy đủ các chức năng:
1. **Thêm client mới** *(Tùy chọn Full Tunnel hoặc Split Tunnel, đặt hạn sử dụng)*
2. **Xóa client** *(Checklist chọn nhiều client cùng lúc)*
3. **Hiển thị QR code / Cấu hình** *(Vẽ mã QR và hiển thị đường dẫn file PNG)*
4. **Danh sách client hiện có**
5. **Xem Client đang kết nối (Online / Traffic)**
6. **Đồng bộ / Tải lại cấu hình (Reload syncconf)**
7. **Chuyển đổi Interface / Hub (Hiện tại: `wgX`)**
8. **Cập nhật IP/Endpoint Server cho Client**
9. **Sao lưu cấu hình (Export .tar.gz)**
10. **Khôi phục cấu hình từ file (Import Backup)**
11. **Xem nhật ký thao tác (Audit Logs)**
12. **Thoát**

---

### 2. Sử Dụng Qua Dòng Lệnh CLI:

#### ➕ Quản lý Client:
```bash
# Tạo client mới (tự động đặt tên theo số thứ tự)
sudo ./deploy-wg.sh

# Tạo client với tên tùy chọn (vd: macbook_pro)
sudo ./deploy-wg.sh macbook_pro

# Tạo client trên interface wg1
sudo ./deploy-wg.sh -if wg1 user_doitac

# Xóa một client
sudo ./deploy-wg.sh -r macbook_pro
sudo ./deploy-wg.sh -if wg1 -r user_doitac
```

#### 📊 Giám sát & Health Check:
```bash
# Xem trạng thái kết nối & lưu lượng (Handshake + Traffic)
sudo ./deploy-wg.sh -s
sudo ./deploy-wg.sh -if wg1 -s

# Xem trạng thái KÈM Ping Health Check thực tế
sudo ./deploy-wg.sh -p
# hoặc
sudo ./deploy-wg.sh --ping
```

#### 🔄 Cập nhật Endpoint / Đổi IP VPS:
```bash
# Cập nhật IP Public mới cho toàn bộ Client
sudo ./deploy-wg.sh --update-endpoint 103.74.254.40

# Cập nhật Domain DDNS kèm cổng UDP mới
sudo ./deploy-wg.sh --update-endpoint vpn.mydomain.com 51820

# Cập nhật cho interface wg1
sudo ./deploy-wg.sh -if wg1 --update-endpoint 103.74.254.40 51821
```

#### 📦 Sao lưu & Khôi phục:
```bash
# Sao lưu ra file .tar.gz (Tự động đặt tên theo ngày giờ)
sudo ./deploy-wg.sh --backup
sudo ./deploy-wg.sh -if wg1 --backup

# Sao lưu với tên file chỉ định
sudo ./deploy-wg.sh --backup backup_wg0_2026.tar.gz

# Khôi phục từ file sao lưu
sudo ./deploy-wg.sh --restore backup_wg0_2026.tar.gz
```

#### 📝 Xem Audit Log:
```bash
sudo ./deploy-wg.sh -l
# hoặc
sudo ./deploy-wg.sh --log
```

#### ⚡ Nạp nóng cấu hình (Hot Reload):
```bash
sudo ./deploy-wg.sh --reload
sudo ./deploy-wg.sh -if wg1 --reload
```

---

## ⚙️ Cấu Trúc File Cấu Hình (`deploy-wg.conf`)

```ini
# ------------------------------------------------------------------------------
# 1. [SERVER] - Thông tin kết nối mạng ngoài (Public / Endpoint)
# ------------------------------------------------------------------------------
EXT_NET_IF="eth0"               # Card mạng vật lý kết nối Internet
EXT_NET_IP="103.74.254.40"      # IP Public (WAN) hoặc Tên miền DDNS
EXT_NET_PORT="64967"            # Cổng UDP lắng nghe của WireGuard Server

# ------------------------------------------------------------------------------
# 2. [NETWORK_IPV4] - Mạng nội bộ WireGuard VPN (IPv4)
# ------------------------------------------------------------------------------
INT_NET_ADDRESS="10.48.88."     # Dải mạng VPN cấp cho client (Prefix)
INT_NET_MASK="/24"              # Subnet Mask máy chủ
INT_NET_DNS="1.1.1.1"           # DNS server cấp cho client
INT_NET_ALLOWED_IPS="0.0.0.0/0, ::/0" # Full Tunnel
CLIENT_INTERNAL_ALLOWED_IPS="192.168.1.0/24, 10.48.88.0/24" # Split Tunnel
INT_NET_MTU="1280"              # MTU tối ưu gói tin

# ------------------------------------------------------------------------------
# 3. [SYSTEM] - Tường lửa và Chuyển tiếp gói tin
# ------------------------------------------------------------------------------
FW_TYPE="iptables"              # Loại firewall: iptables, nftables, pf, none
SYSCTL_TYPE="linux"             # Cấu hình chuyển tiếp IP: linux, freebsd, none

# ------------------------------------------------------------------------------
# 4. [STATE] - Trạng thái đếm Client (Tự động tăng)
# ------------------------------------------------------------------------------
SEQNO="12"
```

---

## 📁 Cấu Trúc Thư Mục & File Tạo Ra

```text
├── deploy-wg.sh                # Script quản trị chính (Tiếng Việt)
├── deploy-wg.en.sh             # Script quản trị chính (English)
├── install-wg.sh               # Script cài đặt WireGuard (Tiếng Việt)
├── install-wg.en.sh            # Script cài đặt WireGuard (English)
├── README.md                   # Tài liệu hướng dẫn Tiếng Việt
├── README.en.md                # Tài liệu hướng dẫn English
├── deploy-wg.conf              # Cấu hình tập trung máy chủ wg0
├── deploy-wg1.conf             # Cấu hình máy chủ wg1 (nếu dùng Multi-Hub)
├── deploy-wg.log               # Nhật ký thao tác (Audit Log)
├── wghub.conf                  # File cấu hình interface wg0
├── wghub.key                   # Private Key máy chủ wg0
├── wgclient_<tên>.conf         # File cấu hình VPN cấp cho Client
├── wgclient_<tên>.psk          # Khóa Preshared Key mã hóa bổ sung
├── wgclient_<tên>.png          # File ảnh mã QR Code của Client
└── wgclient_<tên>.qrcode.txt   # Mã QR dạng ANSI text
```

---

## 🔒 Bảo Mật & An Toàn Dữ Liệu
- Toàn bộ file cấu hình và khóa bí mật được bảo vệ với quyền `umask 077` (chỉ `root` mới có quyền đọc/ghi).
- Mọi thao tác sửa đổi hoặc xóa client đều tự động sao lưu file `.bak` trước khi thực hiện.
- Cơ chế xóa khối cấu hình `[Peer]` bằng `awk` chính xác dựa trên Public Key, tránh tình trạng xóa nhầm dòng comment hoặc xóa toàn bộ cấu hình.
