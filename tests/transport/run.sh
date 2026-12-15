#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
lake --dir ../.. build
lake build transport_check
lake build fake_child
fake_child="$PWD/.lake/build/bin/fake_child"
lake exe transport_check "$fake_child"
