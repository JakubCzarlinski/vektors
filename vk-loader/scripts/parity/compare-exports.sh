#!/usr/bin/env bash
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd)/common.sh"
rust_library="$(rust_loader_library debug)"
upstream_library="$(upstream_loader_library)"

if [[ "$(uname -s)" != "Linux" && "$(uname -s)" != Darwin ]]; then
  echo "compare-exports.sh currently supports Linux and macOS builds" >&2
  exit 2
fi
ensure_upstream_tests test_regression "$upstream_library"
build_rust_loader debug >/dev/null

tmp_dir="$(test_scratch_dir parity/exports)"
trap 'rm -rf "$tmp_dir"' EXIT
exported_symbols() {
  if [[ "$(uname -s)" == Darwin ]]; then
    nm -gU "$1" | awk '$NF ~ /^_vk/ { sub(/^_/, "", $NF); print $NF }'
  else
    nm -D --defined-only "$1" | awk '$NF ~ /^vk/ { print $NF }'
  fi
}
exported_symbols "$upstream_library" | sort -u > "$tmp_dir/upstream"
exported_symbols "$rust_library" | sort -u > "$tmp_dir/rust"

missing="$tmp_dir/missing"
additional="$tmp_dir/additional"
comm -23 "$tmp_dir/upstream" "$tmp_dir/rust" > "$missing"
comm -13 "$tmp_dir/upstream" "$tmp_dir/rust" > "$additional"

echo "Vulkan symbols missing from the Rust loader:"
cat "$missing"
echo
echo "Additional Vulkan symbols exported by the Rust loader:"
cat "$additional"

if [[ -s "$missing" || -s "$additional" ]]; then
  exit 1
fi

echo
echo "Vulkan exports match the upstream loader"
