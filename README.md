# citrix-epa-bypass

Bypass Citrix Gateway EPA (End Point Analysis) posture checks on Linux and Windows.

## Problem

Citrix NetScaler Gateway EPA policies can require `opswat` and `epafactory` third-party posture scans (AV, disk encryption, firewall, patch level, etc.). The Linux EPA client (`libepalib.so`) does not implement these — it hardcodes `return 2` ("not performed") for every non-`citrix` vendor, causing **all Linux devices** to be denied regardless of configuration.

## How it works

The bypass uses `LD_PRELOAD` to interpose the `evaluate_EPA` function exported by `libepalib.so`. The override returns `0` (pass) for every scan, so the EPA result string reports all checks as compliant.

```
Before:  csecstring: [22]  →  gateway: [00]  →  Access Denied
After:   csecstring: [00]  →  gateway: [10]  →  PRE EPA SUCCESS
```

The installer renames the original `nsgcepa` binary and replaces it with a wrapper script that sets `LD_PRELOAD` before exec'ing the real binary. The browser's `nsgcepa://` URI handler launches the wrapper transparently.

## Install

```bash
git clone https://github.com/okskaok3-hub/citrix-epa-bypass.git
cd citrix-epa-bypass
sudo bash install.sh
```

The installer **automatically handles everything**:

1. Checks if `gcc` is installed — installs `build-essential` if missing
2. Checks if the Citrix EPA client (`nsepa`) is installed — if not:
   - Downloads `nsepa` 26.8.2 from the [GitHub release](https://github.com/okskaok3-hub/citrix-epa-bypass/releases/tag/v26.8.2)
   - Verifies SHA-256 checksum against the official Citrix hash
   - Installs the `.deb` package
3. Builds and installs the `LD_PRELOAD` bypass

No manual dependency installation required.

## Browser compatibility

| Browser | Status |
|---------|--------|
| Chromium / Chrome | **Works** — recommended |
| Brave | **Works** |
| Firefox ESR | **Does not work** — silently blocks `nsgcepa://` protocol handler launches from JavaScript |

If you must use Firefox, type `nsgcepa://test` in the address bar first to register the handler, then try the EPA page. This may work in some Firefox versions but is unreliable.

## KDE Plasma / Protocol Handler Issues

On KDE Plasma (and some other DEs), the `nsgcepa://` protocol handler shows an "Open with" dialog instead of silently launching nsgcepa. The browser extension bypasses this entirely.

### Quick Start

```bash
# 1. Run the standard install first
sudo bash install.sh

# 2. Start the EPA proxy server (keeps running in background)
python3 /opt/Citrix/Browser-EPA/epa_server.py &

# 3. Launch Chromium with the extension loaded
chromium --load-extension=/opt/Citrix/Browser-EPA/extension \
         https://your-gateway.example.com
```

### Manual Extension Install (persistent across restarts)

1. Open `chrome://extensions` in Chromium/Chrome
2. Enable **Developer mode** (top-right toggle)
3. Click **Load unpacked** → select `/opt/Citrix/Browser-EPA/extension`
4. Start the EPA server before logging in:
   ```bash
   python3 /opt/Citrix/Browser-EPA/epa_server.py &
   ```
5. Navigate to your Citrix Gateway login page

### How It Works

```
Browser                    EPA Server (:3118)              nsgcepa.real (:3119)
  │                              │                                │
  │  login + 2FA                 │                                │
  │  ───────────────►            │                                │
  │                              │                                │
  │  EPA triggered               │                                │
  │  extension intercepts        │                                │
  │  linux_launchEpaApp()        │                                │
  │                              │                                │
  │  GET /launch?url=nsgcepa://  │                                │
  │  ─────────────────────────►  │  exec nsgcepa.real             │
  │                              │  LD_PRELOAD=epa_override.so    │
  │                              │  ─────────────────────────────►│
  │                              │                                │
  │  polls /pluginResults        │      scan passes (overridden)  │
  │  on gateway                  │      POST /epas to gateway     │
  │  ◄─────────────────────────  │  ◄─────────────────────────────│
  │                              │                                │
  │  EPA passed → workspace      │                                │
```

The extension uses `Object.defineProperty` to hook `linux_launchEpaApp` at `document_start` — before nsg-epa.js can define and call it — avoiding race conditions. The EPA server launches `nsgcepa.real` with `LD_PRELOAD` overrides, completely bypassing the protocol handler.

### Autostart the EPA Server

To start the EPA server automatically on login:

```bash
mkdir -p ~/.config/autostart
cat > ~/.config/autostart/epa-server.desktop << 'EOF'
[Desktop Entry]
Type=Application
Name=EPA Server
Exec=python3 /opt/Citrix/Browser-EPA/epa_server.py
Hidden=false
NoDisplay=true
X-GNOME-Autostart-enabled=true
EOF
```

## Windows (nsepa 26.7.1.15 x64)

The Windows EPA client implements `opswat`/`epafactory` natively (there is no Linux-style "not performed" hole), but posture evaluation is still client-side inside `nsepa.exe`. The Windows port injects a small hook DLL into `nsepa.exe` when COM activates it and patches the in-memory scan evaluator.

```powershell
cd windows
.\epa_watch.exe
```

Start the watcher before logging in; check `%TEMP%\epa_hook.log` for `scan() @0x518d0 ... PATCHED`. No admin rights or installed-file changes required. Prebuilt binaries and source are in [`windows/`](windows/README.md) — see [windows/README.md](windows/README.md) for details, offsets, and build instructions.

## Diagnostics

```bash
bash verify.sh
```

Runs 15 checks covering the bypass installation, handler registration, runtime library dependencies, and last scan result.

## Uninstall

```bash
sudo bash uninstall.sh
```

## Tested on

- Kali Linux 6.17.10 / 6.19.14 (x86_64)
- Citrix Workspace 26.08 (`icaclient` 26.08.0.225)
- EPA client `nsepa` 26.8.2
- `libepalib.so` with symbol table intact
- Chromium 136+ / Chrome / Brave
- Windows 11 x64 (build 26300) — nsepa 26.7.1.15 x64 in-memory patch validated against a suspended `nsepa.exe`

## Files

```
src/epa_override.c   — LD_PRELOAD override (evaluate_EPA interposition)
src/port_redirect.c  — LD_PRELOAD shim to redirect nsgcepa port binding
epa_server.py        — EPA proxy server for browser extension mode
extension/           — Chrome/Chromium extension (MV3)
  manifest.json      — Extension manifest
  content.js         — MAIN world script that hooks EPA functions
  background.js      — Service worker for nsgcepa:// navigation blocking
install.sh           — Build + install bypass, register browser handler
verify.sh            — 15-point diagnostic checker
uninstall.sh         — Restore original binary
WRITEUP.md           — Full reverse engineering writeup
windows/             — Windows nsepa hook (Rust source, build.bat, prebuilt DLL/EXE, README)
```

## Technical details

See [WRITEUP.md](WRITEUP.md) for the full reverse engineering analysis, including:

- EPA protocol flow (`/epaq` → evaluate → `/epas`)
- Decompilation of `evaluate_EPA`, `parse_scan`, `evaluate_scan`
- Why binary patching of `libepalib.so` alone is insufficient (PLT symbol resolution under `dlopen` without `RTLD_GLOBAL`)
- Security observations (no library integrity check, client-asserted posture)

## Disclaimer

For authorized security testing and research only.
