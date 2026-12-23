@echo off
rem Build epa_hook.dll and epa_watch.exe (requires Rust MSVC toolchain)
cd /d "%~dp0"
rustc --edition 2021 --crate-type cdylib -O -C panic=abort -C debuginfo=0 epa_hook.rs -o epa_hook.dll || exit /b 1
rustc --edition 2021 -O -C panic=abort -C debuginfo=0 epa_watch.rs -o epa_watch.exe || exit /b 1
echo Built: epa_hook.dll, epa_watch.exe
