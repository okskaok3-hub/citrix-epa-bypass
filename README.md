# citrix-epa-bypass

Bypass Citrix Gateway EPA (End Point Analysis) posture checks on Linux.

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

## Files

```
src/epa_override.c   — LD_PRELOAD override (evaluate_EPA interposition)
install.sh           — Build + install bypass, register browser handler
verify.sh            — 15-point diagnostic checker
uninstall.sh         — Restore original binary
WRITEUP.md           — Full reverse engineering writeup
```

## Technical details

See [WRITEUP.md](WRITEUP.md) for the full reverse engineering analysis, including:

- EPA protocol flow (`/epaq` → evaluate → `/epas`)
- Decompilation of `evaluate_EPA`, `parse_scan`, `evaluate_scan`
- Why binary patching of `libepalib.so` alone is insufficient (PLT symbol resolution under `dlopen` without `RTLD_GLOBAL`)
- Security observations (no library integrity check, client-asserted posture)

## Disclaimer

For authorized security testing and research only.
