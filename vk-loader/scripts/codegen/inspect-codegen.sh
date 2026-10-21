#!/usr/bin/env bash
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd)/common.sh"
audit_target="${VK_LOADER_CODEGEN_TARGET_DIR:-$loader_test_root/codegen/build}"
artifact_dir="$audit_target/release/deps"
platform="$(uname -s)"
default_rustflags=-Zemit-stack-sizes
[[ "$platform" != Darwin ]] || default_rustflags=

# `emit-stack-sizes` is a rustc diagnostic flag. RUSTC_BOOTSTRAP is confined
# to this non-shipping audit build; ordinary builds remain stable-only.
RUSTC_BOOTSTRAP=1 \
  CARGO_TARGET_DIR="$audit_target" \
  RUSTFLAGS="${VK_LOADER_CODEGEN_RUSTFLAGS:-$default_rustflags}" \
  cargo rustc \
    --manifest-path "$repo_root/Cargo.toml" \
    --release \
    -p vk-loader \
    --lib \
    -- \
    --emit=obj,llvm-ir,asm

object="$artifact_dir/vulkan.o"
llvm_ir="$artifact_dir/vulkan.ll"
stack_report="$audit_target/stack-sizes.txt"
assembly_report="$audit_target/hot-paths.asm"
symbol_report="$audit_target/symbols.txt"

if [[ "$platform" == Darwin ]]; then
  echo "Stack-size sections are unavailable for Mach-O" >"$stack_report"
  llvm-nm --defined-only "$object" >"$symbol_report"
else
  llvm-readelf --stack-sizes "$object" >"$stack_report"
  llvm-nm -S --size-sort "$object" >"$symbol_report"
fi
command_lookup_symbol="$(
  llvm-nm --defined-only "$object" |
    awk '$3 ~ /command_lookup$/ && symbol == "" { symbol = $3 } END { print symbol }'
)"
focused_symbols="vkGetInstanceProcAddr,vkGetDeviceProcAddr,vkCreateInstance,vkDestroyInstance,vkEnumeratePhysicalDevices,vkGetPhysicalDeviceProperties,vkCreateDevice,vkDestroyDevice"
[[ "$platform" != Darwin ]] || focused_symbols="_$(printf '%s' "$focused_symbols" | sed 's/,/,_/g')"
if [[ -n "$command_lookup_symbol" ]]; then
  focused_symbols+=",$command_lookup_symbol"
fi
objdump_args=(--disassemble-symbols="$focused_symbols")
case "$(uname -m)" in
  x86_64 | i?86) objdump_args+=(--x86-asm-syntax=intel) ;;
esac
llvm-objdump "${objdump_args[@]}" "$object" >"$assembly_report"
llvm-objdump --disassemble "$object" >"$audit_target/full.asm"

echo "Focused frame sizes:"
if [[ "$platform" == Darwin ]]; then
  cat "$stack_report"
else
  rg 'vk(GetInstanceProcAddr|GetDeviceProcAddr|CreateInstance|DestroyInstance|EnumeratePhysicalDevices|GetPhysicalDeviceProperties|CreateDevice|DestroyDevice)$|command_lookup$' "$stack_report"
fi
echo
echo "Generated lookup and availability symbol sizes:"
cat "$symbol_report" | \
  rg 'EXTENSION_NAMES|COMMAND_(NAMES|TABLE|DISPLACEMENTS|CORE_LEVELS|(INSTANCE|DEVICE)_EXTENSION_(IDS|RANGES))|command_lookup$'
echo
echo "Largest frames in vk-loader object:"
[[ "$platform" == Darwin ]] || sed -n '/^Stack Sizes:/,$p' "$stack_report" | tail -n +3 | sort -nr -k1,1 | sed -n '1,20p'
echo
echo "LLVM IR: $llvm_ir"
echo "Focused assembly: $assembly_report"
echo "Full assembly: $audit_target/full.asm"
echo "Compiler assembly: $artifact_dir/vulkan.s"
echo "All frame sizes: $stack_report"
