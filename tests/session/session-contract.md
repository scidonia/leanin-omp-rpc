# Session lifecycle behavior checks

The behavior checks under `tests/session/` drive the public `Session.run` entry point of
`OmpRpc.Session` over a pure scripted monad. They are deterministic, call no network,
model, clock, or real child process, use hand-written sanitized JSONL fixtures from
`tests/session/fixtures/` handed to the driver as raw line bytes, and build frames and
request parameters in Lean from typed values where a fixture would be noise.
`tests/session/run.sh` builds the library and check executable and exits nonzero on any
mismatch.

## Decision record

Fields shared by scenarios SE1–SE5; each scenario's own section states its actor,
boundary, given, when, and observable outcome.

- **Reachability: `new surface` for each of SE1–SE5.** Base observation at revision
  `25c61e43c8cca9748795cbb26478198cecb772df`, extracted with
  `git archive 25c61e43c8cca9748795cbb26478198cecb772df | tar -x -C <fresh temporary directory outside the repository>`:
  `OmpRpc/Session.lean` and `tests/session/` are absent, and no session-lifecycle
  boundary exists under any name — the engine drives frames but performs no
  spawn/write/read/close/terminate phase walk. A detector scanning the base tree for
  `SessionHooks`, `Session.run`, `SessionError`, `SessionRead`, `SessionConfig`, and
  `SessionSummary` finds no match. Affirmative control for the same detector: it finds
  `Engine.submit`, `Engine.step`, `decodeFrame`, `encodeFrame`, and the `Frame`
  constructors at that revision. No cut is constructed: the contract runs green against
  the current tree bytes.
- **Mock shape:** a pure scripted monad over a queue of scripted hook results and a
  recorded action log; an exhausted script is a loud setup failure (the harness reports a
  failure and exits nonzero). No real child process, network, model, or clock — deadline
  expiry is a scripted `timedOut` result and the armed budget is a recorded argument.
  Fixtures are hand-written sanitized JSONL read by the harness only (its sole `IO` use,
  alongside printing), handed to the driver as raw line bytes.
- **Relational assertions:** recorded write bytes equal
  `String.toUTF8 (encodeFrame <expected frame> ++ "\n")` for the exact expected frame;
  recorded armed budgets equal `config.shutdownDeadlineMs`; typed errors and summary
  fields assert by exact `BEq` equality (constructor-level rendering for diagnostics
  only).
- **Repository paths:** subject `OmpRpc/Session.lean`; check source
  `tests/session/SessionCheck.lean`; scenario record `tests/session/session-contract.md`;
  fixtures `tests/session/fixtures/` (9 hand-written sanitized JSONL files); runner
  `tests/session/run.sh`; package files `tests/session/lakefile.lean`,
  `tests/session/lean-toolchain`, `tests/session/lake-manifest.json`.
- **Focused command (runs SE1–SE5 in one suite):** `nix develop "path:$PWD" -c
  tests/session/run.sh` from the worktree root; exits nonzero on any mismatch.
- **Scope fences:** `writeFailed`, `readFailed`, and `unexpectedEof` are typed surface
  but unpinned; `timedOut` on an unarmed read, close/terminate failures, oversized ready
  frames, and multi-prompt sessions are outside the pinned surface; `Engine` internals
  stay pinned by EN1–EN16 and M5–M6, not re-pinned here.

### Fixtures (exact bytes)

- `ready_v2_capability.jsonl`:
  `{"type":"ready","protocolVersion":1,"supportedProtocolVersions":[1,2],"maxFrameBytes":1048576,"maxReassembledFrameBytes":67108864,"supportsBashExcludeFromContext":true}`
- `response_negotiate_protocol_2.jsonl`:
  `{"id":"1","type":"response","command":"negotiate_protocol","success":true,"data":{"protocolVersion":2}}`
- `agent_start.jsonl`: `{"type":"agent_start"}`
- `agent_end_yielded.jsonl`: `{"type":"agent_end","messages":[],"yielded":true}`
- `response_prompt_2.jsonl`:
  `{"id":"2","type":"response","command":"prompt","success":true,"data":{"agentInvoked":true}}`
- `prompt_result_completed_settled_2.jsonl`:
  `{"id":"2","type":"prompt_result","agentInvoked":true,"status":"completed","sessionSettled":true}`
- `turn_end.jsonl`: `{"type":"turn_end","message":{"role":"user","content":"ping","timestamp":0},"toolResults":[]}`
- `ready_v1_supported.jsonl`: `{"type":"ready","supportedProtocolVersions":[1]}`
- `malformed.jsonl`: `not json` (invalid JSON text, sanitized)

The first four, `turn_end.jsonl`, and `ready_v1_supported.jsonl` carry the same bytes as
their engine-area twins; the session area owns its own copies (self-contained check
areas). `response_prompt_2.jsonl` and `prompt_result_completed_settled_2.jsonl` differ
from their twins only in the correlation id ("2" — the prompt is the second submitted
id; negotiation consumed "1").

### SE1 — Full lifecycle walks in order

- **Actor:** a session caller running `Session.run` from `session_check` over the
  harness's pure scripted monad (`ScriptM`).
- **Boundary:** `Session.run` on the public `OmpRpc.Session` surface; the recorded hook
  invocations (the action log: every hook call with its argument bytes and armed budget,
  in order) are the external boundary the scenario observes.
- **Given:** config `{ prompt := { message := "hello", images := none,
  streamingBehavior := none }, shutdownDeadlineMs := 5000 }`. Script: spawn ok;
  read none → `ready_v2_capability`; read none → `response_negotiate_protocol_2`;
  read none → `response_prompt_2`; read none → `agent_start`; read none →
  `agent_end_yielded`; read none → `prompt_result_completed_settled_2`; closeStdin;
  read some 5000 → `turn_end`; read some 5000 → eof; terminate.
- **When:** `Session.run hooks config`.
- **Then:** `.ok summary` where `outcomes` is exactly
  `[.correlatedResponse "1" "negotiate_protocol" <decoded response frame>,
  .correlatedResponse "2" "prompt" <decoded response frame>, .yielded,
  .promptCompleted "2" (.result true .completed none), .settled]`, `parseErrors == []`,
  `state.settled == true`, `state.pendingPrompts == [("2", .completed)]`,
  `state.pendingCommands == []`, `state.nextId == 3`. The action log is exactly, in
  order: spawn; readLine none; write `String.toUTF8 (encodeFrame (Frame.negotiate_protocol
  (some "1") { protocolVersion := 2 }) ++ "\n")`; readLine none; write
  `String.toUTF8 (encodeFrame (Frame.prompt (some "2") <config prompt>) ++ "\n")`;
  readLine none ×4; closeStdin; readLine (some 5000) ×2; terminate.
- **Why:** the full lifecycle walks ready, negotiation, prompt, result, settled, drain
  and shutdown in the exact scripted order, observable as the recorded hook-action
  sequence and the summary outcomes.

### SE2 — Spawn failure typed, no other hook runs

- **Actor:** a session caller running `Session.run` from `session_check` over the
  harness's pure scripted monad (`ScriptM`).
- **Boundary:** `Session.run` on the public `OmpRpc.Session` surface; the recorded hook
  invocations (the action log: every hook call with its argument bytes and armed budget,
  in order) are the external boundary the scenario observes.
- **Given:** config as SE1. Script: spawn → `.error "exec failed"`; nothing else
  scripted.
- **When:** `Session.run hooks config`.
- **Then:** result is exactly `.error (.spawnFailed "exec failed")`; the action log is
  exactly `[spawn]` — no read, write, close, or terminate call (the exhausted script
  fails the run loudly if any other hook fires).
- **Why:** a spawn failure surfaces typed and stops the lifecycle before any other hook.

### SE3 — Recoverable parse error recorded typed, session completes

- **Actor:** a session caller running `Session.run` from `session_check` over the
  harness's pure scripted monad (`ScriptM`).
- **Boundary:** `Session.run` on the public `OmpRpc.Session` surface; the recorded hook
  invocations (the action log: every hook call with its argument bytes and armed budget,
  in order) are the external boundary the scenario observes.
- **Given:** config as SE1. Script: spawn ok; read none → `ready_v2_capability`;
  read none → `response_negotiate_protocol_2`; read none → `malformed`; read none →
  `agent_start`; read none → `prompt_result_completed_settled_2`; closeStdin;
  read some 5000 → eof; terminate.
- **When:** `Session.run hooks config`.
- **Then:** `.ok summary` where `parseErrors` is exactly one
  `.malformedJson` with a nonempty detail; `outcomes` is exactly
  `[.correlatedResponse "1" "negotiate_protocol" <frame>, .promptCompleted "2"
  (.result true .completed none), .settled]`; no `SessionError` anywhere. The action log
  is: spawn; readLine none; write (negotiate bytes); readLine none; write (prompt bytes);
  readLine none ×3; closeStdin; readLine (some 5000); terminate.
- **Why:** a malformed line surfaces as a typed value in the summary while intake
  continues and the session completes normally.

### SE4 — Shutdown delivery deadline typed

- **Actor:** a session caller running `Session.run` from `session_check` over the
  harness's pure scripted monad (`ScriptM`).
- **Boundary:** `Session.run` on the public `OmpRpc.Session` surface; the recorded hook
  invocations (the action log: every hook call with its argument bytes and armed budget,
  in order) are the external boundary the scenario observes.
- **Given:** config as SE1. Script: spawn ok; read none → `ready_v2_capability`;
  read none → `response_negotiate_protocol_2`; read none →
  `prompt_result_completed_settled_2`; closeStdin; read some 5000 → `timedOut`;
  terminate.
- **When:** `Session.run hooks config`.
- **Then:** result is exactly `.error .shutdownDeadlineExpired`; the action log ends
  with closeStdin, readLine `(some 5000)`, terminate — no read after the timed-out one;
  the full log is: spawn; readLine none; write (negotiate bytes); readLine none; write
  (prompt bytes); readLine none; closeStdin; readLine (some 5000); terminate. The armed
  budget recorded equals `config.shutdownDeadlineMs`.
- **Why:** an expired output-delivery deadline surfaces as the typed failure after
  exactly one terminate and no further reads.

### SE5 — Negotiation refusal surfaced typed through the session

- **Actor:** a session caller running `Session.run` from `session_check` over the
  harness's pure scripted monad (`ScriptM`).
- **Boundary:** `Session.run` on the public `OmpRpc.Session` surface; the recorded hook
  invocations (the action log: every hook call with its argument bytes and armed budget,
  in order) are the external boundary the scenario observes.
- **Given:** config as SE1. Script: spawn ok; read none → `ready_v1_supported`;
  terminate.
- **When:** `Session.run hooks config`.
- **Then:** result is exactly `.error (.engineFailed (.protocolUnsupported [1]))`; the
  action log is exactly: spawn; readLine none; terminate — with no write call.
- **Why:** the engine's negotiation refusal surfaces through the session as the typed
  `engineFailed` failure with the offered versions intact, and cleanup still terminates
  the spawned child exactly once.
