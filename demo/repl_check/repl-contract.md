# Stdio REPL behavior checks

The behavior check under `demo/repl_check/` drives the `repl` executable over pipes against
a fake `omp` child placed first on `PATH`. The fake child is a hand-written POSIX shell
script emitting literal, sanitized JSONL frames in the session and engine fixture shapes:
it calls no model, network, or clock. `demo/repl_check/run.sh` builds the demo package,
asserts the `repl` executable exists, and runs the scenarios below, exiting nonzero on the
first mismatch with the expected and actual values.

## Record

- **Reachability: `new surface`.** Base observation at revision
  `532e43d5b6c0536d168eb47d35ce1d315cc1b539`: `demo/` contains only `SessionDemo.lean`,
  `lakefile.lean`, and `lake-manifest.json` — no `Repl.lean` and no `repl_check/` — and
  `demo/lakefile.lean` defines only the `session_demo` executable under any name.
  Affirmative control for the same listing: it shows `SessionDemo.lean` present.
- **Actor:** the `repl` executable driven over its stdin/stdout pipes by `run.sh`.
- **Boundary:** the executable's CLI (zero or one positional model argument) and its stdout
  protocol against the fake `omp` child: a `> ` prompt precedes each stdin read, and each
  answer is one flushed line. The child records its argv verbatim (one line,
  `$*`) to the file named by `REPL_FAKE_ARGV`; it emits the ready frame, answers the
  negotiate request with protocol version 2, and for prompt N emits the prompt ack, a
  `message_start`/`message_end` pair whose text is `hello world` for N=1 and `hello again`
  for N≥2, and a settled `prompt_result`.
- **Mock shape:** `demo/repl_check/bin/omp` is executable POSIX sh from the fake bin
  directory prefixed onto `PATH`; the transport passes the parent environment to the child,
  so the `omp` program name resolves to the fake. No model, network, or clock is reached.
- **Repository paths:** subject `demo/Repl.lean` and `demo/lakefile.lean`; fake child
  `demo/repl_check/bin/omp`; runner `demo/repl_check/run.sh`; this record.
- **Focused command:** `nix develop "path:$PWD" -c bash demo/repl_check/run.sh` from the
  repository root; exits nonzero on any mismatch.

### RA — question lines are answered; an empty line ends the session

- **Given:** stdin lines `What is 2+2?`, `What is 3+3?`, then an empty line; no model
  argument.
- **When:** `repl` is run with that stdin, stdout and stderr captured separately.
- **Then:** exit status 0; stdout is exactly
  `> A1: hello world\n> A2: hello again\n> ` (a prompt before each read, the final
  prompt answered by the empty line); one argv
  line was recorded and it equals exactly `--mode rpc` (no `--model`).

### REOF — end of input ends the session cleanly

- **Given:** stdin lines `What is 2+2?`, `What is 3+3?` with no trailing empty line; no
  model argument.
- **When:** `repl` is run with that stdin.
- **Then:** exit status 0; stdout is exactly
  `> A1: hello world\n> A2: hello again\n> `
  (the final prompt is written before the end-of-input read); the
  second recorded argv line equals exactly `--mode rpc`.

### RM — the optional model argument is plumbed to the child

- **Given:** stdin lines `What is 2+2?`, then an empty line; argument `demo-model`.
- **When:** `repl demo-model` is run with that stdin.
- **Then:** exit status 0; stdout is exactly `> A1: hello world\n> `; the last recorded argv
  line equals exactly `--mode rpc --model demo-model`.
