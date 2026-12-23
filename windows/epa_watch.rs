// epa_watch.rs — waits for nsepa.exe and injects epa_hook.dll (same-user, no admin needed)
//
// Usage:
//   epa_watch.exe [--name nsepa.exe] [--dll path\to\epa_hook.dll]
//                 [--poll-ms 5] [--timeout SECONDS] [--once]
//
// Start it before logging in to Citrix Gateway; keep it running for repeated logins.
// Build:
//   rustc --edition 2021 -O -C panic=abort epa_watch.rs -o epa_watch.exe

#![allow(non_snake_case, non_camel_case_types)]

use std::collections::{HashMap, HashSet};
use std::ffi::c_void;
use std::path::PathBuf;
use std::time::{Duration, Instant};

type HANDLE = *mut c_void;
type BOOL = i32;
type DWORD = u32;
type SIZE_T = usize;
type LPVOID = *mut c_void;
type LPCVOID = *const c_void;

const TH32CS_SNAPPROCESS: DWORD = 0x0000_0002;
const PROCESS_CREATE_THREAD: DWORD = 0x0002;
const PROCESS_VM_OPERATION: DWORD = 0x0008;
const PROCESS_VM_READ: DWORD = 0x0010;
const PROCESS_VM_WRITE: DWORD = 0x0020;
const PROCESS_QUERY_INFORMATION: DWORD = 0x0400;
const MEM_COMMIT: DWORD = 0x0000_1000;
const MEM_RESERVE: DWORD = 0x0000_2000;
const MEM_RELEASE: DWORD = 0x0000_8000;
const PAGE_READWRITE: DWORD = 0x04;
const HIGH_PRIORITY_CLASS: DWORD = 0x0000_0080;
const WAIT_OBJECT_0: DWORD = 0;
const INVALID_HANDLE_VALUE: HANDLE = -1isize as HANDLE;

#[repr(C)]
struct PROCESSENTRY32W {
    dwSize: DWORD,
    cntUsage: DWORD,
    th32ProcessID: DWORD,
    th32DefaultHeapID: usize,
    th32ModuleID: DWORD,
    cntThreads: DWORD,
    th32ParentProcessID: DWORD,
    pcPriClassBase: i32,
    dwFlags: DWORD,
    szExeFile: [u16; 260],
}

#[link(name = "kernel32")]
extern "system" {
    fn CreateToolhelp32Snapshot(dwFlags: DWORD, th32ProcessID: DWORD) -> HANDLE;
    fn Process32FirstW(hSnapshot: HANDLE, lppe: *mut PROCESSENTRY32W) -> BOOL;
    fn Process32NextW(hSnapshot: HANDLE, lppe: *mut PROCESSENTRY32W) -> BOOL;
    fn OpenProcess(dwDesiredAccess: DWORD, bInheritHandle: BOOL, dwProcessId: DWORD) -> HANDLE;
    fn VirtualAllocEx(
        hProcess: HANDLE,
        lpAddress: LPVOID,
        dwSize: SIZE_T,
        flAllocationType: DWORD,
        flProtect: DWORD,
    ) -> LPVOID;
    fn VirtualFreeEx(
        hProcess: HANDLE,
        lpAddress: LPVOID,
        dwSize: SIZE_T,
        dwFreeType: DWORD,
    ) -> BOOL;
    fn WriteProcessMemory(
        hProcess: HANDLE,
        lpBaseAddress: LPVOID,
        lpBuffer: LPCVOID,
        nSize: SIZE_T,
        lpNumberOfBytesWritten: *mut SIZE_T,
    ) -> BOOL;
    fn GetModuleHandleW(lpModuleName: *const u16) -> *mut c_void;
    fn GetProcAddress(hModule: *mut c_void, lpProcName: *const u8) -> *mut c_void;
    fn CreateRemoteThread(
        hProcess: HANDLE,
        lpThreadAttributes: *mut c_void,
        dwStackSize: SIZE_T,
        lpStartAddress: *mut c_void,
        lpParameter: LPVOID,
        dwCreationFlags: DWORD,
        lpThreadId: *mut DWORD,
    ) -> HANDLE;
    fn WaitForSingleObject(hHandle: HANDLE, dwMilliseconds: DWORD) -> DWORD;
    fn GetExitCodeThread(hThread: HANDLE, lpExitCode: *mut DWORD) -> BOOL;
    fn CloseHandle(hObject: HANDLE) -> BOOL;
    fn GetLastError() -> DWORD;
    fn SetPriorityClass(hProcess: HANDLE, dwPriorityClass: DWORD) -> BOOL;
    fn GetCurrentProcess() -> HANDLE;
}

fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(std::iter::once(0)).collect()
}

unsafe fn find_pids(target_name: &str) -> Vec<u32> {
    let mut out = Vec::new();
    let snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if snap == INVALID_HANDLE_VALUE || snap.is_null() {
        return out;
    }
    let mut pe: PROCESSENTRY32W = std::mem::zeroed();
    pe.dwSize = std::mem::size_of::<PROCESSENTRY32W>() as DWORD;
    if Process32FirstW(snap, &mut pe) != 0 {
        loop {
            let n = pe.szExeFile.iter().position(|&c| c == 0).unwrap_or(260);
            if let Ok(s) = String::from_utf16(&pe.szExeFile[..n]) {
                if s.eq_ignore_ascii_case(target_name) {
                    out.push(pe.th32ProcessID);
                }
            }
            if Process32NextW(snap, &mut pe) == 0 {
                break;
            }
        }
    }
    CloseHandle(snap);
    out
}

unsafe fn inject(pid: u32, dll_wide: &[u16]) -> Result<DWORD, String> {
    let access = PROCESS_CREATE_THREAD
        | PROCESS_VM_OPERATION
        | PROCESS_VM_WRITE
        | PROCESS_VM_READ
        | PROCESS_QUERY_INFORMATION;
    let h = OpenProcess(access, 0, pid);
    if h.is_null() {
        return Err(format!("OpenProcess({pid}) failed: {}", GetLastError()));
    }

    let bytes = dll_wide.len() * 2;
    let remote = VirtualAllocEx(h, std::ptr::null_mut(), bytes, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
    if remote.is_null() {
        let e = GetLastError();
        CloseHandle(h);
        return Err(format!("VirtualAllocEx failed: {e}"));
    }

    let mut written: SIZE_T = 0;
    if WriteProcessMemory(
        h,
        remote,
        dll_wide.as_ptr() as LPCVOID,
        bytes,
        &mut written,
    ) == 0
        || written != bytes
    {
        let e = GetLastError();
        VirtualFreeEx(h, remote, 0, MEM_RELEASE);
        CloseHandle(h);
        return Err(format!("WriteProcessMemory failed: {e}"));
    }

    let k32 = GetModuleHandleW(wide("kernel32.dll").as_ptr());
    let load_lib = GetProcAddress(k32, b"LoadLibraryW\0".as_ptr());
    if load_lib.is_null() {
        VirtualFreeEx(h, remote, 0, MEM_RELEASE);
        CloseHandle(h);
        return Err("GetProcAddress(LoadLibraryW) failed".to_string());
    }

    let mut tid: DWORD = 0;
    let th = CreateRemoteThread(
        h,
        std::ptr::null_mut(),
        0,
        load_lib,
        remote as LPVOID,
        0,
        &mut tid,
    );
    if th.is_null() {
        let e = GetLastError();
        VirtualFreeEx(h, remote, 0, MEM_RELEASE);
        CloseHandle(h);
        return Err(format!("CreateRemoteThread failed: {e} (run elevated?)"));
    }

    let wait = WaitForSingleObject(th, 10_000);
    let mut exit_code: DWORD = 0;
    GetExitCodeThread(th, &mut exit_code);

    CloseHandle(th);
    VirtualFreeEx(h, remote, 0, MEM_RELEASE);
    CloseHandle(h);

    if wait != WAIT_OBJECT_0 {
        return Err(format!("injection thread wait timed out ({}ms)", 10_000));
    }
    if exit_code == 0 {
        return Err(format!(
            "LoadLibraryW returned NULL in target (DllMain failed or DLL rejected)"
        ));
    }
    Ok(exit_code)
}

fn usage() {
    eprintln!(
        "Usage: epa_watch.exe [--name nsepa.exe] [--dll <path>] [--poll-ms 5] [--timeout SECONDS] [--once]\n\
         \n\
         Watches for the target process and injects epa_hook.dll into it.\n\
         Defaults: --name nsepa.exe, --dll epa_hook.dll next to this exe, --poll-ms 5."
    );
}

fn main() {
    let mut target = String::from("nsepa.exe");
    let mut dll_arg: Option<PathBuf> = None;
    let mut poll_ms: u64 = 5;
    let mut timeout_secs: Option<u64> = None;
    let mut once = false;

    let mut args = std::env::args().skip(1);
    while let Some(a) = args.next() {
        match a.as_str() {
            "--name" => target = args.next().unwrap_or_default(),
            "--dll" => dll_arg = args.next().map(PathBuf::from),
            "--poll-ms" => poll_ms = args.next().and_then(|s| s.parse().ok()).unwrap_or(5),
            "--timeout" => timeout_secs = args.next().and_then(|s| s.parse().ok()),
            "--once" => once = true,
            "-h" | "--help" => {
                usage();
                return;
            }
            other => {
                eprintln!("unknown argument: {other}");
                usage();
                std::process::exit(2);
            }
        }
    }

    // If --name includes a path, compare on basename only.
    if let Some(b) = PathBuf::from(&target).file_name().and_then(|s| s.to_str()) {
        target = b.to_string();
    }

    let dll_path = match dll_arg {
        Some(p) => p,
        None => {
            let exe = std::env::current_exe().unwrap_or_else(|_| PathBuf::from("epa_watch.exe"));
            exe.parent()
                .unwrap_or_else(|| std::path::Path::new("."))
                .join("epa_hook.dll")
        }
    };
    let dll_path = match std::fs::canonicalize(&dll_path) {
        Ok(p) => p,
        Err(e) => {
            eprintln!("error: cannot resolve DLL '{}': {e}", dll_path.display());
            std::process::exit(1);
        }
    };
    let dll_str = dll_path.to_string_lossy().to_string();
    let dll_wide = wide(&dll_str);

    unsafe {
        SetPriorityClass(GetCurrentProcess(), HIGH_PRIORITY_CLASS);
    }

    println!(
        "epa_watch: target='{}', dll='{}', poll={}ms, timeout={}",
        target,
        dll_str,
        poll_ms,
        timeout_secs.map(|v| format!("{v}s")).unwrap_or_else(|| "none".to_string())
    );
    println!("Waiting for process (start this before opening the Citrix login page)...");

    let started = Instant::now();
    let mut injected: HashSet<u32> = HashSet::new();
    let mut failed: HashMap<u32, String> = HashMap::new();

    loop {
        if let Some(t) = timeout_secs {
            if started.elapsed() >= Duration::from_secs(t) {
                println!("timeout after {}s, exiting", t);
                std::process::exit(if injected.is_empty() { 3 } else { 0 });
            }
        }

        let pids = unsafe { find_pids(&target) };
        let present: HashSet<u32> = pids.iter().copied().collect();
        injected.retain(|p| present.contains(p));
        failed.retain(|p, _| present.contains(p));

        for pid in pids {
            if injected.contains(&pid) || failed.contains_key(&pid) {
                continue;
            }
            let elapsed = started.elapsed().as_millis();
            match unsafe { inject(pid, &dll_wide) } {
                Ok(code) => {
                    println!(
                        "[{:>6}ms] injected pid {pid} (dll loaded, LoadLibraryW -> 0x{:x})",
                        elapsed, code
                    );
                    injected.insert(pid);
                    if once {
                        std::thread::sleep(Duration::from_millis(200));
                        std::process::exit(0);
                    }
                }
                Err(e) => {
                    eprintln!("[{:>6}ms] pid {pid} injection failed: {e}", elapsed);
                    failed.insert(pid, e);
                    if once {
                        std::thread::sleep(Duration::from_millis(200));
                        std::process::exit(4);
                    }
                }
            }
        }

        std::thread::sleep(Duration::from_millis(poll_ms.max(1)));
    }
}
