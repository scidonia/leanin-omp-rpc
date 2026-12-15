#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
lake --dir ../.. build
lake build converse_check
lake exe converse_check
