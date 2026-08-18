#!/bin/sh
# install-wg.en.sh - Install WireGuard and required dependencies across multiple OS platforms

set -e

OS="$(uname -s)"
echo "Detected Operating System: $OS"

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
            echo "Error: No supported package manager found. Please install dependencies manually."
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
            echo "Error: Homebrew is required. Install from https://brew.sh"
            exit 1
        fi
        ;;
    OpenBSD)
        pkg_add wireguard-tools qrencode curl wget
        ;;
    *)
        echo "Error: Operating system $OS is not automatically supported."
        exit 1
        ;;
esac

echo "Installation completed. Verifying:"
wg --version 2>/dev/null && echo "WireGuard: OK" || echo "WireGuard is not ready yet, a system reboot might be required."
