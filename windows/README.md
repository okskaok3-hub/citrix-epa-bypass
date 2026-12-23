# Windows bypass (nsepa 26.7.1.15 x64)

Unlike the Linux client, the Windows EPA client **does** implement the `opswat` / `epafactory` scans natively. The posture evaluation is still performed client-side inside `nsepa.exe`, so the bypass patches the in-memory scan evaluator instead of relying on an unimplemented-vendor hole.

## How it works

`nsepa.exe` is a COM local server (`nsepacom.nsepaclass`, CLSID `{69B69991-62EC-4B51-9E72-8FC664BEC7DB}`). `EpaLauncher.exe` activates it through COM, and `nsepa.exe` runs in the user's context.

`epa_watch.exe` polls for `nsepa.exe` and injects `epa_hook.dll` (`CreateRemoteThread` + `LoadLibraryW`). The DLL patches, in memory only:

| Function | RVA | Patch | Effect |
|---|---|---|---|
| `scan()` | `0x518D0` | `31 C0 C3` (`xor eax,eax; ret`) | every method returns pass (`0`) |
| `epaLibScan()` (optional) | `0x31090` | `B8 02 00 00 00 C3` (`mov eax,2; ret`) | forces pass status `2`; covers the `device-cert` path |

`scan()` is the Windows equivalent of the Linux `evaluate_EPA` interposition: it parses the gateway's CSEC scan expression, builds per-method check objects, and returns `0` only if all methods pass. `epaLibScan()` wraps it and maps `0` → status `2` (pass), failure → `0x7d4` (2004).

The `epaLibScan` patch is **off by default** so the engine still initializes normally and the device-certificate path is only touched when requested. To enable it:

```powershell
New-Item -ItemType File "$env:TEMP\epa_hook_full.txt"
```

## Usage

```powershell
cd windows
.\epa_watch.exe
```

Start the watcher **before** logging in to the Citrix Gateway. When the browser triggers EPA, COM starts `nsepa.exe`; the watcher injects `epa_hook.dll` before the scan runs. Keep it running for repeated logins (`Ctrl+C` to stop).

Check the hook log:

```powershell
Get-Content "$env:TEMP\epa_hook.log"
```

Expected:

```
nsepa.exe attached: base=0x... pid=...
scan() @0x518d0 -> exit 0: PATCHED (checks forced pass)
default mode: epaLibScan untouched (create %TEMP%\epa_hook_full.txt to force it)
```

No administrator rights are required as long as Citrix runs as the same user (if injection fails with access denied, run the watcher elevated). Installed files are never modified.

Options:

```
epa_watch.exe [--name nsepa.exe] [--dll path\to\epa_hook.dll]
              [--poll-ms 5] [--timeout SECONDS] [--once]
```

## Build

Requires an x64 Rust MSVC toolchain (`rustc`):

```bat
build.bat
```

Or manually:

```bat
rustc --edition 2021 --crate-type cdylib -O -C panic=abort -C debuginfo=0 epa_hook.rs -o epa_hook.dll
rustc --edition 2021 -O -C panic=abort -C debuginfo=0 epa_watch.rs -o epa_watch.exe
```

Prebuilt x64 binaries are checked in next to the sources.

## Protocol / component notes

Observed pre-auth flow on a Windows EPA 26.7.1.15 client:

```
EpaLauncher (CitrixNG:// / citrixdeviceposture://) --COM--> nsepa.exe
nsepa.exe: GET /getCookies -> GET /vpn/pluginlist.xml -> GET /epatype
           -> GET /epaq (CSEC) -> evaluate scan() -> GET /epas
           -> POST /pluginResults {"type":"Passed"}
```

- The gateway sends the encrypted `CSEC`/`CSEC_OPTS` scan expression in the `/epaq` response.
- `nsepa.exe` decrypts it, evaluates it via the statically linked engine (`initEPAlib` registers pointers at `0x45cc70`, first entry = `scan`), and sends the encrypted CSEC result in the `/epas` request.
- `ns_parse_epareport` (`0x4bfe8`) treats a report starting with `1:` as passed; `postEPAData` (`0x4e948`) then POSTs `{"type":"Passed"}` to `/pluginResults`.
- OPSWAT libs (`epaPackage\libwaapi.dll`) and the gateway's `EPAFactory.dll` are signature-checked; `nsepa.exe` itself is not self-verified, which is why the in-memory hook works.

## Limitations

- Offsets and byte patterns are specific to **nsepa.exe 26.7.1.15 x64**. Newer builds are refused safely (the byte guard logs `byte mismatch`); the offsets must be re-derived.
- **ARM64 Windows 11**: a native ARM64 `nsepa.exe` has different RVAs/opcodes; this x64 hook does not apply.
- Only the pre-auth `nsepa.exe` path is hooked. Continuous posture / EPAv2 paths using `epaPackage\epaHelper.dll` or `epaLibrary.dll` are not patched.
- The patch only changes what the local client evaluates. The gateway still decides the session based on the CSEC result it receives.

## Disclaimer

For authorized security testing and research only.
