#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
lake --dir ../.. build
lake build transport_check
lake build fake_child
lake build fake_wrapper
lake build transport_trace
lake build transport_race_trace
lake build hook_trace
lake build split_trace
(cd ../../.lake/packages/leanin && lake build tracePair)
fake_child="$PWD/.lake/build/bin/fake_child"
fake_wrapper="$PWD/.lake/build/bin/fake_wrapper"
trace_pair="$PWD/../../.lake/packages/leanin/.lake/build/bin/tracePair"
trace_pair_lib="$PWD/../../.lake/packages/leanin/.lake/build/lib"
pair_out="$(mktemp)"
pair_err="$(mktemp)"
census_dir="$(mktemp -d)"
trap 'rm -f "$pair_out" "$pair_err"; rm -rf "$census_dir"' EXIT

census_pattern='Async\.«finally»'
printf '%s\n' 'control: LeanIn.Task.Async.«finally» sessionProg terminateFinalizer' \
	>"$census_dir/control.txt"
if ! grep -n -- "$census_pattern" "$census_dir/control.txt" >/dev/null; then
	echo "transport: census affirmative control did not match" >&2
	exit 1
fi
census_status=0
if census_out="$(grep -rn --exclude-dir=.lake --exclude-dir=records --exclude=run.sh \
		"$census_pattern" ../../packages/transport-leanin .)"; then
	census_status=0
else
	census_status=$?
fi
if [ "$census_status" -ne 1 ]; then
	if [ -n "$census_out" ]; then
		echo "$census_out" >&2
	fi
	echo "transport: census expected zero deleted CPS finalizer references (grep status $census_status)" >&2
	exit 1
fi
if ! grep -n 'finally do' ../../packages/transport-leanin/OmpRpcTransport/LeanIn/Child.lean >/dev/null; then
	echo "transport: census did not find compiled finally do finalizer in Child.lean" >&2
	exit 1
fi
echo "transport: census ok (control matched; zero Async.«finally» references; finally do present)"

shim_pattern='\b(hookEAsync|runHookAction|ioAct|captureError)\b'
printf '%s\n' 'hookEAsync' 'runHookAction' 'ioAct' 'captureError' \
	>"$census_dir/shim_control.txt"
shim_control_count="$(grep -cE -- "$shim_pattern" "$census_dir/shim_control.txt" || true)"
if [ "$shim_control_count" -ne 4 ]; then
	echo "transport: deleted-shim census affirmative control matched $shim_control_count of 4 tokens" >&2
	exit 1
fi
shim_status=0
if shim_out="$(grep -rnE --exclude-dir=.lake -- "$shim_pattern" \
		../../packages/transport-leanin ../../demo)"; then
	shim_status=0
else
	shim_status=$?
fi
if [ "$shim_status" -ne 1 ]; then
	if [ -n "$shim_out" ]; then
		echo "$shim_out" >&2
	fi
	echo "transport: deleted-shim census expected zero hookEAsync/runHookAction/ioAct/captureError references in the transport package and demos (grep status $shim_status; harness census is separate)" >&2
	exit 1
fi
echo "transport: deleted-shim census ok (control matched 4/4; zero hookEAsync/runHookAction/ioAct/captureError references in transport package + demos; harness census is separate)"

cont_pattern='IO\.Error → IO Unit'
old_field_pattern='\b(spawnFn|writeFn|readLineFn|closeStdinFn|terminateFn)\b'
old_style_field='  spawnFn : (Except String Unit → IO Unit) → (IO.Error → IO Unit) → IO Unit'
printf '%s\n' "$old_style_field" >"$census_dir/struct_control.txt"
if ! grep -nE -- "$cont_pattern" "$census_dir/struct_control.txt" >/dev/null ||
	! grep -nE -- "$old_field_pattern" "$census_dir/struct_control.txt" >/dev/null; then
	echo "transport: HookInterface structural check affirmative control did not match both detectors" >&2
	exit 1
fi
struct_block="$(awk '
	/^structure HookInterface where/ { inblock = 1; print; next }
	inblock {
		if ($0 !~ /^[[:space:]]/ && $0 != "") { exit }
		print
	}
' ../../OmpRpc/Session.lean)"
struct_fail() {
	local reason="$1"
	echo "transport: HookInterface structural check failed: $reason" >&2
	echo "--- extracted HookInterface block ---" >&2
	printf '%s\n' "$struct_block" >&2
	echo "--- end extracted block ---" >&2
	exit 1
}
if printf '%s\n' "$struct_block" | grep -nE -- "$cont_pattern" >/dev/null; then
	struct_fail "continuation pattern IO.Error → IO Unit present"
fi
if printf '%s\n' "$struct_block" | grep -nE -- "$old_field_pattern" >/dev/null; then
	struct_fail "old callback field name present"
fi
easync_field_count="$(printf '%s\n' "$struct_block" |
	grep -cE '^[[:space:]]+[A-Za-z_]+[[:space:]]*:.*LeanIn\.Task\.EAsync' || true)"
if [ "$easync_field_count" -ne 5 ]; then
	struct_fail "expected five LeanIn.Task.EAsync field lines, found $easync_field_count"
fi
if ! printf '%s\n' "$struct_block" |
	grep -nE '^[[:space:]]+push : LeanIn\.Task\.Item → BaseIO Unit' >/dev/null; then
	struct_fail "push route field line missing"
fi
echo "transport: HookInterface structural check ok (control matched both; zero continuation/old-field matches; five EAsync fields and push route present)"

run_pair_check() {
	local label="$1" record="$2" expected="$3"
	shift 3
	if ! LD_LIBRARY_PATH="$trace_pair_lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
		"$trace_pair" pair --record "$record" -- "$@" >"$pair_out" 2>"$pair_err"; then
		cat "$pair_out" "$pair_err" >&2
		echo "transport: tracePair pair failed: $label" >&2
		return 1
	fi
	if [ -s "$pair_err" ]; then
		cat "$pair_err" >&2
		echo "transport: tracePair pair wrote stderr: $label" >&2
		return 1
	fi
	local verdict_count diverge_count actual
	verdict_count="$(grep -c '^trace-pair|verdict=' "$pair_out" || true)"
	diverge_count="$(grep -c '^trace-diverge|' "$pair_out" || true)"
	if [ "$verdict_count" -ne 1 ] || [ "$diverge_count" -ne 0 ]; then
		cat "$pair_out" >&2
		echo "transport: tracePair pair reported unexpected lines: $label" >&2
		return 1
	fi
	actual="$(cat "$pair_out")"
	if [ "$actual" != "$expected" ]; then
		cat "$pair_out" >&2
		echo "transport: tracePair pair verdict mismatch: $label" >&2
		return 1
	fi
	echo "transport: $actual"
}

base="3fd25fa4c1cc2dfd5125f35ad6132bd0b4a90fb6"
run_pair_check "runSession CPS record" records/run-session-cps.trace \
	"trace-pair|verdict=match|scenario=p31-run-session-cps|base=$base" \
	.lake/build/bin/transport_trace .lake/build/bin/fake_child
run_pair_check "finalizer shape compiled record" records/finalizer-shape.trace \
	"trace-pair|verdict=match|scenario=p31-finalizer-shape|base=$base" \
	../../.lake/packages/leanin/.lake/build/bin/tracePair shape --shape finalizer --side compiled
run_pair_check "finalizer shape cps record" records/finalizer-shape.trace \
	"trace-pair|verdict=match|scenario=p31-finalizer-shape|base=$base" \
	../../.lake/packages/leanin/.lake/build/bin/tracePair shape --shape finalizer --side cps
base="18772ee9a189f7ac2947d955759571a2beda7852"
run_pair_check "openChild race base record" records/openchild-race-base-cps.trace \
	"trace-pair|verdict=match|scenario=p32-openchild-race-base-cps|base=$base" \
	.lake/build/bin/transport_race_trace .lake/build/bin/fake_child
base="421e4c7ef6e3c239a9bd5c4096ba37aef3767394"
run_pair_check "hooks pre-flip CPS record" records/hooks-preflip-cps.trace \
	"trace-pair|verdict=match|scenario=p34-hooks-preflip-cps|base=$base" \
	.lake/build/bin/hook_trace .lake/build/bin/fake_child
base="74200a761c72f7ae703ecb09c567488a4000e8d8"
run_pair_check "line-shaped byte-stream baseline record" records/p36-line-behaviour.trace \
	"trace-pair|verdict=match|scenario=p36-line-behaviour|base=$base" \
	.lake/build/bin/split_trace

bash split_replay_check.sh

if ! omp_path="$(command -v omp)"; then
	# No omp on PATH (e.g. CI): pass the check's skip-live flag; it runs the
	# fake-child scenarios and omits TX9. The skip is stated, never silent.
	echo "transport: live handshake skipped (omp not found)"
	omp_path="--skip-live"
fi
timeout 120 lake exe transport_check "$fake_child" "$fake_wrapper" "$omp_path"
