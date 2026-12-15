#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
lake --dir ../.. build
lake build transport_check
lake exe transport_check
