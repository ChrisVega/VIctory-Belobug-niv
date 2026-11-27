#!/usr/bin/env bash
# Type-checks (and lints) the Windows build from Linux, so changes to
# Windows-only code can be checked without a Windows PC. Nothing is linked
# or run: that still needs Windows.
#   scripts/check-windows.sh           cargo check, every crate and target
#   scripts/check-windows.sh clippy    clippy as CI runs it (-D warnings)
# Needs: the pinned toolchain with the x86_64-pc-windows-msvc target
# (rust-toolchain.toml) and clang-cl + llvm-lib for the C parts of blake3.
set -euo pipefail
cd "$(dirname "$0")/.."

cc=$(command -v clang-cl || ls /usr/bin/clang-cl-* 2>/dev/null | sort -V | tail -1 || true)
[ -n "$cc" ] || { echo "clang-cl not found (apt install clang lld llvm)"; exit 1; }
export CC_x86_64_pc_windows_msvc="$cc"
export AR_x86_64_pc_windows_msvc=llvm-lib
export CFLAGS_x86_64_pc_windows_msvc="--target=x86_64-pc-windows-msvc"

target=--target=x86_64-pc-windows-msvc
if [ "${1:-}" = clippy ]; then
    cargo clippy --workspace --all-targets --locked "$target" -- -D warnings
    cargo clippy --workspace --all-targets --all-features --locked "$target" -- -D warnings
else
    cargo check --workspace --all-targets --locked "$target"
    cargo check --workspace --all-targets --all-features --locked "$target"
fi
