#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

GATE_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$GATE_DIR/../.." && pwd)"
cd "$REPO_ROOT"

run_gate() {
  local run area
  if ! lake build; then
    echo "gate: build failed: lake build" >&2
    return 1
  fi
  for run in tests/*/run.sh; do
    [ -e "$run" ] || continue
    area="${run#tests/}"
    area="${area%/run.sh}"
    if [ "$area" = "gate" ]; then
      continue
    fi
    if ! "$run"; then
      echo "gate: failing area: $area" >&2
      return 1
    fi
  done
  return 0
}

copy_tree() {
  local dest="$1"
  mkdir -p "$dest"
  tar -C "$REPO_ROOT" --exclude=./.git --exclude=./.lake --exclude=./tests/wire/.lake -cf - . | tar -C "$dest" -xf -
}

self_check() {
  local clean fail control_out fail_out
  WORK_BASE="$(mktemp -d "${TMPDIR:-/tmp}/omp-rpc-gate-check.XXXXXX")"
  trap 'rm -rf "$WORK_BASE"' EXIT
  case "$WORK_BASE" in
  "$REPO_ROOT"/*)
    echo "gate self-check: work directory inside repository: $WORK_BASE" >&2
    return 1
    ;;
  esac

  clean="$WORK_BASE/clean"
  fail="$WORK_BASE/fail"
  copy_tree "$clean"
  copy_tree "$fail"

  echo "gate self-check: unchanged-tree control"
  control_out="$WORK_BASE/control.out"
  if ! (cd "$clean" && OMP_RPC_GATE_SELF_CHECK=0 tests/gate/run.sh) >"$control_out" 2>&1; then
    cat "$control_out"
    echo "gate self-check: control failed on the unchanged tree" >&2
    return 1
  fi
  echo "gate self-check: unchanged-tree control passed"

  mkdir -p "$fail/tests/zzfail"
  cat >"$fail/tests/zzfail/run.sh" <<'EOF'
#!/usr/bin/env bash
echo "zzfail: injected failure marker"
exit 1
EOF
  chmod +x "$fail/tests/zzfail/run.sh"

  fail_out="$WORK_BASE/zzfail.out"
  if (cd "$fail" && OMP_RPC_GATE_SELF_CHECK=0 tests/gate/run.sh) >"$fail_out" 2>&1; then
    cat "$fail_out"
    echo "gate self-check: gate exited zero with failing area zzfail" >&2
    return 1
  fi
  if ! grep -q 'zzfail' "$fail_out"; then
    cat "$fail_out"
    echo "gate self-check: gate output did not name failing area zzfail" >&2
    return 1
  fi
  if ! grep -q 'zzfail: injected failure marker' "$fail_out"; then
    cat "$fail_out"
    echo "gate self-check: injected area zzfail did not run" >&2
    return 1
  fi
  grep -E 'zzfail: injected failure marker|gate: failing area: zzfail' "$fail_out"
  echo "gate self-check: ok (failing area zzfail refused, unchanged tree passed)"
}

run_gate
if [ "${OMP_RPC_GATE_SELF_CHECK:-1}" != "0" ]; then
  self_check
fi
