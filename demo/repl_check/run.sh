#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
demo_dir="$(cd "$script_dir/.." && pwd)"
root_dir="$(cd "$demo_dir/.." && pwd)"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fail() {
  local id="$1"
  local detail="$2"
  printf 'FAIL %s %s\n' "$id" "$detail"
  exit 1
}

# Build the demo package's default targets (session_demo and repl). Inside the flake dev
# shell lake is already on PATH; outside it, re-enter the flake for the same toolchain.
if command -v lake >/dev/null 2>&1; then
  build_cmd=(lake build)
else
  build_cmd=(nix develop "path:$root_dir" -c lake build)
fi
build_log="$tmp/build.log"
if ! (cd "$demo_dir" && "${build_cmd[@]}") > "$build_log" 2>&1; then
  cat "$build_log"
  fail build "lake build failed"
fi

repl_bin="$demo_dir/.lake/build/bin/repl"
if [ ! -x "$repl_bin" ]; then
  fail build "demo/.lake/build/bin/repl was not produced"
fi

export REPL_FAKE_ARGV="$tmp/argv"
fake_bin="$(cd "$script_dir/bin" && pwd)"
export PATH="$fake_bin:$PATH"

# Each scenario captures stdout and stderr separately, asserts the exit status, the exact
# stdout bytes, the number of recorded argv lines, and the recorded argv line's exact text.
run_and_check() {
  local id="$1"
  local input="$2"
  local expected="$3"
  local expected_argv="$4"
  local expected_lines="$5"
  shift 5

  local out="$tmp/$id.out"
  local err="$tmp/$id.err"
  local status=0
  set +e
  cat "$input" | "$repl_bin" "$@" > "$out" 2> "$err"
  status=$?
  set -e

  if [ "$status" -ne 0 ]; then
    printf 'FAIL %s exit status %s (expected 0)\n' "$id" "$status"
    if [ -s "$out" ]; then
      printf '  stdout:\n'
      sed 's/^/    /' "$out"
    fi
    if [ -s "$err" ]; then
      printf '  stderr:\n'
      sed 's/^/    /' "$err"
    fi
    exit 1
  fi

  if ! cmp -s "$expected" "$out"; then
    printf 'FAIL %s stdout mismatch\n' "$id"
    printf '  expected:\n'
    sed 's/^/    /' "$expected"
    printf '  actual:\n'
    sed 's/^/    /' "$out"
    if [ -s "$err" ]; then
      printf '  stderr:\n'
      sed 's/^/    /' "$err"
    fi
    exit 1
  fi

  if [ ! -f "$REPL_FAKE_ARGV" ]; then
    fail "$id" "no argv record was written"
  fi
  local recorded_lines
  recorded_lines="$(wc -l < "$REPL_FAKE_ARGV" | tr -d ' ')"
  if [ "$recorded_lines" -ne "$expected_lines" ]; then
    printf 'FAIL %s recorded argv has %s line(s), expected %s\n' \
      "$id" "$recorded_lines" "$expected_lines"
    exit 1
  fi
  local recorded_argv
  recorded_argv="$(sed -n "${expected_lines}p" "$REPL_FAKE_ARGV")"
  if [ "$recorded_argv" != "$expected_argv" ]; then
    printf 'FAIL %s recorded argv mismatch\n' "$id"
    printf '  expected: %s\n' "$expected_argv"
    printf '  actual:   %s\n' "$recorded_argv"
    exit 1
  fi
  printf 'PASS %s\n' "$id"
}

# Each RD scenario records its own argv file and asserts the child saw exactly one invocation.
run_and_check_status() {
  local id="$1"
  local input="$2"
  local expected="$3"
  local expected_argv="$4"
  local expected_status="$5"
  shift 5

  local out="$tmp/$id.out"
  local err="$tmp/$id.err"
  local argv_file="$tmp/$id.argv"
  local status=0
  export REPL_FAKE_ARGV="$argv_file"
  set +e
  cat "$input" | "$repl_bin" "$@" > "$out" 2> "$err"
  status=$?
  set -e

  if [ "$status" -ne "$expected_status" ]; then
    printf 'FAIL %s exit status %s (expected %s)\n' "$id" "$status" "$expected_status"
    if [ -s "$out" ]; then
      printf '  stdout:\n'
      sed 's/^/    /' "$out"
    fi
    if [ -s "$err" ]; then
      printf '  stderr:\n'
      sed 's/^/    /' "$err"
    fi
    exit 1
  fi

  if ! cmp -s "$expected" "$out"; then
    printf 'FAIL %s stdout mismatch\n' "$id"
    printf '  expected:\n'
    sed 's/^/    /' "$expected"
    printf '  actual:\n'
    sed 's/^/    /' "$out"
    if [ -s "$err" ]; then
      printf '  stderr:\n'
      sed 's/^/    /' "$err"
    fi
    exit 1
  fi

  if [ ! -f "$argv_file" ]; then
    fail "$id" "no argv record was written"
  fi
  local recorded_lines
  recorded_lines="$(wc -l < "$argv_file" | tr -d ' ')"
  if [ "$recorded_lines" -ne 1 ]; then
    printf 'FAIL %s recorded argv has %s line(s), expected 1\n' "$id" "$recorded_lines"
    exit 1
  fi
  local recorded_argv
  recorded_argv="$(sed -n '1p' "$argv_file")"
  if [ "$recorded_argv" != "$expected_argv" ]; then
    printf 'FAIL %s recorded argv mismatch\n' "$id"
    printf '  expected: %s\n' "$expected_argv"
    printf '  actual:   %s\n' "$recorded_argv"
    exit 1
  fi
  printf 'PASS %s\n' "$id"
}

# RA: two questions ended by an empty line; no model argument (negative control).
printf 'What is 2+2?\nWhat is 3+3?\n\n' > "$tmp/RA.in"
printf '> A1: hello world\n> A2: hello again\n> ' > "$tmp/RA.expected"
run_and_check RA "$tmp/RA.in" "$tmp/RA.expected" "--mode rpc" 1

# REOF: two questions ended by end of input; no trailing empty line.
printf 'What is 2+2?\nWhat is 3+3?\n' > "$tmp/REOF.in"
printf '> A1: hello world\n> A2: hello again\n> ' > "$tmp/REOF.expected"
run_and_check REOF "$tmp/REOF.in" "$tmp/REOF.expected" "--mode rpc" 2

# RM: one question ended by an empty line; the model argument is plumbed to the child.
printf 'What is 2+2?\n\n' > "$tmp/RM.in"
printf '> A1: hello world\n> ' > "$tmp/RM.expected"
run_and_check RM "$tmp/RM.in" "$tmp/RM.expected" \
  "--mode rpc --model demo-model" 3 demo-model

# RD1: streamed divergence prints the streamed fragments, then the authoritative end text.
printf 'stream divergent\n' > "$tmp/RD1.in"
printf '> A1: hello wor\nA1: hello world\n> ' > "$tmp/RD1.expected"
run_and_check_status RD1 "$tmp/RD1.in" "$tmp/RD1.expected" "--mode rpc" 0

# RD2: a matching stream prints once without duplicating the delivered line.
printf 'stream matching\n' > "$tmp/RD2.in"
printf '> A1: hello world\n> ' > "$tmp/RD2.expected"
run_and_check_status RD2 "$tmp/RD2.in" "$tmp/RD2.expected" "--mode rpc" 0

# RD3: EOF before message_end still streams the fragments; exit 1, no trailing newline.
printf 'stream eof\n' > "$tmp/RD3.in"
printf '> A1: hello wor' > "$tmp/RD3.expected"
run_and_check_status RD3 "$tmp/RD3.in" "$tmp/RD3.expected" "--mode rpc" 1
