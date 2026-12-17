#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
lake --dir ../.. build
lake build spawn_check
lake exe spawn_check
lake build spawn_plan_check
lake exe spawn_plan_check
