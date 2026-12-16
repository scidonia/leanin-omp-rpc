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

## Streaming delta record (RD1–RD3)

- **Reachability: `red` for RD1 and RD3; `focused alternative` for RD2.** Base observation at
  revision `88c89d96866924b338f66096f579613447c20126`, extracted with
  `git archive 88c89d96866924b338f66096f579613447c20126 | tar -x -C <fresh temporary
  directory outside the repository>`: the `repl` executable exists and answers questions
  through the buffered `messageDelivered` route, but has no streaming-delta stdout path
  under any name. Running the fake child and runner against that base:
  RA, REOF, and RM pass with their pinned stdout bytes (affirmative control for the
  runner and child); RD1 fails at its own exact-stdout assertion with exit 0 and actual
  stdout `> A1: hello world\n> ` instead of `> A1: hello wor\nA1: hello world\n> ` —
  fragment bytes never reach stdout at base. RD3's base run exits 1 with actual stdout
  `> ` (only the prompt byte, no fragments and no trailing newline) and stderr
  `error: SessionError.readFailed "end of stream before question 1 settled"`, failing
  its exact-stdout assertion against expected `> A1: hello wor`; the fragment bytes are
  the observable difference while exit 1 matches both sides. RD2's base run exits 0
  with byte-identical stdout through the buffered route — recorded as the expected base
  pass, not as boundary evidence: for a matching stream the byte-identical transcript
  is the reconciliation contract working as designed, and no deterministic
  distinguishing observable exists at the executable boundary (the fake child cannot
  observe the parent's stdout, and the repl submits nothing between the prompt ack and
  the settlement), so no pre-fix run can distinguish streaming from buffered delivery.
  The streaming-write boundary's evidence is RD1's and RD3's base reds — fragments
  never reach stdout at base — with RA/REOF/RM green at base as the affirmative control
  for the runner and child. RD2's role is the reconciliation no-duplication guard: it
  is pinned green on the final bytes so the streaming path is shown not to duplicate or
  corrupt the transcript the buffered route produced.
- **Actor:** the `repl` executable driven over its stdin/stdout pipes by `run.sh`.
- **Boundary:** the executable's CLI and stdout transcript against the fake `omp` child;
  the child's delta emission is selected per scenario by the prompt message it receives.
- **Mock shape:** the existing POSIX-sh fake child at `demo/repl_check/bin/omp`, extended
  with delta emission keyed on the received prompt message (`stream divergent`,
  `stream matching`, `stream eof`): it emits `message_start`, two `text_delta`
  `message_update` lines, and (for RD1/RD2) a `message_end`; RD3 exits before
  `message_end`. Existing prompts keep the unchanged buffered answer shape and argv
  recording. No timing dependency, model, network, or clock.
- **Repository paths:** subject `demo/Repl.lean`; fake child `demo/repl_check/bin/omp`;
  runner `demo/repl_check/run.sh`; this record.
- **Focused command:** `nix develop "path:$PWD" -c bash demo/repl_check/run.sh` from the
  repository root; exits nonzero on any mismatch.

### RD1 — Streamed divergence corrects to the end frame's text

- **Given:** stdin line `stream divergent`; the fake child emits the prompt ack,
  `message_start` (`msg-1`), `text_delta` fragments `hel` then `lo wor` (accumulating
  `hello wor`), `message_end` with the full text `hello world`, and a settled
  `prompt_result`.
- **When:** `repl` is run over pipes with that stdin.
- **Then:** exit status 0; stdout is exactly
  `> A1: hello wor\nA1: hello world\n> ` (the streamed fragments, then the authoritative
  end text on its own line, then the next prompt); the child recorded one argv line
  equal to `--mode rpc`.

### RD2 — Matching stream reconciles without duplication

- **Role:** reconciliation no-duplication guard, `focused alternative` per the record
  above — its base pass is expected and recorded there; the streaming-write boundary's
  evidence is RD1 and RD3. Accepted only on the pinned green run on the final bytes.
- **Given:** stdin line `stream matching`; the fake child emits the prompt ack,
  `message_start` (`msg-1`), `text_delta` fragments `hel` then `lo world` (accumulating
  `hello world`), a matching `message_end` with `hello world`, and a settled
  `prompt_result`.
- **When:** `repl` is run over pipes with that stdin.
- **Then:** exit status 0; stdout is exactly `> A1: hello world\n> ` — the streamed
  line is closed once at delivery, never duplicated; the child recorded one argv line
  equal to `--mode rpc`.

### RD3 — EOF before delivery still streams the fragments

- **Given:** stdin line `stream eof`; the fake child emits the prompt ack,
  `message_start` (`msg-1`), and `text_delta` fragments `hel` then `lo wor` (accumulating
  `hello wor`), then exits without a `message_end` or `prompt_result`.
- **When:** `repl` is run over pipes with that stdin.
- **Then:** exit status 1; stdout is exactly `> A1: hello wor` with no trailing newline
  — the fragments were streamed before the stream ended, and no delivered line follows;
  the child recorded one argv line equal to `--mode rpc`.
