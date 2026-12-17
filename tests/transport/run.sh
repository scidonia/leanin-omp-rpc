#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
lake --dir ../.. build
lake build transport_check
lake build fake_child
lake build fake_wrapper
fake_child="$PWD/.lake/build/bin/fake_child"
fake_wrapper="$PWD/.lake/build/bin/fake_wrapper"
if ! omp_path="$(command -v omp)"; then
	# No omp on PATH (e.g. CI): pass the check's skip-live flag; it runs the
	# fake-child scenarios and omits TX9. The skip is stated, never silent.
	echo "transport: live handshake skipped (omp not found)"
	omp_path="--skip-live"
fi
timeout 120 lake exe transport_check "$fake_child" "$fake_wrapper" "$omp_path"
