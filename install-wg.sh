#!/bin/sh
# install-wireguard.sh - Cài đặt WireGuard và các công cụ cần thiết trên nhiều OS

set -e

OS="$(uname -s)"
echo "Phát hiện hệ điều hành: $OS"

case "$OS" in
    Linux)
        if command -v apt-get >/dev/null; then
            apt-get update
            apt-get install -y wireguard wireguard-tools qrencode curl wget
        elif command -v yum >/dev/null; then
            yum install -y epel-release
            yum install -y wireguard-tools qrencode curl wget
        elif command -v dnf >/dev/null; then
            dnf install -y wireguard-tools qrencode curl wget
        elif command -v pacman >/dev/null; then
            pacman -S --noconfirm wireguard-tools qrencode curl wget
        elif command -v zypper >/dev/null; then
            zypper install -y wireguard-tools qrencode curl wget
        else
            echo "Không tìm thấy trình quản lý gói. Hãy cài thủ công."
            exit 1
        fi
        ;;
    FreeBSD)
        pkg install -y wireguard qrencode curl wget
        ;;
    Darwin)
        if command -v brew >/dev/null; then
            brew install wireguard-tools qrencode curl wget
        else
            echo "Cần Homebrew. Cài từ https://brew.sh"
            exit 1
        fi
        ;;
    OpenBSD)
        pkg_add wireguard-tools qrencode curl wget
        ;;
    *)
        echo "Hệ điều hành $OS chưa được hỗ trợ tự động."
        exit 1
        ;;
esac

echo "Cài đặt hoàn tất. Kiểm tra:"
wg --version 2>/dev/null && echo "WireGuard OK" || echo "WireGuard chưa sẵn sàng, có thể cần reboot."