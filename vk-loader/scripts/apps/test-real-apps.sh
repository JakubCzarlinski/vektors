#!/usr/bin/env bash
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd)/common.sh"
frames="${VK_LOADER_SMOKE_FRAMES:-120}"
timeout_seconds="${VK_LOADER_SMOKE_TIMEOUT:-30}"

require_tools cargo vulkaninfo

loader="$(resolve_rust_loader "${VK_LOADER_LIBRARY:-}" release)"
require_files "$loader"

smoke_dir="$(test_scratch_dir apps/smoke)"
if [[ "$(uname -s)" == Darwin ]]; then
  library_name=libvulkan.dylib
else
  library_name=libvulkan.so.1
fi
ln -s "$loader" "$smoke_dir/$library_name"
cleanup() {
  unlink "$smoke_dir/$library_name"
  rmdir "$smoke_dir"
}
trap cleanup EXIT

if [[ "$(uname -s)" == Darwin ]]; then
  export DYLD_LIBRARY_PATH="$smoke_dir${DYLD_LIBRARY_PATH:+:$DYLD_LIBRARY_PATH}"
else
  export LD_LIBRARY_PATH="$smoke_dir${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
fi

echo "vulkaninfo"
vulkaninfo --summary >/dev/null
vulkaninfo >/dev/null 2>&1

if [[ "$(uname -s)" == Darwin ]]; then
  require_tools cc
  output_dir="${VK_LOADER_SMOKE_OUTPUT_DIR:-$loader_test_root/apps/macos}"
  mkdir -p "$output_dir"
  # Verify the application used our loader rather than a separately installed one.
  DYLD_PRINT_LIBRARIES=1 vulkaninfo --summary >"$output_dir/vulkaninfo.log" 2>&1
  if ! grep -F "$loader" "$output_dir/vulkaninfo.log" >/dev/null; then
    echo "vulkaninfo did not load the requested loader (log: $output_dir/vulkaninfo.log)" >&2
    exit 1
  fi
  headers="${VK_LOADER_VULKAN_INCLUDE_DIR:-$upstream_dir/external/Debug/64/Vulkan-Headers/include}"
  cc -std=c11 -Wall -Wextra -Werror -I"$headers" \
    "$repo_root/vk-loader/tests/portability_instance_contract.c" \
    -o "$output_dir/portability-instance-contract"
  "$output_dir/portability-instance-contract" "$loader"
  echo "macOS Vulkan queries and portability instance creation passed; presentation demos skipped"
  exit 0
fi

backends=()
if [[ -n "${WAYLAND_DISPLAY:-}" ]]; then
  backends+=(wayland)
fi
if [[ -n "${DISPLAY:-}" ]]; then
  backends+=(xcb xlib)
fi
if ((${#backends[@]} == 0)); then
  echo "no Wayland or X11 display is available; presentation demos skipped"
  exit 0
fi

require_tools vkcube timeout

for backend in "${backends[@]}"; do
  echo "vkcube ($backend, $frames frames)"
  timeout "${timeout_seconds}s" \
    vkcube --wsi "$backend" --c "$frames" --suppress_popups
done

if [[ -n "${WAYLAND_DISPLAY:-}" ]] && command -v vkcubepp >/dev/null; then
  echo "vkcubepp (wayland, $frames frames)"
  timeout "${timeout_seconds}s" \
    vkcubepp --wsi wayland --c "$frames" --suppress_popups
fi

if find /usr/share/vulkan/explicit_layer.d /etc/vulkan/explicit_layer.d \
  -maxdepth 1 -type f -name '*validation*.json' -print -quit 2>/dev/null | grep -q .; then
  echo "vkcube + validation (${backends[0]}, $frames frames)"
  timeout "${timeout_seconds}s" \
    vkcube --wsi "${backends[0]}" --validate --c "$frames" --suppress_popups
fi

if [[ -n "${DISPLAY:-}" ]] && command -v vkgears >/dev/null; then
  echo "vkgears (5 second liveness bound)"
  set +e
  timeout 5s vkgears >/dev/null 2>&1
  gears_status=$?
  set -e
  if [[ "$gears_status" -ne 124 ]]; then
    echo "vkgears exited unexpectedly with status $gears_status" >&2
    exit "$gears_status"
  fi
fi

echo "real-application smoke tests passed"
