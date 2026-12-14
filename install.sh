#!/bin/bash
set -euo pipefail

EPA_DIR="/opt/Citrix/Browser-EPA"
OVERRIDE_SO="epa_override.so"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

echo "[*] Citrix EPA bypass installer"

# --- pre-flight checks ---
if [ "$(id -u)" -ne 0 ]; then
    echo "[!] Run as root (sudo $0)"
    exit 1
fi

if [ ! -f "$EPA_DIR/nsgcepa" ]; then
    echo "[!] nsgcepa not found at $EPA_DIR — is Citrix EPA installed?"
    exit 1
fi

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
