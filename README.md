# citrix-epa-bypass

Bypass Citrix Gateway EPA (End Point Analysis) posture checks on Linux.

## Problem

Citrix NetScaler Gateway EPA policies can require `opswat` and `epafactory` third-party posture scans (AV, disk encryption, firewall, patch level, etc.). The Linux EPA client (`libepalib.so`) does not implement these — it hardcodes `return 2` ("not performed") for every non-`citrix` vendor, causing **all Linux devices** to be denied regardless of configuration.

## How it works

The bypass uses `LD_PRELOAD` to interpose the `evaluate_scan` function exported by `libepalib.so`. The override returns `0` (pass) for every scan, so the EPA result string reports all checks as compliant.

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

Requires: `gcc`, Citrix Workspace with EPA client (`nsepa` package) already installed.

## Uninstall

```bash
sudo bash uninstall.sh
```

## Tested on

- Kali Linux 6.17.10 (x86_64)
- Citrix Workspace 26.08 (`icaclient` 26.08.0.225)
- EPA client `nsepa` 26.8.2
- `libepalib.so` with symbol table intact

## Files

```
src/epa_override.c   — LD_PRELOAD override (4 lines of C)
install.sh           — Build + install bypass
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
