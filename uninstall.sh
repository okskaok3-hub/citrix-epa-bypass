#!/bin/bash
set -euo pipefail

EPA_DIR="/opt/Citrix/Browser-EPA"

echo "[*] Citrix EPA bypass uninstaller"

if [ "$(id -u)" -ne 0 ]; then
    echo "[!] Run as root (sudo $0)"
    exit 1
fi

if [ ! -f "$EPA_DIR/nsgcepa.real" ]; then
    echo "[!] No backup found — bypass does not appear to be installed"
    exit 1
fi

echo "[*] Restoring original nsgcepa"
mv "$EPA_DIR/nsgcepa.real" "$EPA_DIR/nsgcepa"

echo "[*] Removing override library"
rm -f "$EPA_DIR/epa_override.so"

echo "[+] Done. EPA bypass removed, original binary restored."
