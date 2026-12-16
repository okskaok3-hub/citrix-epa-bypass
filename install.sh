#!/bin/bash
set -euo pipefail

EPA_DIR="/opt/Citrix/Browser-EPA"
OVERRIDE_SO="epa_override.so"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

NSEPA_DEB_URL="https://github.com/okskaok3-hub/citrix-epa-bypass/releases/download/v26.8.2/nsepa.deb"
NSEPA_SHA256="b1f7204e1281dd423926a1f7cb959fe85607b1e28df8ed173f28351e55243f5d"

echo "[*] Citrix EPA bypass installer"

# --- pre-flight checks ---
if [ "$(id -u)" -ne 0 ]; then
    echo "[!] Run as root (sudo $0)"
    exit 1
fi

# --- check for gcc ---
if ! command -v gcc &>/dev/null; then
    echo "[!] gcc not found — installing build-essential"
    apt-get update -qq && apt-get install -y -qq build-essential
fi

# --- check if nsepa is installed ---
install_nsepa() {
    local deb_path="$1"
    echo "[*] Installing nsepa from $deb_path"
    apt-get install -y -qq "$deb_path" || dpkg -i "$deb_path"
    # fix any broken deps
    apt-get install -f -y -qq 2>/dev/null || true
}

if [ ! -f "$EPA_DIR/nsgcepa" ]; then
    echo "[!] nsgcepa not found — Citrix EPA client (nsepa) is not installed"

    # check if .deb is already in the repo directory
    if [ -f "$SCRIPT_DIR/nsepa.deb" ]; then
        echo "[*] Found nsepa.deb in $SCRIPT_DIR"
        install_nsepa "$SCRIPT_DIR/nsepa.deb"
    else
        echo "[*] Downloading nsepa 26.8.2 from GitHub release..."

        if ! command -v curl &>/dev/null && ! command -v wget &>/dev/null; then
            echo "[!] Neither curl nor wget found — installing curl"
            apt-get update -qq && apt-get install -y -qq curl
        fi

        TMPDIR_DL="$(mktemp -d)"
        DEB_FILE="$TMPDIR_DL/nsepa.deb"

        if command -v curl &>/dev/null; then
            curl -fSL -o "$DEB_FILE" "$NSEPA_DEB_URL"
        else
            wget -q -O "$DEB_FILE" "$NSEPA_DEB_URL"
        fi

        # verify checksum
        DL_SHA256="$(sha256sum "$DEB_FILE" | awk '{print $1}')"
        if [ "$DL_SHA256" != "$NSEPA_SHA256" ]; then
            echo "[!] SHA-256 mismatch!"
            echo "    Expected: $NSEPA_SHA256"
            echo "    Got:      $DL_SHA256"
            echo "[!] Download may be corrupted. Aborting."
            rm -rf "$TMPDIR_DL"
            exit 1
        fi
        echo "[+] SHA-256 verified"

        install_nsepa "$DEB_FILE"
        rm -rf "$TMPDIR_DL"
    fi

    # verify installation succeeded
    if [ ! -f "$EPA_DIR/nsgcepa" ]; then
        echo "[!] nsgcepa still not found after installing nsepa.deb — installation failed"
        exit 1
    fi
    echo "[+] nsepa installed successfully"
fi

# --- check if already installed ---
if [ -f "$EPA_DIR/nsgcepa.real" ]; then
    echo "[*] Existing installation detected (nsgcepa.real present)"
    echo "[*] Rebuilding override library and wrapper"
else
    if ! file "$EPA_DIR/nsgcepa" | grep -q 'ELF'; then
        echo "[!] $EPA_DIR/nsgcepa is not an ELF binary — already wrapped?"
        exit 1
    fi
fi

# --- build override library ---
echo "[*] Building $OVERRIDE_SO"
gcc -shared -fPIC -o "$SCRIPT_DIR/$OVERRIDE_SO" "$SCRIPT_DIR/src/epa_override.c"

# --- install ---
if [ ! -f "$EPA_DIR/nsgcepa.real" ]; then
    echo "[*] Backing up nsgcepa -> nsgcepa.real"
    mv "$EPA_DIR/nsgcepa" "$EPA_DIR/nsgcepa.real"
fi

echo "[*] Installing override library"
cp "$SCRIPT_DIR/$OVERRIDE_SO" "$EPA_DIR/$OVERRIDE_SO"
chmod 755 "$EPA_DIR/$OVERRIDE_SO"

echo "[*] Installing wrapper script"
cat > "$EPA_DIR/nsgcepa" << 'WRAPPER'
#!/bin/bash
export LD_PRELOAD=/opt/Citrix/Browser-EPA/epa_override.so
exec /opt/Citrix/Browser-EPA/nsgcepa.real "$@"
WRAPPER
chmod 755 "$EPA_DIR/nsgcepa"

echo "[+] Done. EPA bypass is active."
echo "    Original binary: $EPA_DIR/nsgcepa.real"
echo "    Override lib:    $EPA_DIR/$OVERRIDE_SO"
echo "    Wrapper:         $EPA_DIR/nsgcepa"
echo ""
echo "    To revert: sudo $SCRIPT_DIR/uninstall.sh"
