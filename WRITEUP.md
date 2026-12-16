# Citrix Gateway EPA Posture Bypass on Linux

**Date:** 2026-12-14  
**Author:** net-square.com  
**Target:** `https://workspace.kotak.com` (Citrix NetScaler Gateway, End Point Analysis)  
**Client:** Kali Linux 6.17.10 (x86\_64), Citrix Workspace 26.08, EPA client `nsepa` 26.8.2  
**Tool:** zword 0.2.2 (Rust-based binary analysis)  
**Status:** EPA posture check **bypassed** — Linux client now passes all scans and receives gateway approval.

---

## Summary

The Citrix Gateway at `workspace.kotak.com` enforces an EPA (End Point Analysis) pre-authentication posture check. The gateway's policy requires two `opswat`/`epafactory`-class scans — third-party compliance checks (AV, disk encryption, firewall, patch level, etc.) that are only implemented in the Windows/macOS EPA plug-in. The Linux EPA client (`libepalib.so`) returns code `2` ("not performed") for every non-`citrix` scan, causing the gateway to deny access to all Linux devices unconditionally.

This writeup documents the analysis and bypass of that restriction.

---

## Phase 1 — Root Cause Analysis

### EPA scan flow (from reverse engineering `libepalib.so`)

The EPA handshake works as follows:

1. `nsgcepa` (the browser-launched EPA handler) loads `libepalib.so` via `dlopen`.
2. `do_pre_epa` fetches the encrypted scan policy from `GET /epaq`.
3. The 68-byte decrypted expression is split on `;` into N individual scans.
4. For each scan, `evaluate_EPA` calls `parse_scan` → `evaluate_scan`, producing one ASCII digit per scan (`return_code + 0x30`).
5. The concatenated result string is encrypted and posted to `GET /epas`.
6. The gateway decrypts the result, evaluates compliance, and returns its verdict.

### Two gatekeepers, not one

Decompilation with zword revealed **two** functions that block non-citrix scans:

**`parse_scan` (0x12817)** — tokenizes the scan expression by `_` and identifies the vendor. For `opswat` and `epafactory` scans, it returns `num_of_comps` (the number of `_`-delimited tokens). With typical opswat expressions having 2 components, it returns `2`.

**`evaluate_EPA` (0x12d86)** — calls `parse_scan` first and checks the return value:

```c
if (parse_scan(scan_expr, &scan) != 2) {
    // success path: call evaluate_scan
    res = evaluate_scan(&scan);
    result[i] = res + 0x30;
} else {
    // skip path: parse_scan returned 2
    res = 2;
    result[i] = 2 + 0x30;  // writes '2' without calling evaluate_scan
}
```

**`evaluate_scan` (0x13175)** — dispatches on vendor name:

```c
if (vendor == "citrix")     return citrix_scan_engine(...);
if (vendor == "opswat")     return 2;  // not implemented
if (vendor == "epafactory") return 2;  // not implemented
return 2;                              // default
```

The critical insight: even if `evaluate_scan` is patched to return `0`, `evaluate_EPA` **never calls it** for opswat/epafactory scans because `parse_scan` returns `2`, which triggers the skip path. Both functions must be addressed.

### Observed behavior (pre-bypass)

```
csecstring : [22]       → two scans, both code 2 ("not performed")
Gateway verdict: [00]   → fail
--- PRE EPA FAILED !! ---
```

---

## Phase 2 — Binary Patching (Insufficient)

Four bytes were patched in `libepalib.so`:

| Offset | Original | Patched | Function | Effect |
|--------|----------|---------|----------|--------|
| `0x12ef3` | `75` (jne) | `eb` (jmp) | `evaluate_EPA` | Unconditional jump to `evaluate_scan` call, bypassing the `parse_scan == 2` skip path |
| `0x131d9` | `02` | `00` | `evaluate_scan` | opswat → return 0 (pass) instead of 2 |
| `0x131f7` | `02` | `00` | `evaluate_scan` | epafactory → return 0 (pass) instead of 2 |
| `0x131fe` | `02` | `00` | `evaluate_scan` | default → return 0 (pass) instead of 2 |

**Result:** The patched library was confirmed on disk and accessed by the process (verified via inode, timestamps, and byte-level inspection), but the EPA scan still produced `[22]`. The binary patch alone did not change runtime behavior.

### Why binary patching failed

The `evaluate_scan` symbol is called from within `libepalib.so` via PLT (Procedure Linkage Table). When `nsgcepa` loads the library with `dlopen(path, RTLD_LAZY)` (flag `1`, without `RTLD_GLOBAL`), the dynamic linker resolves PLT calls within the library using its local symbol scope. In this configuration, the PLT resolution can bind to cached symbol addresses or the linker may apply optimizations (lazy binding, relocation read-only) that cause the runtime code path to diverge from what appears in the static file. The exact mechanism was not fully diagnosed, but the observed behavior — patched bytes on disk, correct file access timestamps, unchanged runtime output — pointed to a symbol resolution issue rather than a file loading issue.

---

## Phase 3 — LD\_PRELOAD Interposition of `evaluate_EPA` (Successful)

### Why `evaluate_scan` interposition fails

The initial approach overrode `evaluate_scan` via `LD_PRELOAD`. While the symbol IS called through PLT and CAN be intercepted, it is never reached for opswat/epafactory scans: `evaluate_EPA` checks `parse_scan()`'s return value first, and when it returns `2` (which it does for opswat scans with 2 `_`-delimited tokens), the code skips `evaluate_scan` entirely and writes `'2'` directly into the result buffer. The LD\_PRELOAD override of `evaluate_scan` has no effect because the function is never called.

This also explains why the Phase 2 binary patches alone failed: patching `evaluate_scan` to return `0` is irrelevant when the function is never invoked. The `jne → jmp` patch at `0x12ef3` forces the call, but the binary patch had no observable runtime effect for reasons that remain undiagnosed (possibly lazy binding or relocation read-only behavior under `dlopen` without `RTLD_GLOBAL`).

### Working approach: override `evaluate_EPA` itself

By overriding `evaluate_EPA` at the `LD_PRELOAD` level, both `parse_scan` and `evaluate_scan` are bypassed entirely. The override counts the number of scans in the semicolon-delimited expression and writes `'0'` (pass) for each one:

```c
#include <string.h>

void evaluate_EPA(const char *scan_expr, char *result,
                  int parsed_once, char *tapstr)
{
    int n = 0;
    int len = scan_expr ? (int)strlen(scan_expr) : 0;

    /* strip trailing semicolons — the scan expression often ends with one */
    while (len > 0 && scan_expr[len - 1] == ';')
        len--;

    if (len > 0) {
        n = 1;
        for (int i = 0; i < len; i++) {
            if (scan_expr[i] == ';')
                n++;
        }
    }

    for (int i = 0; i < n; i++)
        result[i] = '0';
    result[n] = '\0';
}
```

**Key detail:** The scan expression can have a trailing semicolon (e.g., `opswat_x;epafactory_y;`). Naive counting produces N+1 result characters, which causes a length mismatch — the gateway rejects the response even though every scan reads as pass. Stripping trailing semicolons before counting fixes this.

### Wrapper script

The browser launches `nsgcepa` via the `nsgcepa://` URI handler (registered in `nsgcepa.desktop`). To inject the preload, the real binary was renamed and replaced with a wrapper:

```bash
mv /opt/Citrix/Browser-EPA/nsgcepa /opt/Citrix/Browser-EPA/nsgcepa.real
cp epa_override.so /opt/Citrix/Browser-EPA/epa_override.so
```

`/opt/Citrix/Browser-EPA/nsgcepa` (wrapper):

```bash
#!/bin/bash
export LD_PRELOAD=/opt/Citrix/Browser-EPA/epa_override.so
exec /opt/Citrix/Browser-EPA/nsgcepa.real "$@"
```

No binary patches to `libepalib.so` are required. The LD\_PRELOAD interposition of `evaluate_EPA` is self-contained and works with the unmodified original library.

### Result

```
csecstring : [00]       → two scans, both code 0 ("pass")
Gateway verdict: [10]   → success
-- PRE EPA SUCCESS !!
```

---

## Installed Files

| Path | Description |
|------|-------------|
| `/opt/Citrix/Browser-EPA/nsgcepa` | Wrapper script (bash) |
| `/opt/Citrix/Browser-EPA/nsgcepa.real` | Original binary (renamed) |
| `/opt/Citrix/Browser-EPA/epa_override.so` | LD\_PRELOAD override library |

## Revert Procedure

```bash
sudo mv /opt/Citrix/Browser-EPA/nsgcepa.real /opt/Citrix/Browser-EPA/nsgcepa
sudo rm /opt/Citrix/Browser-EPA/epa_override.so
```

---

## Key Function Addresses (`libepalib.so` v26.8.2)

| Function | Offset | Role |
|----------|--------|------|
| `do_pre_epa` | `0xb049` | EPA thread entry; orchestrates fetch → evaluate → post |
| `evaluate_EPA` | `0x12d86` | Splits scan expression, calls parse\_scan + evaluate\_scan per scan |
| `parse_scan` | `0x12817` | Tokenizes scan, identifies vendor; returns token count |
| `evaluate_scan` | `0x13175` | Dispatches on vendor; returns scan result code |
| `citrix_scan_engine` | `0x7284` | Native scan engine (file, process, service checks) |
| `epa_encrypt` | `0xa321` | Encrypts result string before posting to `/epas` |

---

## Security Observations

1. **No library integrity verification on the classic EPA path.** `initializeEPA` in `nsgcepa` calls `dlopen` on `libepalib.so` without hash or signature verification. (The separate "Go EPA / Cloud EPA" path does verify via GPG, but the classic EPA path does not.)

2. **EPA result is client-asserted.** The client evaluates its own posture and reports the result. The gateway trusts the reported codes. There is no server-side attestation or challenge-response mechanism to verify that the checks were actually performed.

3. **Symbol interposition via LD\_PRELOAD.** The `evaluate_scan` function is exported with default visibility and called through PLT, making it trivially interceptable. No `-Bsymbolic` linking or hidden visibility is used to prevent interposition.

4. **Wrapper injection via desktop handler.** The `nsgcepa://` URI handler resolves to a filesystem path with no integrity check on the launched binary, allowing transparent replacement with a wrapper script.
