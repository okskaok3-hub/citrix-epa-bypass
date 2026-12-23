// epa_hook.rs — injected into nsepa.exe (Citrix Secure Access Endpoint Analysis 26.7.1.15 x64)
// Patches the local EPA scan evaluator so every posture check reports "passed".
//
// Targets (RVA from nsepa.exe image base):
//   0x518D0  scan(const char*)      -> return 0 (all methods passed)
//   0x31090  epaLibScan(...)        -> return 2 (EPA pass status; covers device-cert path)
//
// Default: patch only scan() (engine still initializes normally, matching this gateway's
// device-cert-absent config). To also force epaLibScan() to return pass status 2 (covers
// device-cert checks), create %TEMP%\epa_hook_full.txt or set EPA_HOOK_FULL=1.
// Build:
//   rustc --edition 2021 --crate-type cdylib -O -C panic=abort epa_hook.rs -o epa_hook.dll

#![allow(non_snake_case, non_camel_case_types)]

use std::ffi::c_void;
use std::fs::OpenOptions;
use std::io::Write;
use std::path::PathBuf;
use std::time::{SystemTime, UNIX_EPOCH};

type BOOL = i32;
type DWORD = u32;
type SIZE_T = usize;

const PAGE_EXECUTE_READWRITE: DWORD = 0x40;
const DLL_PROCESS_ATTACH: u32 = 1;

// nsepa.exe 26.7.1.15 x64
const SCAN_RVA: usize = 0x518D0;
const SCAN_EXPECT: &[u8] = &[
    0x40, 0x53, 0x56, 0x41, 0x56, 0x41, 0x57, 0x48, 0x81, 0xEC, 0x98, 0x00, 0x00, 0x00,
];
const SCAN_PATCH: &[u8] = &[0x31, 0xC0, 0xC3]; // xor eax,eax ; ret

const EPA_LIB_SCAN_RVA: usize = 0x31090;
const EPA_LIB_SCAN_EXPECT: &[u8] = &[
    0x40, 0x53, 0x48, 0x83, 0xEC, 0x30, 0x48, 0x8B, 0xD9,
];
const EPA_LIB_SCAN_PATCH: &[u8] = &[0xB8, 0x02, 0x00, 0x00, 0x00, 0xC3]; // mov eax,2 ; ret

#[link(name = "kernel32")]
extern "system" {
    fn GetModuleHandleW(lpModuleName: *const u16) -> *mut c_void;
    fn VirtualProtect(
        lpAddress: *mut c_void,
        dwSize: SIZE_T,
        flNewProtect: DWORD,
        lpflOldProtect: *mut DWORD,
    ) -> BOOL;
    fn FlushInstructionCache(
        hProcess: *mut c_void,
        lpBaseAddress: *const c_void,
        dwSize: SIZE_T,
    ) -> BOOL;
    fn GetCurrentProcess() -> *mut c_void;
}

fn log_line(msg: &str) {
    let path = std::env::var_os("EPA_HOOK_LOG")
        .map(PathBuf::from)
        .unwrap_or_else(|| std::env::temp_dir().join("epa_hook.log"));
    if let Ok(mut f) = OpenOptions::new().create(true).append(true).open(&path) {
        let ts = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_secs())
            .unwrap_or(0);
        let _ = writeln!(f, "[{}][pid={}] {}", ts, std::process::id(), msg);
    }
}

/// Read OptionalHeader.SizeOfImage from the in-memory PE headers.
unsafe fn image_size(base: *mut u8) -> Option<usize> {
    if base.is_null() {
        return None;
    }
    let e_lfanew = (base.add(0x3C) as *const u32).read_unaligned() as usize;
    if e_lfanew < 0x40 || e_lfanew > 0x4000 {
        return None;
    }
    if (base.add(e_lfanew) as *const u32).read_unaligned() != 0x0000_4550 {
        return None;
    }
    let opt = e_lfanew + 4 + 20;
    let magic = (base.add(opt) as *const u16).read_unaligned();
    if magic != 0x20B {
        return None; // PE32+ only
    }
    let size_of_image = (base.add(opt + 0x38) as *const u32).read_unaligned() as usize;
    Some(size_of_image)
}

/// Patch `patch` into module `base` at `rva`, only if the bytes at `rva` match `expect`.
unsafe fn patch_rva(
    base: *mut u8,
    rva: usize,
    expect: &[u8],
    patch: &[u8],
) -> Result<(), String> {
    let img = image_size(base).ok_or_else(|| "cannot parse in-memory PE headers".to_string())?;
    if rva.checked_add(expect.len()).map_or(true, |end| end > img) {
        return Err(format!(
            "rva {rva:#x} outside image (SizeOfImage={img:#x})"
        ));
    }
    let ptr = base.add(rva);
    let cur = std::slice::from_raw_parts(ptr, expect.len());
    if cur == patch {
        return Ok(());
    }
    if cur != expect {
        return Err(format!(
            "byte mismatch at rva {rva:#x}: got {:02X?}, expected {:02X?}",
            &cur[..cur.len().min(8)],
            &expect[..expect.len().min(8)]
        ));
    }
    let mut old: DWORD = 0;
    if VirtualProtect(
        ptr as *mut c_void,
        patch.len(),
        PAGE_EXECUTE_READWRITE,
        &mut old,
    ) == 0
    {
        return Err(format!(
            "VirtualProtect failed at rva {rva:#x} (err={})",
            std::io::Error::last_os_error()
        ));
    }
    std::ptr::copy_nonoverlapping(patch.as_ptr(), ptr, patch.len());
    VirtualProtect(ptr as *mut c_void, patch.len(), old, &mut old);
    FlushInstructionCache(GetCurrentProcess(), ptr as *const c_void, patch.len());
    Ok(())
}

fn do_hook() {
    let exe = std::env::current_exe().unwrap_or_default();
    let name = exe
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("")
        .to_string();
    if !name.eq_ignore_ascii_case("nsepa.exe") {
        log_line(&format!(
            "skip: host process is '{name}', not nsepa.exe (dll untouched)"
        ));
        return;
    }

    let base = unsafe { GetModuleHandleW(std::ptr::null()) } as *mut u8;
    log_line(&format!(
        "nsepa.exe attached: base={:#x} pid={}",
        base as usize,
        std::process::id()
    ));

    match unsafe { patch_rva(base, SCAN_RVA, SCAN_EXPECT, SCAN_PATCH) } {
        Ok(()) => log_line("scan() @0x518d0 -> exit 0: PATCHED (checks forced pass)"),
        Err(e) => log_line(&format!("scan() @0x518d0 NOT patched: {e}")),
    }

    let full = std::env::var("EPA_HOOK_FULL")
        .map(|v| v == "1" || v.eq_ignore_ascii_case("true"))
        .unwrap_or(false)
        || std::env::temp_dir().join("epa_hook_full.txt").exists();
    if !full {
        log_line(
            "default mode: epaLibScan untouched (create %TEMP%\\epa_hook_full.txt to force it)",
        );
    } else {
        match unsafe {
            patch_rva(
                base,
                EPA_LIB_SCAN_RVA,
                EPA_LIB_SCAN_EXPECT,
                EPA_LIB_SCAN_PATCH,
            )
        } {
            Ok(()) => log_line(
                "epaLibScan() @0x31090 -> exit 2 PASS status: PATCHED (device-cert covered)",
            ),
            Err(e) => log_line(&format!("epaLibScan() @0x31090 NOT patched: {e}")),
        }
    }
}

#[no_mangle]
#[allow(improper_ctypes_definitions)]
pub extern "system" fn DllMain(_hinst: *mut c_void, reason: u32, _reserved: *mut c_void) -> BOOL {
    if reason == DLL_PROCESS_ATTACH {
        let _ = std::panic::catch_unwind(do_hook);
    }
    1
}
