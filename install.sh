#!/bin/bash
set -euo pipefail

EPA_DIR="/opt/Citrix/Browser-EPA"
OVERRIDE_SO="epa_override.so"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

NSEPA_DEB_URL="https://github.com/okskaok3-hub/citrix-epa-bypass/releases/download/v26.8.2/nsepa.deb"
NSEPA_SHA256="b1f7204e1281dd423926a1f7cb959fe85607b1e28df8ed173f28351e55243f5d"

LOGFILE="$(mktemp /tmp/epa-install-XXXX.log)"

# --- helpers ---
STAGE=0
TOTAL_STAGES=6

stage() {
    STAGE=$((STAGE + 1))
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "  [$STAGE/$TOTAL_STAGES] $1"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
}

run_quiet() {
    # Run a command silently, show spinner, log output to file
    local desc="$1"; shift
    printf "  %-40s " "$desc"

    if "$@" >>"$LOGFILE" 2>&1; then
        echo "✓"
    else
        echo "✗"
        echo ""
        echo "  [!] Failed. Last 10 lines from log:"
        tail -10 "$LOGFILE" | sed 's/^/      /'
        echo ""
        echo "  Full log: $LOGFILE"
        exit 1
    fi
}

# --- banner ---
echo ""
echo "  ╔═══════════════════════════════════════════╗"
echo "  ║       Citrix EPA Bypass Installer         ║"
echo "  ╚═══════════════════════════════════════════╝"
echo ""

# ── STAGE 1: Pre-flight checks ──
stage "Pre-flight checks"

if [ "$(id -u)" -ne 0 ]; then
    echo "  [!] Run as root: sudo $0"
    exit 1
fi
echo "  Root privileges                            ✓"

if command -v gcc &>/dev/null; then
    echo "  gcc found                                  ✓"
    GCC_NEEDED=false
else
    echo "  gcc not found — will install                ○"
    GCC_NEEDED=true
fi

if [ -f "$EPA_DIR/nsgcepa" ]; then
    echo "  nsepa installed                             ✓"
    NSEPA_NEEDED=false
else
    echo "  nsepa not found — will install              ○"
    NSEPA_NEEDED=true
fi

# ── STAGE 2: Install dependencies ──
stage "Dependencies"

DEPS_NEEDED=false
APT_UPDATED=false

if [ "$GCC_NEEDED" = true ]; then
    DEPS_NEEDED=true
fi

# Check nsgcepa runtime libraries
NSGCEPA_BIN="$EPA_DIR/nsgcepa"
[ -f "$EPA_DIR/nsgcepa.real" ] && NSGCEPA_BIN="$EPA_DIR/nsgcepa.real"
MISSING_LIBS=""
if [ -f "$NSGCEPA_BIN" ] && file "$NSGCEPA_BIN" | grep -q ELF; then
    MISSING_LIBS=$(ldd "$NSGCEPA_BIN" 2>/dev/null | grep "not found" | awk '{print $1}' || true)
fi

if [ "$DEPS_NEEDED" = true ] || [ -n "$MISSING_LIBS" ]; then
    run_quiet "Updating package lists..."      apt-get update -qq
    APT_UPDATED=true
    if [ "$GCC_NEEDED" = true ]; then
        run_quiet "Installing gcc + libc6-dev..."  apt-get install -y -qq gcc libc6-dev
    fi
    if [ -n "$MISSING_LIBS" ]; then
        echo "  Missing libraries: $MISSING_LIBS"
        # Map common missing libs to packages
        for lib in $MISSING_LIBS; do
            PKG=""
            case "$lib" in
                libpugixml*)   PKG="libpugixml1v5" ;;
                libgtk-3*)     PKG="libgtk-3-0" ;;
                libglib-2*)    PKG="libglib2.0-0" ;;
                libcurl*)      PKG="libcurl4" ;;
                libssl*)       PKG="libssl3" ;;
                libgpgme*)     PKG="libgpgme11" ;;
                *)
                    # Try apt-file or just apt search
                    PKG=$(apt-cache search "$lib" 2>/dev/null | head -1 | awk '{print $1}')
                    ;;
            esac
            if [ -n "$PKG" ]; then
                run_quiet "Installing $PKG (provides $lib)..."  apt-get install -y -qq "$PKG"
            else
                echo "  [!] Cannot find package for $lib — install manually"
            fi
        done
    fi
else
    echo "  Nothing to install — all dependencies met  ✓"
fi

# ── STAGE 3: Install nsepa EPA client ──
stage "Citrix EPA client (nsepa)"

if [ "$NSEPA_NEEDED" = true ]; then
    if [ -f "$SCRIPT_DIR/nsepa.deb" ]; then
        echo "  Found local nsepa.deb"
        DEB_FILE="$SCRIPT_DIR/nsepa.deb"
        CLEANUP_DEB=false
    else
        if ! command -v curl &>/dev/null && ! command -v wget &>/dev/null; then
            run_quiet "Installing curl..."  apt-get install -y -qq curl
        fi

        TMPDIR_DL="$(mktemp -d)"
        DEB_FILE="$TMPDIR_DL/nsepa.deb"
        CLEANUP_DEB=true

        printf "  %-40s " "Downloading nsepa 26.8.2..."
        if command -v curl &>/dev/null; then
            if curl -fSL --progress-bar -o "$DEB_FILE" "$NSEPA_DEB_URL" 2>>"$LOGFILE"; then
                echo "✓"
            else
                echo "✗  (download failed — see $LOGFILE)"
                exit 1
            fi
        else
            if wget -q -O "$DEB_FILE" "$NSEPA_DEB_URL" 2>>"$LOGFILE"; then
                echo "✓"
            else
                echo "✗  (download failed — see $LOGFILE)"
                exit 1
            fi
        fi

        printf "  %-40s " "Verifying SHA-256 checksum..."
        DL_SHA256="$(sha256sum "$DEB_FILE" | awk '{print $1}')"
        if [ "$DL_SHA256" = "$NSEPA_SHA256" ]; then
            echo "✓"
        else
            echo "✗"
            echo "  [!] Checksum mismatch — download may be corrupted"
            echo "      Expected: $NSEPA_SHA256"
            echo "      Got:      $DL_SHA256"
            rm -rf "$TMPDIR_DL" 2>/dev/null || true
            exit 1
        fi
    fi

    run_quiet "Installing nsepa.deb..."  apt-get install -y -qq "$DEB_FILE"
    # fix broken deps silently
    apt-get install -f -y -qq >>"$LOGFILE" 2>&1 || true

    [ "${CLEANUP_DEB:-false}" = true ] && rm -rf "$TMPDIR_DL" 2>/dev/null || true

    if [ ! -f "$EPA_DIR/nsgcepa" ]; then
        echo "  [!] nsgcepa still not found — installation failed"
        echo "  Full log: $LOGFILE"
        exit 1
    fi
    echo "  nsepa installed                             ✓"
else
    echo "  Already installed — skipping               ✓"
fi

# ── STAGE 4: Build override library ──
stage "Build LD_PRELOAD override"

run_quiet "Compiling epa_override.so..."  gcc -shared -fPIC -o "$SCRIPT_DIR/$OVERRIDE_SO" "$SCRIPT_DIR/src/epa_override.c"
run_quiet "Compiling port_redirect.so..."  gcc -shared -fPIC -o "$SCRIPT_DIR/port_redirect.so" "$SCRIPT_DIR/src/port_redirect.c" -ldl

# ── STAGE 5: Install bypass ──
stage "Install bypass"

if [ -f "$EPA_DIR/nsgcepa.real" ]; then
    echo "  Existing bypass detected — rebuilding"
else
    if ! file "$EPA_DIR/nsgcepa" | grep -q 'ELF'; then
        echo "  [!] $EPA_DIR/nsgcepa is not an ELF binary — already wrapped?"
        exit 1
    fi
    run_quiet "Backing up nsgcepa..."  mv "$EPA_DIR/nsgcepa" "$EPA_DIR/nsgcepa.real"
fi

run_quiet "Installing override library..."  cp "$SCRIPT_DIR/$OVERRIDE_SO" "$EPA_DIR/$OVERRIDE_SO"
chmod 755 "$EPA_DIR/$OVERRIDE_SO"
run_quiet "Installing port redirect..."  cp "$SCRIPT_DIR/port_redirect.so" "$EPA_DIR/port_redirect.so"
chmod 755 "$EPA_DIR/port_redirect.so"
run_quiet "Installing EPA server..."  cp "$SCRIPT_DIR/epa_server.py" "$EPA_DIR/epa_server.py"
chmod 755 "$EPA_DIR/epa_server.py"

cat > "$EPA_DIR/nsgcepa" << 'WRAPPER'
#!/bin/bash
export LD_PRELOAD=/opt/Citrix/Browser-EPA/epa_override.so
exec /opt/Citrix/Browser-EPA/nsgcepa.real "$@"
WRAPPER
chmod 755 "$EPA_DIR/nsgcepa"
echo "  Installing wrapper script                  ✓"

# ── STAGE 6: Register browser handler ──
stage "Register browser handler"

# Determine real user (script runs as sudo)
REAL_USER="${SUDO_USER:-$USER}"
REAL_HOME=$(eval echo "~$REAL_USER")

# Write correct .desktop file (always overwrite to fix format issues)
cat > /usr/share/applications/nsgcepa.desktop << 'DESKTOP'
[Desktop Entry]
Version=1.0
Name=nsgcepa
Comment=Citrix EPA endpoint scanner
Exec=/opt/Citrix/Browser-EPA/nsgcepa %u
Terminal=false
Type=Application
Categories=Network;Security;
MimeType=x-scheme-handler/nsgcepa;
NoDisplay=true
DESKTOP
echo "  Installed nsgcepa.desktop (system)         ✓"

# Copy to user's local applications
USER_APPS="$REAL_HOME/.local/share/applications"
mkdir -p "$USER_APPS"
cp /usr/share/applications/nsgcepa.desktop "$USER_APPS/"
chown "$REAL_USER":"$REAL_USER" "$USER_APPS/nsgcepa.desktop"
echo "  Copied to user applications                ✓"

# Register in BOTH mimeapps.list locations (some DEs read different ones)
for MIMEAPPS in "$REAL_HOME/.config/mimeapps.list" "$USER_APPS/mimeapps.list"; do
    mkdir -p "$(dirname "$MIMEAPPS")"
    touch "$MIMEAPPS"
    chown "$REAL_USER":"$REAL_USER" "$MIMEAPPS"

    sed -i '/x-scheme-handler\/nsgcepa/d' "$MIMEAPPS"

    if grep -q '^\[Default Applications\]' "$MIMEAPPS"; then
        sed -i '/^\[Default Applications\]/a x-scheme-handler/nsgcepa=nsgcepa.desktop' "$MIMEAPPS"
    else
        printf '\n[Default Applications]\nx-scheme-handler/nsgcepa=nsgcepa.desktop\n' >> "$MIMEAPPS"
    fi
done
echo "  Registered in mimeapps.list                ✓"

# Explicit xdg-mime registration (most reliable for Chrome/Chromium)
if command -v xdg-mime &>/dev/null; then
    su "$REAL_USER" -c "xdg-mime default nsgcepa.desktop x-scheme-handler/nsgcepa" >>"$LOGFILE" 2>&1 || true
    echo "  xdg-mime default set                       ✓"
fi

# KDE-specific: register protocol handler
if [ "${XDG_CURRENT_DESKTOP:-}" = "KDE" ] || [ -d "$REAL_HOME/.local/share/kservices5" ] || command -v kbuildsycoca5 &>/dev/null; then
    KDE_SERVICES="$REAL_HOME/.local/share/kservices5"
    mkdir -p "$KDE_SERVICES"
    cat > "$KDE_SERVICES/nsgcepa.protocol" << 'KPROTO'
[Protocol]
exec=/opt/Citrix/Browser-EPA/nsgcepa %u
protocol=nsgcepa
input=none
output=none
helper=true
listing=false
reading=false
writing=false
makedir=false
deleting=false
KPROTO
    chown -R "$REAL_USER":"$REAL_USER" "$KDE_SERVICES"
    if command -v kbuildsycoca5 &>/dev/null; then
        su "$REAL_USER" -c "kbuildsycoca5 --noincremental" >>"$LOGFILE" 2>&1 || true
    fi
    echo "  KDE protocol handler registered            ✓"
fi

# Update desktop databases
if command -v update-desktop-database &>/dev/null; then
    update-desktop-database /usr/share/applications >>"$LOGFILE" 2>&1 || true
    update-desktop-database "$USER_APPS" >>"$LOGFILE" 2>&1 || true
fi

# Firefox-specific: register handler in all profiles
FF_DIR="$REAL_HOME/.mozilla/firefox"
if [ -d "$FF_DIR" ]; then
    FF_FIXED=0
    for FF_PROFILE in "$FF_DIR"/*.default*; do
        [ -d "$FF_PROFILE" ] || continue
        HFILE="$FF_PROFILE/handlers.json"
        python3 -c "
import json, os, sys
p = sys.argv[1]
if os.path.exists(p):
    with open(p) as f: h = json.load(f)
else:
    h = {'defaultHandlersVersion': {}, 'mimeTypes': {}, 'schemes': {}}
h.setdefault('schemes', {})['nsgcepa'] = {
    'action': 2,
    'handlers': [{'name': 'nsgcepa', 'path': '/opt/Citrix/Browser-EPA/nsgcepa'}]
}
with open(p, 'w') as f: json.dump(h, f)
" "$HFILE" 2>>"$LOGFILE" && FF_FIXED=$((FF_FIXED + 1))
        chown "$REAL_USER":"$REAL_USER" "$HFILE"
    done
    [ "$FF_FIXED" -gt 0 ] && echo "  Firefox handler registered ($FF_FIXED profiles) ✓"
fi

# Install browser extension files for manual loading
EXT_DIR="$EPA_DIR/extension"
if [ -d "$SCRIPT_DIR/extension" ]; then
    mkdir -p "$EXT_DIR"
    cp "$SCRIPT_DIR/extension/"* "$EXT_DIR/"
    chown -R "$REAL_USER":"$REAL_USER" "$EXT_DIR"
    echo "  Browser extension installed                 ✓"
fi

# ── Done ──
rm -f "$LOGFILE"

echo ""
echo "  ╔═══════════════════════════════════════════╗"
echo "  ║          ✓ EPA bypass is active!          ║"
echo "  ╚═══════════════════════════════════════════╝"
echo ""
echo "  Original binary : $EPA_DIR/nsgcepa.real"
echo "  Override library : $EPA_DIR/$OVERRIDE_SO"
echo "  Wrapper script  : $EPA_DIR/nsgcepa"
echo ""
echo "  To revert: sudo $SCRIPT_DIR/uninstall.sh"
echo ""
echo "  ⚠  Use Chromium or Chrome — Firefox ESR blocks EPA protocol"
echo "     handler launches from JavaScript. If using Firefox, open"
echo "     nsgcepa://test in the address bar first to register it."
echo ""
echo "  ★  KDE Plasma / protocol handler issues?"
echo "     Load the browser extension for a dialog-free bypass:"
echo "     1. Open chrome://extensions (enable Developer mode)"
echo "     2. Click 'Load unpacked' → select $EXT_DIR"
echo "     3. Run: python3 $EPA_DIR/epa_server.py &"
echo "     4. Navigate to your Citrix Gateway login page"
echo ""
