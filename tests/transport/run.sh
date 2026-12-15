#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
lake --dir ../.. build
lake build transport_check
lake build fake_child
fake_child="$PWD/.lake/build/bin/fake_child"
if ! omp_path="$(command -v omp)"; then
  echo "FAIL setup: live omp handshake check cannot run: 'omp' is not on PATH" >&2
  exit 2
fi
timeout 120 lake exe transport_check "$fake_child" "$omp_path"
