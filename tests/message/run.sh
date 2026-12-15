#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
lake --dir ../.. build
lake build message_check
lake exe message_check
