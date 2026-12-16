#!/bin/bash
# Diagnostic script — run WITHOUT sudo to check if everything is set up correctly

EPA_DIR="/opt/Citrix/Browser-EPA"
PASS=0
FAIL=0

check() {
    if eval "$2" >/dev/null 2>&1; then
        echo "  [✓] $1"
        PASS=$((PASS + 1))
    else
        echo "  [✗] $1"
        echo "      → $3"
        FAIL=$((FAIL + 1))
    fi
}

echo ""
echo "  Citrix EPA Bypass — Diagnostics"
echo "  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""

check "nsepa package installed" \
    "dpkg -l nsepa 2>/dev/null | grep -q '^ii'" \
    "Run: sudo bash install.sh"

check "nsgcepa.real (original binary) exists" \
    "[ -f $EPA_DIR/nsgcepa.real ]" \
    "Run: sudo bash install.sh"

check "nsgcepa is a wrapper script (not ELF)" \
    "file $EPA_DIR/nsgcepa | grep -q 'script\|text'" \
    "Run: sudo bash install.sh"

check "wrapper sets LD_PRELOAD" \
    "grep -q LD_PRELOAD $EPA_DIR/nsgcepa" \
    "Run: sudo bash install.sh"

check "epa_override.so exists" \
    "[ -f $EPA_DIR/epa_override.so ]" \
    "Run: sudo bash install.sh"

check "epa_override.so exports evaluate_EPA" \
    "nm -D $EPA_DIR/epa_override.so 2>/dev/null | grep -q evaluate_EPA" \
    "Run: sudo bash install.sh (rebuild needed)"

check "epa_override.so loads without errors" \
    "ldd $EPA_DIR/epa_override.so 2>&1 | grep -qv 'not found'" \
    "Missing library dependency"

check "nsgcepa.desktop in system applications" \
    "[ -f /usr/share/applications/nsgcepa.desktop ]" \
    "Run: sudo bash install.sh"

check "nsgcepa.desktop in user applications" \
    "[ -f ~/.local/share/applications/nsgcepa.desktop ]" \
    "Run: cp /usr/share/applications/nsgcepa.desktop ~/.local/share/applications/"

check "Handler registered in mimeapps.list" \
    "grep -q 'x-scheme-handler/nsgcepa=nsgcepa.desktop' ~/.config/mimeapps.list 2>/dev/null" \
    "Run: echo 'x-scheme-handler/nsgcepa=nsgcepa.desktop' — add under [Default Applications] in ~/.config/mimeapps.list"

check "libepalib.so exists" \
    "[ -f $EPA_DIR/libepalib.so ]" \
    "EPA library missing — reinstall nsepa"

check "libepalib.so has evaluate_EPA symbol" \
    "nm -D $EPA_DIR/libepalib.so 2>/dev/null | grep -q evaluate_EPA" \
    "Library is stripped or incompatible version"

echo ""

# Check EPA log if it exists
if [ -f ~/.citrix/nsepa.txt ]; then
    LAST_RESULT=$(grep -E '(PRE EPA SUCCESS|PRE EPA FAILED|csecstring)' ~/.citrix/nsepa.txt | tail -2)
    if [ -n "$LAST_RESULT" ]; then
        echo "  Last EPA scan result:"
        echo "$LAST_RESULT" | sed 's/^/      /'
        echo ""
    fi
else
    echo "  [!] No EPA log (~/.citrix/nsepa.txt) — no scan attempted yet"
    echo ""
fi

echo "  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
if [ "$FAIL" -eq 0 ]; then
    echo "  All $PASS checks passed ✓"
    echo ""
    echo "  If the scan still fails, close your browser completely,"
    echo "  reopen it, and try again."
else
    echo "  $PASS passed, $FAIL failed ✗"
    echo ""
    echo "  Fix the issues above and retry."
fi
echo ""
