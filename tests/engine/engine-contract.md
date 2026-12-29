# Session engine behavior checks

The behavior checks under `tests/engine/` drive the public `EngineState.new`,
`Engine.submit`, `Engine.step`, `EngineOutcome`, `EngineRequest`, and `EngineError`
surface of `OmpRpc.Engine`. They are deterministic, call no network or model, use
hand-written sanitized JSONL fixtures from `tests/engine/fixtures/` decoded through the
public `decodeFrame`, and build expected frames and request parameters in Lean from typed
values where a fixture would be noise. `tests/engine/run.sh` builds the library and check
executable and exits nonzero on any mismatch.

## Decision record

Fields shared by scenarios EN1–EN7; each scenario's own section states its actor,
boundary, given, when, and observable outcome.

- **Reachability: `new surface` for each of EN1–EN7.** Base observation at revision
  `9b17f6166881b4d26baba5974952defad7d9cc56`, extracted with
  `git archive 9b17f6166881b4d26baba5974952defad7d9cc56 | tar -x -C <fresh temporary directory outside the repository>`:
  `OmpRpc/Engine.lean` and `tests/engine/` are absent, and no engine, correlation, or
  completion boundary exists under any name. A detector scanning the tree for
  `EngineState`, `Engine.submit`, `Engine.step`, `correlatedResponse`, `pendingCommands`,
  `promptCompleted`, `stalePromptCompletion`, `uncorrelatedFrame`, `EngineRequest`,
  `EngineOutcome`, and `EngineStep` finds no match. Affirmative control for the same
  detector: it finds `decodeFrame` and `encodeFrame` in `OmpRpc/Wire.lean`, `pushChunk`
  in `OmpRpc/Chunk.lean`, and the `Frame` constructors in `OmpRpc/Value.lean`; the
  "engine" occurrences are prose and doc-comment mentions in `ROADMAP.md`, `README.md`,
  `AGENTS.md`, `OmpRpc.lean`, and `lakefile.lean`. No cut is
  constructed: the contract runs green against the current tree bytes.
- **Mock shape:** none. Every scenario drives pure library functions
  (`EngineState.new`, `Engine.submit`, `Engine.step`) over frames decoded from
  hand-written sanitized JSONL fixtures through the public `decodeFrame`, with expected
  frames and request parameters built in Lean from typed values. No scenario reaches a
  network, model, clock, or other external
  system; the only filesystem input is the suite's own fixtures.
- **Repository paths:** subject `OmpRpc/Engine.lean`; check source
  `tests/engine/EngineCheck.lean`; fixtures `tests/engine/fixtures/` (16 hand-written
  sanitized JSONL files); runner `tests/engine/run.sh`; scenario sections `### EN1`–`### EN7`
  in this file.
- **Focused command (runs all of EN1–EN7 in one suite):** `nix develop "path:$PWD" -c
  tests/engine/run.sh` from the worktree root; exits nonzero on any scenario mismatch.
- **Scope fences:** every E1 scenario submits `BashParams` with
  `excludeFromContext := none`; gated-field rendering is E3's boundary and is not pinned
  here. Nothing is pinned about `ready` frames' outcomes or replies. Scenario ids are
  `EN`-prefixed.

### EN1 — Out-of-order correlation by id

- **Actor:** A protocol client driving the pure engine over a parsed frame stream, calling
  `EngineState.new`, `Engine.submit`, and `Engine.step` from `engine_check`.
- **Boundary:** `Engine.submit` and `Engine.step` on the public `OmpRpc.Engine` surface.
- **Given:** A fresh `EngineState.new`; three submitted `bash` commands with
  `excludeFromContext := none`, assigned ids "1", "2", and "3"; fixtures
  `response_bash_3.jsonl`, `response_bash_1.jsonl`, and `response_bash_2.jsonl` decoded
  through `decodeFrame` as success responses whose ids are "3", "1", and "2".
- **When:** The three bash commands are submitted, then the three decoded responses are
  fed to `Engine.step` in the order "3", "1", "2".
- **Then:** Each submission renders exactly `Frame.bash (some "<id>")` with the submitted
  params for ids "1", "2", and "3". Each step returns exactly one outcome,
  `[.correlatedResponse <id> "bash" <frame>]`, binding the response's own id, the command
  name recorded at submission, and the identical decoded response frame. After the third
  step the state has `pendingCommands == []` and `nextId == 4`.
- **Why:** Responses correlate to their requests by id regardless of emission order, with
  the outcome naming both the response and the registered command it matched.

### EN2 — Uncorrelated responses never fabricate a correlation

- **Actor:** A protocol client feeding responses whose id is absent or matches no submitted
  command.
- **Boundary:** `Engine.step` on the public `OmpRpc.Engine` surface.
- **Given:** A fresh `EngineState.new`; fixture `response_uncorrelated_no_id.jsonl`
  (success response with no `id`) and fixture `response_uncorrelated_id_9.jsonl` (success
  response with id "9", never submitted), both decoded through `decodeFrame`.
- **When:** Each uncorrelated response is fed to `Engine.step` from the fresh state; then
  one `bash` command is submitted from the same fresh state and its id "1" response
  (`response_bash_1.jsonl`) is fed.
- **Then:** Each uncorrelated response returns exactly `[.uncorrelatedFrame <frame>]` with
  `replies == []` and the state unchanged (equal to the state before the step via derived
  `BEq`). The affirmative control submits a bash frame with id "1" and its response
  returns exactly `[.correlatedResponse "1" "bash" <frame>]`, showing the uncorrelated
  result occurs only because no pending entry matches.
- **Why:** An uncorrelated response is surfaced without fabricating a correlation, while a
  matching id still correlates in the same run.

### EN3 — Exactly once via `prompt_result` across interleaving

- **Actor:** A protocol client driving an in-flight prompt and bash command whose
  responses and terminal completion arrive interleaved.
- **Boundary:** `Engine.submit` and `Engine.step` on the public `OmpRpc.Engine` surface.
- **Given:** A fresh `EngineState.new`; a `prompt` request (message "hello") and a `bash`
  request (command "echo two", `excludeFromContext := none`); fixtures
  `response_bash_2.jsonl`, `response_prompt_ack_true_1.jsonl` (success prompt response with
  `promptAck` `agentInvoked := some true`), and `prompt_result_completed_1.jsonl` (id "1",
  `agentInvoked := true`, `status := completed`, no error).
- **When:** The prompt is submitted (id "1") then the bash command (id "2"); the responses
  for id "2", id "1", and the completed `prompt_result` for id "1" are fed; then the same
  `prompt_result` is fed a second time.
- **Then:** The submitted frames are exactly `Frame.prompt (some "1")` and
  `Frame.bash (some "2")` with the submitted params. The bash response yields
  `[.correlatedResponse "2" "bash" <frame>]`; the prompt response yields
  `[.correlatedResponse "1" "prompt" <frame>]` and leaves the prompt awaiting result. The
  first `prompt_result` yields exactly
  `[.promptCompleted "1" (.result true .completed none)]`; the second yields exactly
  `[.stalePromptCompletion "1" (.result true .completed none)]` and no second completion.
  The final state has `pendingPrompts == [("1", .completed)]` and
  `pendingCommands == []`.
- **Why:** An accepted prompt completes exactly once through its matching `prompt_result`
  even when other responses interleave, and a repeated terminator is reported stale.

### EN4 — Exactly once via the local ack

- **Actor:** A protocol client whose accepted prompt completes locally through its
  response's `promptAck`.
- **Boundary:** `Engine.submit` and `Engine.step` on the public `OmpRpc.Engine` surface.
- **Given:** A fresh `EngineState.new`; a `prompt` request (message "hello"); fixture
  `response_prompt_ack_false_1.jsonl` (success prompt response with `promptAck`
  `agentInvoked := some false`); fixture `prompt_result_aborted_1.jsonl` (id "1",
  `agentInvoked := true`, `status := aborted`, no error).
- **When:** The prompt is submitted (id "1"); the local-ack response is fed; then the
  aborted `prompt_result` with id "1" is fed.
- **Then:** The submitted frame is exactly `Frame.prompt (some "1")` with the submitted
  params. The local-ack step yields exactly
  `[.correlatedResponse "1" "prompt" <frame>, .promptCompleted "1" (.localAck <ack>)]` in
  that order, where `<ack>` is the decoded `PromptAck` with `agentInvoked := some false`;
  the state marks the entry completed (`pendingPrompts == [("1", .completed)]`,
  `pendingCommands == []`). The later `prompt_result` yields exactly
  `[.stalePromptCompletion "1" (.result true .aborted none)]`.
- **Why:** A local-ack completion is emitted exactly once and no later terminator can
  complete the same prompt a second time.

### EN5 — Prompt not accepted drops the entry

- **Actor:** A protocol client whose prompt request receives a failure response.
- **Boundary:** `Engine.submit` and `Engine.step` on the public `OmpRpc.Engine` surface.
- **Given:** A fresh `EngineState.new`; a `prompt` request (message "hello"); fixture
  `response_prompt_failure_1.jsonl` (id "1", command "prompt", `success := false`,
  `error := some "boom"`, `code := some "E-X"`); fixture
  `prompt_result_completed_1.jsonl` fed later under the same id.
- **When:** The prompt is submitted (id "1"); the failure response is fed; then the
  `prompt_result` for id "1" is fed.
- **Then:** The failure step yields exactly
  `[.correlatedResponse "1" "prompt" <frame>, .promptNotAccepted "1" (some "boom") (some "E-X")]`
  and drops the pending-prompt entry (`pendingPrompts == []`,
  `pendingCommands == []`). The later `prompt_result` yields exactly
  `[.uncorrelatedFrame <frame>]`. No `promptCompleted` outcome appears anywhere in the
  scenario.
- **Why:** A failed prompt response reports that the prompt was not accepted, drops the
  entry, and owes no completion; a later terminator stays uncorrelated rather than stale.

### EN6 — Correlation survives chunked intake

- **Actor:** A protocol client receiving a response split across a v2 `rpc_chunk`
  sequence while a bash command is pending.
- **Boundary:** `Engine.submit` and `Engine.step` on the public `OmpRpc.Engine` surface.
- **Given:** A fresh `EngineState.new` with a submitted bash command (id "1",
  `excludeFromContext := none`); fixtures `chunk_response_0.jsonl`,
  `chunk_response_1.jsonl`, and `chunk_response_2.jsonl` forming a chunk sequence whose
  reassembled 60 bytes decode under the default frame limit to the success response with
  id "1" (`response_bash_1.jsonl`).
- **When:** Each chunk is fed to `Engine.step` in index order after the submission.
- **Then:** Each of the first two steps returns outcomes `[]` with the embedded assembler
  pending (changed from idle); the final chunk's step returns exactly
  `[.correlatedResponse "1" "bash" <decoded response frame>]`, binding the reassembled
  response to the entry submitted before the chunks arrived.
- **Why:** A response reassembled from chunks still correlates through the pending-command
  table by its id and registered command.

### EN7 — Intake refusals stay typed

- **Actor:** A protocol client feeding malformed chunk envelopes, a chunked sequence
  reassembling to invalid JSON, and a non-chunk frame while a chunk sequence is pending.
- **Boundary:** `Engine.step` with `EngineError.chunk` and `EngineError.wire` on the
  public `OmpRpc.Engine` surface.
- **Given:** A fresh `EngineState.new`; fixture `chunk_malformed_metadata.jsonl` (an
  `rpc_chunk` envelope missing `chunkId`); fixtures `chunk_invalid_json_0.jsonl` and
  `chunk_invalid_json_1.jsonl` reassembling to the invalid JSON text `not json`;
  `response_uncorrelated_no_id.jsonl` as a non-chunk frame; and `chunk_invalid_json_0.jsonl`
  as the fresh-state control chunk.
- **When:** The malformed envelope is fed to a fresh state; the two invalid-JSON chunks
  are fed in order to a fresh state; the non-chunk frame is fed to the still-pending state
  after the first invalid-JSON chunk; and the first invalid-JSON chunk is fed to a fresh
  state as the control.
- **Then:** The malformed envelope returns `.error (.chunk (.invalidMetadata _))` with a
  nonempty detail. The fresh-state control chunk is accepted as `.ok`, producing `[]`
  outcomes and leaving the assembler pending. Completing the invalid-JSON sequence returns
  `.error (.wire (.malformedJson _))` with a nonempty detail. The non-chunk frame while
  pending returns `.error (.chunk (.sequenceInterrupted _))` with a nonempty detail.
- **Why:** Chunk and wire refusals on intake surface as the exact typed `EngineError`
  constructors wrapping their `ChunkError`/`WireError` causes, while a valid control
  chunk is accepted by the same intake.

## E2 decision record

Fields shared by scenarios EN8–EN11; each scenario's own section states its actor,
boundary, given, when, and observable outcome.

- **Reachability: `new surface` for each of EN8–EN11.** Base observation at revision
  `b9e6f21649dbcac13a23c89200dfa5e64968e8b8`, extracted with
  `git archive b9e6f21649dbcac13a23c89200dfa5e64968e8b8 | tar -x -C <fresh temporary directory outside the repository>`:
  `OmpRpc/Engine.lean` exists and carries the E1 correlation and exactly-once completion
  surface, but has no yield or settlement boundary under any name. `EngineOutcome` has
  no `yielded` or `settled` constructor; `EngineState` has no `settled` field; the frame
  handling has no settlement reduction — `agent_end` is matched without reading
  `yielded`, `session_settled` falls through to the no-op arm, and the `prompt_result`
  handler discards `sessionSettled` (`_`). A detector scanning `OmpRpc/Engine.lean` for
  `yielded`, `settled`, and `settle` finds no match. Affirmative control for the same
  detector at that revision: it finds the E1 surface `correlatedResponse`,
  `promptCompleted`, and `EngineState.new` in `OmpRpc/Engine.lean`, and the pinned
  EN1–EN7 scenarios demonstrate that surface. No cut is constructed: the contract runs
  green against the current tree bytes.
- **Mock shape:** none. Every scenario drives pure library functions
  (`EngineState.new`, `Engine.submit`, `Engine.step`) over frames decoded from
  hand-written sanitized JSONL fixtures through the public `decodeFrame`. No scenario
  reaches a network, model, clock, or other external system; the only filesystem input
  is the suite's own fixtures.
- **Repository paths:** subject `OmpRpc/Engine.lean`; check source
  `tests/engine/EngineCheck.lean`; fixtures `tests/engine/fixtures/` (10 new hand-written
  sanitized JSONL files: `agent_end_yielded.jsonl`,
  `agent_end_not_yielded_none.jsonl`, `agent_end_not_yielded_false.jsonl`,
  `agent_start.jsonl`, `turn_start.jsonl`, `turn_end.jsonl`, `session_settled.jsonl`,
  `prompt_result_completed_settled_1.jsonl`,
  `prompt_result_uncorrelated_settled_9.jsonl`,
  `prompt_result_aborted_settled_1.jsonl`); runner `tests/engine/run.sh`; scenario
  sections `### EN8`–`### EN11` in this file.
- **Focused command (runs all of EN1–EN11 in one suite):** `nix develop "path:$PWD" -c
  tests/engine/run.sh` from the worktree root; exits nonzero on any scenario mismatch.
- **Scope fences:** nothing is pinned about `ready` frames (E3 owns them); `yielded` and
  `settled` are pinned nullary outcomes. Scenario ids are `EN`-prefixed.

### EN8 — Yielding agent_end yields control, other lifecycle events emit nothing

- **Actor:** A protocol client driving the pure engine over a parsed session-event frame
  stream, calling `Engine.step` from `engine_check`.
- **Boundary:** `Engine.step` on the public `OmpRpc.Engine` surface.
- **Given:** A fresh `EngineState.new`; fixtures `agent_end_yielded.jsonl` (`agent_end`
  with `yielded := true`), `agent_end_not_yielded_none.jsonl` (`agent_end` with no
  `yielded` field), `agent_end_not_yielded_false.jsonl` (`agent_end` with
  `yielded := false`), `agent_start.jsonl`, `turn_start.jsonl`, and `turn_end.jsonl`,
  decoded through `decodeFrame`.
- **When:** Each decoded frame is fed to `Engine.step` from a fresh state.
- **Then:** The yielding `agent_end` yields exactly `[.yielded]` and leaves the state
  unchanged from `EngineState.new` with `settled == false`. Each non-yielding
  `agent_end` (absent and `false`) yields exactly `[]` and leaves the state unchanged.
  `agent_start`, `turn_start`, and `turn_end` each yield exactly `[]` and leave the
  state unchanged.
- **Why:** Only a yielding `agent_end` signals the yield transition; non-yielding agent
  endings and unrelated lifecycle events produce no outcome and no state change.

### EN9 — session_settled settles once and stays sticky

- **Actor:** A protocol client feeding repeated settlement events to the engine.
- **Boundary:** `Engine.step` on the public `OmpRpc.Engine` surface.
- **Given:** A fresh `EngineState.new`; fixture `session_settled.jsonl` decoded through
  `decodeFrame`.
- **When:** The `session_settled` frame is fed to `Engine.step`, then the same frame is
  fed a second time to the resulting state.
- **Then:** The first step yields exactly `[.settled]` and sets `state.settled` to
  `true`. The second step yields exactly `[]` and leaves the state unchanged from the
  state after the first step.
- **Why:** Settlement is reported once and the sticky flag suppresses any repeat.

### EN10 — sessionSettled appends after the frame's own outcome

- **Actor:** A protocol client feeding `prompt_result` frames carrying
  `sessionSettled := true` for accepted, unknown, and already-completed prompts.
- **Boundary:** `Engine.submit` and `Engine.step` on the public `OmpRpc.Engine`
  surface.
- **Given:** Fixture `prompt_result_completed_settled_1.jsonl` (id "1",
  `agentInvoked := true`, `status := completed`, `sessionSettled := true`); fixture
  `prompt_result_uncorrelated_settled_9.jsonl` (id "9", `status := completed`,
  `sessionSettled := true`); fixtures `prompt_result_completed_1.jsonl`
  (`sessionSettled := false`) and `prompt_result_aborted_settled_1.jsonl` (id "1",
  `status := aborted`, `sessionSettled := true`); a fresh `EngineState.new` per
  sub-case.
- **When:** In the accepted sub-case a prompt (message "hello") is submitted under id
  "1" and `prompt_result_completed_settled_1.jsonl` is fed. In the unknown-id sub-case
  `prompt_result_uncorrelated_settled_9.jsonl` is fed to a fresh state. In the stale
  sub-case a prompt is submitted under id "1", `prompt_result_completed_1.jsonl`
  completes it once, and then `prompt_result_aborted_settled_1.jsonl` is fed.
- **Then:** The accepted sub-case yields exactly
  `[.promptCompleted "1" (.result true .completed none), .settled]`. The unknown-id
  sub-case yields exactly
  `[.uncorrelatedFrame <prompt_result_uncorrelated_settled_9 frame>, .settled]`. The
  stale sub-case's settling step yields exactly
  `[.stalePromptCompletion "1" (.result true .aborted none), .settled]`. In every
  sub-case the settlement is appended after the frame's own outcome and the final state
  has `settled == true`.
- **Why:** A settling `prompt_result` reports its own completion, stale, or
  uncorrelated outcome first and then the single settled transition.

### EN11 — Mixed event stream reduces to its yield and settle transitions

- **Actor:** A protocol client replaying a scripted mixed session-event sequence through
  the engine.
- **Boundary:** `Engine.step` on the public `OmpRpc.Engine` surface.
- **Given:** A fresh `EngineState.new`; fixtures, decoded through `decodeFrame`, in
  order: `agent_start.jsonl`, `agent_end_yielded.jsonl`, `turn_start.jsonl`,
  `turn_end.jsonl`, `agent_end_not_yielded_none.jsonl`, `session_settled.jsonl`,
  `agent_end_yielded.jsonl`, `session_settled.jsonl`.
- **When:** The eight frames are fed to `Engine.step` in that order, threading the state
  from each step into the next.
- **Then:** The outcomes across all steps concatenate to exactly
  `[.yielded, .settled, .yielded]`, with no other outcome anywhere, and the final state
  has `settled == true`.
- **Why:** Across a realistic mixed event stream, only the yield and first-settlement
  transitions surface, and a later yield still reports while a repeated settlement stays
  silent.

## E3 decision record

Fields shared by scenarios EN12–EN16; each scenario's own section states its actor,
boundary, given, when, and observable outcome.

- **Reachability: `new surface` for each of EN12–EN16.** Base observation at revision
  `89e467fe34685c33b66b471619b8a8fc07721bc3`, extracted with
  `git archive 89e467fe34685c33b66b471619b8a8fc07721bc3 | tar -x -C <fresh temporary directory outside the repository>`:
  `OmpRpc/Engine.lean` exists and carries the E1/E2 correlation, completion, yield, and
  settlement surface, but no negotiation or capability boundary exists under any name.
  `EngineError` has no `protocolUnsupported` or `duplicateReady` constructor;
  `EngineState` has no `negotiated` or `supportsBashExcludeFromContext` field; the
  `ready` arm matches `maxFrameBytes` and `maxReassembledFrameBytes` only, updating the
  frame limit and assembler cap without reading `protocolVersion`,
  `supportedProtocolVersions`, or `supportsBashExcludeFromContext` and producing no
  reply; and `submit`'s `.bash params` arm renders `BashParams` verbatim without reading
  any state capability. A detector scanning `OmpRpc/Engine.lean` at that revision for
  `protocolUnsupported`, `duplicateReady`, `negotiated`, and
  `supportsBashExcludeFromContext` finds no match. Affirmative control for the same
  detector at that revision: it finds the E1/E2 surface `correlatedResponse`,
  `promptCompleted`, `settled`, and `EngineState.new` in `OmpRpc/Engine.lean`, and the
  pinned EN1–EN11 scenarios demonstrate that surface. No cut is constructed: the
  contract runs green against the current tree bytes.
- **Mock shape:** none. Every scenario drives pure library functions
  (`EngineState.new`, `Engine.submit`, `Engine.step`) over frames decoded from
  hand-written sanitized JSONL fixtures through the public `decodeFrame`, with expected
  frames and request parameters built in Lean from typed values. No scenario reaches a
  network, model, clock, or other external
  system; the only filesystem input is the suite's own fixtures.
- **Repository paths:** subject `OmpRpc/Engine.lean` (E3 delta); check source
  `tests/engine/EngineCheck.lean`; fixtures `tests/engine/fixtures/` (5 new hand-written
  sanitized JSONL files: `ready_v2_capability.jsonl`,
  `ready_v2_no_capability.jsonl`, `ready_v1_supported.jsonl`,
  `ready_v1_protocol_only.jsonl`, `response_negotiate_protocol_2.jsonl`); runner
  `tests/engine/run.sh`; scenario sections `### EN12`–`### EN16` in this file.
- **Focused command (runs all of EN1–EN16 in one suite):** `nix develop "path:$PWD" -c
  tests/engine/run.sh` from the worktree root; exits nonzero on any scenario mismatch.
- **Scope fences:** the earlier fences are consumed. `ready` behavior is pinned here,
  and `submit`'s bash `excludeFromContext` rendering is pinned in both the withheld and
  rendered cases; the `yielded` and `settled` nullary outcomes remain as pinned. Scenario
  ids are `EN`-prefixed.

### EN12 — Negotiation emitted when ready advertises v2

- **Actor:** A protocol client driving the pure engine over the server's first frame,
  calling `EngineState.new` and `Engine.step` from `engine_check`.
- **Boundary:** `Engine.step` on the public `OmpRpc.Engine` surface.
- **Given:** A fresh `EngineState.new`; fixture `ready_v2_capability.jsonl`, a `ready`
  frame advertising `supportedProtocolVersions [1, 2]` with `maxFrameBytes` `1048576`,
  `maxReassembledFrameBytes` `67108864`, and `supportsBashExcludeFromContext := true`,
  decoded through `decodeFrame`.
- **When:** The decoded `ready` frame is fed to `Engine.step`.
- **Then:** The step returns `.ok` with outcomes `[]` and replies exactly
  `[Frame.negotiate_protocol (some "1") { protocolVersion := 2 }]`. The resulting state
  records `negotiated == true`, `supportsBashExcludeFromContext == true`,
  `maxFrameBytes == 1048576`, `assembler.maxReassembledBytes == 67108864`, `nextId == 2`,
  and `pendingCommands == [("1", "negotiate_protocol")]`.
- **Why:** A ready frame that offers version 2 launches negotiation once under an
  engine-assigned correlation id, applies the advertised limits, and records the
  advertised bash capability.

### EN13 — Negotiation refused against a ready frame advertising only version 1

- **Actor:** A protocol client with a submitted command whose engine state receives a
  `ready` frame offering only version 1.
- **Boundary:** `Engine.submit` and `Engine.step` on the public `OmpRpc.Engine` surface.
- **Given:** A fresh `EngineState.new` with a submitted `bash` command (id "1"); fixtures
  `ready_v1_supported.jsonl` (offering only `supportedProtocolVersions [1]`) and
  `ready_v1_protocol_only.jsonl` (offering only `protocolVersion 1`), decoded through
  `decodeFrame`; fixture `response_bash_1.jsonl` as the affirmative control.
- **When:** Each v1-only `ready` frame is fed to `Engine.step` from the same submitted
  state; then the response for the previously submitted id "1" is fed to that same state.
- **Then:** Each `ready` step returns exactly `.error (.protocolUnsupported [1])`, and the
  refused step structurally carries no reply — the `Except` error carries no
  `EngineStep`, so no reply is emitted; the executed check pins this by exact error
  equality, which cannot hold alongside any reply. The caller-kept state is unchanged
  (still `negotiated == false`, with its pending command entry and counter intact) and
  usable: the affirmative control still correlates the submitted id "1" as
  `[.correlatedResponse "1" "bash" <frame>]`.
- **Why:** A server offering no version 2 is refused with the exact offered list, and the
  refusal leaves the caller's state intact and able to correlate existing commands.

### EN14 — Duplicate ready refused, never a second negotiation

- **Actor:** A protocol client that has already negotiated on a first `ready` and receives
  a second `ready`.
- **Boundary:** `Engine.step` on the public `OmpRpc.Engine` surface.
- **Given:** A fresh `EngineState.new` stepped first with `ready_v2_capability.jsonl` to
  reach EN12's negotiated state (`negotiated == true`, `nextId == 2`,
  `pendingCommands == [("1", "negotiate_protocol")]`); the same fixture as a second
  `ready`.
- **When:** The second `ready` frame is fed to `Engine.step` from the negotiated state.
- **Then:** The step returns exactly `.error .duplicateReady` with no reply and no
  outcome; the caller-kept state is unchanged (`negotiated == true`, `nextId == 2`,
  `pendingCommands == [("1", "negotiate_protocol")]`, no second negotiation and counter
  not consumed).
- **Why:** Negotiation is launched once per state; a repeated ready is refused without
  emitting or registering a second `negotiate_protocol`.

### EN15 — The negotiation response correlates

- **Actor:** A protocol client feeding the server's response to the engine's
  `negotiate_protocol` command.
- **Boundary:** `Engine.submit` and `Engine.step` on the public `OmpRpc.Engine` surface.
- **Given:** The negotiated state reached by stepping `ready_v2_capability.jsonl` from
  `EngineState.new`; fixture `response_negotiate_protocol_2.jsonl`, a success response
  with id "1", command `negotiate_protocol`, and `data` carrying `protocolVersion := 2`
  (decoded as `ResponseData.negotiateProtocol 2`), decoded through `decodeFrame`.
- **When:** The decoded response is fed to `Engine.step` from the negotiated state.
- **Then:** The step returns exactly outcomes `[.correlatedResponse "1"
  "negotiate_protocol" <frame>]`, binding the decoded response frame and the registered
  command name, and clears the pending entry (`pendingCommands == []`) while
  `negotiated` remains `true`.
- **Why:** The negotiation reply's response correlates through the same command table as
  any submitted request and retires its pending entry.

### EN16 — Capability-gated field withheld and rendered

- **Actor:** A host submitting a `bash` command carrying `excludeFromContext`.
- **Boundary:** `Engine.submit` on the public `OmpRpc.Engine` surface.
- **Given:** Three sub-cases, each starting from `EngineState.new`: before any `ready`,
  a `bash` request with `excludeFromContext := some true`; fixture
  `ready_v2_no_capability.jsonl` advertising `[1, 2]` with the capability absent,
  stepped from fresh, followed by the same request; and fixture
  `ready_v2_capability.jsonl` advertising the capability, stepped from fresh, followed
  by the same `some true` request and then a `bash` request with
  `excludeFromContext := none`.
- **When:** Each `bash` request is submitted via `Engine.submit` from its prepared state.
- **Then:** Before any `ready`, the rendered frame is exactly `Frame.bash (some "1")`
  with the command and `excludeFromContext := none` — withheld while still sent and
  registered (`pendingCommands == [("1", "bash")]`, `nextId == 2`). After the
  no-capability `ready` (which negotiated under id "1"), the rendered frame is exactly
  `Frame.bash (some "2")` with `excludeFromContext := none`, the assigned id "2" showing
  negotiation consumed the counter, and the entry registers as `("2", "bash")`. The
  preceding `ready` step's replies are exactly
  `[Frame.negotiate_protocol (some "1") { protocolVersion := 2 }]` with
  `supportsBashExcludeFromContext == false`, which is what the withheld rendering
  follows from. After
  the capability-advertising `ready`, the same `some true` request renders
  `Frame.bash (some "2")` with `excludeFromContext := some true` verbatim, and the
  caller-supplied `none` renders `excludeFromContext := none`, never invented to `some`.
- **Why:** Bash exclusion is withheld until the capability is advertised, while the
  command still sends and registers, and it is rendered verbatim once advertised without
  inventing a value for a caller who passed `none`.

## E4 decision record

Fields shared by scenarios EN17–EN18; each scenario's own section states its actor,
boundary, given, when, and observable outcome.

- **Sibling-field audit (observed basis only):** Observed basis (live `omp --mode rpc`
  capture, 2026-12-15): `completedAt` is end-only — present in the `message_end` frame's
  delivered message and absent from `message_start`'s message and every
  `text_delta`/`text_end` partial — so the reassembly of a faithful stream never carries
  it and the comparison excludes it from both sides. The capture's remaining metadata
  fields (`content`, `api`, `provider`, `model`, `usage`, `stopReason`, `timestamp`,
  `duration`, `ttft`) are byte-identical between the reassembly and the end frame. The
  error fields (`errorMessage`, `errorStatus`, `errorId`) are absent on both sides of the
  capture — unobserved, therefore excluded by nothing. Nothing is claimed beyond that
  capture; a future capture showing a partial carrying an audited field revises the
  audit and recomputes the exclusion.
- **Reachability: `red` for EN17 at base revision
  `c884392026fc71b9ea4bd8f79383ca9432035304`.** Base observation: the base's
  `message_end` arm compares `deliveredAssistant == assembled` exactly
  (`OmpRpc/Engine.lean:378-383`), while the faithful fixture's assembly carries
  `completedAt := none` and its end frame carries `completedAt := some 20`, so the base
  fires `.messageMismatch` after `.messageDelivered`. The base contains the engine, the
  accumulator, and every input the scenario needs. Expected failure: the exact-outcomes
  check observes `[.messageDelivered …, .messageMismatch …]` instead of
  `[.messageDelivered …]` — deterministic, pure single-threaded reduction.
- **Reachability: `red` by staged cut for EN18 at base revision
  `c884392026fc71b9ea4bd8f79383ca9432035304`.** At the uncut base the scenario passes,
  because the base's exact comparison fires a mismatch for both divergent fixtures. The
  red is staged to demonstrate dependence on metadata-comparison coverage: in an
  extracted base copy, the `message_end` arm's `same :=` computation is replaced with a
  content-only comparison (`deliveredAssistant.content == assembled.content`),
  disabling exactly the metadata coverage. Expected failure under the cut: the
  usage-divergence sub-case emits only `[.messageDelivered …]` and the scenario fails at
  its own exact-outcomes assertion. Cut checks: *reachable* — the disabled metadata
  comparison is the caller on the boundary path the scenario drives (`Engine.step` →
  `.message_end` arm); *inert on existing contracts* — M6's divergence is content
  (text), which the content-only cut still catches; M5's conforming stream fires no
  mismatch either way; EN1–EN16 drive no message frames — `bash tests/message/run.sh`
  and the engine suite under the cut leave their existing outcomes unchanged;
  *deterministic* — pure reduction, no thread or scheduler involvement.
- **Mock shape:** none. Every scenario drives pure library functions (`EngineState.new`,
  `Engine.step`) over frames decoded from hand-written sanitized JSONL fixtures through
  the public `decodeFrame`, with expected typed messages built in Lean. No scenario
  reaches a network, model, clock, or other external system; the only filesystem input is
  the suite's own fixtures.
- **Repository paths:** subject `OmpRpc/Engine.lean` and `OmpRpc/Message.lean`; check
  source `tests/engine/EngineCheck.lean`; fixtures `tests/engine/fixtures/` (3 new
  hand-written sanitized JSONL files: `message_stream_completed.jsonl`,
  `message_stream_divergent_content.jsonl`, `message_stream_divergent_usage.jsonl`);
  runner `tests/engine/run.sh`; scenario sections `### EN17`–`### EN18` in this file.
- **Focused command (runs all of EN1–EN18 in one suite):** `nix develop "path:$PWD" -c
  tests/engine/run.sh` from the worktree root; exits nonzero on any scenario mismatch.
- **Scope fences:** the earlier fences are consumed, and this record's fences are
  consumed by the E5 record below: E5 adds the `EngineOutcome.messageDelta`
  constructor and amends this record's EN17/EN18 exact-outcome expectations to carry
  the four leading delta outcomes, while the delivered, no-mismatch, and unmasked
  assembly assertions those scenarios pin are unchanged in substance. The end-only
  `completedAt` exclusion and the unmasked assembly payload remain pinned here. The
  message-area M5/M6 contracts keep their delivered/no-mismatch/assembly substance;
  their message-update expectations gain the delta outcomes per the re-pin-where-new
  grant (roadmap revision 8, conductor grant).

### EN17 — Faithful stream with end-only completedAt delivers without a mismatch

- **Actor:** A protocol client consuming a scripted assistant-message stream whose deltas
  reassemble exactly to the end frame's message apart from the end-only completion stamp.
- **Boundary:** `Engine.step` on the public `OmpRpc.Engine` surface.
- **Given:** A fresh `EngineState.new`; fixture `message_stream_completed.jsonl`, six
  frames sharing `messageId` `msg-1`: `message_start` (assistant, content `[]`, api
  `anthropic-messages`, provider `p1`, model `m1`, usage all zeros with zero costs,
  stopReason `stop`, timestamp `10`, duration `5`, ttft `1`); `text_start` (contentIndex
  `0`); two `text_delta` frames splitting `hello world`; `text_end` (contentIndex `0`,
  content `hello world`) — every partial snapshot carries the same metadata without
  `completedAt`; and `message_end` delivering the same assistant message plus
  `completedAt` `20`.
- **When:** The six frames are decoded through `decodeFrame` and stepped in order from
  `EngineState.new`, threading the state from each step into the next.
- **Then:** Every step succeeds with no reply; the collected outcomes are exactly the
  four raw deltas of the fixture — `.messageDelta (some "msg-1") <text_start event>`,
  `.messageDelta (some "msg-1") (.textDelta 0 "hello" <partial>)`,
  `.messageDelta (some "msg-1") (.textDelta 0 " world" <partial>)`, and
  `.messageDelta (some "msg-1") <text_end event>` — followed by
  `[.messageDelivered (some "msg-1") <end-frame message>]` — no `.messageMismatch`
  anywhere; the delivered message equals the expected typed assistant message including
  `completedAt := some 20` (full operand equality); the pure
  `AssistantMessageAccumulator` assembly over the stream's `message_update` events is
  asserted as its own check to equal the delivered message in every field except
  `completedAt`, with the assembly carrying `none`; after the final step the in-flight
  assembly under `msg-1` is absent and the state equals `EngineState.new`.
- **Why:** A reassembly faithful to the streamed deltas is not a mismatch merely because
  omp stamps `completedAt` only at completion.

### EN18 — Genuine divergence outside the end-only stamp still fires

- **Actor:** A protocol client consuming scripted assistant-message streams whose end
  frames genuinely diverge from the delta reassembly.
- **Boundary:** `Engine.step` on the public `OmpRpc.Engine` surface.
- **Given:** Two fixtures, each six frames sharing `messageId` `msg-1`: sub-case (a)
  `message_stream_divergent_content.jsonl`, identical to EN17's stream except the
  `message_end` text is `goodbye world` with `completedAt` `20`; sub-case (b)
  `message_stream_divergent_usage.jsonl`, identical except the `message_end` usage
  `output` is `30` where the deltas accumulate `0`, with `completedAt` `20` and
  duration/ttft unchanged.
- **When:** Each fixture's six frames are decoded through `decodeFrame` and stepped in
  order from a fresh `EngineState.new`, threading the state from each step into the next.
- **Then:** For each sub-case every step succeeds with no reply, and the collected
  outcomes are exactly the fixture's four raw deltas — `.messageDelta (some "msg-1")`
  for `text_start`, the `"hello"` and `" world"` `text_delta` events, and `text_end` —
  followed by
  `[.messageDelivered (some "msg-1") <end-frame message>, .messageMismatch (some "msg-1") <assembled>]`
  in that order, binding the end frame's own message and the faithful assembly; the
  mismatch outcome's `assembled` equals the pure `AssistantMessageAccumulator` assembly
  of its stream's `message_update` events (unmasked, carrying `completedAt := none`) and
  its `messageId` equals the frame's; after each stream the in-flight assembly under
  `msg-1` is absent and the state equals `EngineState.new`.
- **Why:** The exclusion is bounded to the audited end-only stamp; divergence in content
  or in a non-end-only metadata field is still observed, so a blanket or content-only
  comparison cannot pass silently.

## E5 decision record — raw streaming deltas

Fields shared by scenarios EN19–EN20 and the EN18 amendment; each scenario's own section
states its actor, boundary, given, when, and observable outcome.

- **Reachability: `new surface` for EN19 and EN20; EN18 amendment `new surface` (added
  expectation only).** Base observation at revision
  `88c89d96866924b338f66096f579613447c20126`, extracted with
  `git archive 88c89d96866924b338f66096f579613447c20126 | tar -x -C <fresh temporary
  directory outside the repository>`: `OmpRpc/Engine.lean` carries the
  `message_start`/`message_update`/`message_end` reduction and
  `EngineOutcome.messageDelivered`/`.messageMismatch`, but has no outcome carrying an
  individual streaming delta under any name — the `message_update` arm applies the
  assistant event to `EngineState.messageAssembly` and returns `outcomes := []`. A
  detector scanning `OmpRpc/Engine.lean` at that revision for `messageDelta` finds no
  match. Affirmative control for the same detector: it finds the `message_update`
  handler (`OmpRpc/Engine.lean:390`), `EngineOutcome.messageDelivered` (`:157`), and
  `EngineOutcome.messageMismatch` (`:163`), and the pinned EN17–EN18 and M5–M6 scenarios
  demonstrate that streaming boundary — EN17–EN18 as amended by this record and M5/M6
  with their re-pinned message-update expectations per the consumed E4 fences above.
  Compile-safe base probes against that revision
  observed, in the terms of the scenario outcomes: EN19 stepping the six frames of
  `message_stream_completed.jsonl` yields exactly
  `[.messageDelivered (some "msg-1") <end message>]` with zero replies and a fresh
  final state — one delivered outcome, zero fragment-bearing outcomes, and the observed
  `messageDelivered` proves the detector works; EN18(a) and EN18(b) stepping their six
  frames yield exactly
  `[.messageDelivered (some "msg-1") <end frame message>, .messageMismatch (some "msg-1") <assembled>]`
  — the pair is observed and zero fragment events precede it; EN20's orphan
  `message_update` with `.textDelta` and `messageId := none` yields `outcomes == []`
  with the assembly applied and no reply, and the MessageCheck orphan check — at that
  revision labeled "orphan message_update applies without outcome", re-pinned under
  the roadmap-revision-8 conductor grant to "orphan message_update applies and emits
  its raw delta" — pins that absence.
  No cut is constructed: the
  contract runs green against the final bytes. EN17's faithful-stream exact-outcome
  expectation is amended alongside EN18 to include the same four leading
  `messageDelta` outcomes now that each `message_update` emits one; its delivered
  message, no-mismatch, and assembly assertions are unchanged.
- **Mock shape:** none. Every scenario drives pure library functions (`EngineState.new`,
  `Engine.step`) over frames decoded from existing hand-written sanitized JSONL
  fixtures through the public `decodeFrame`, or `message_update` frames built in Lean
  from typed values. No scenario reaches a network, model, clock, or other external
  system; the only filesystem input is the suite's own fixtures.
- **Repository paths:** subject `OmpRpc/Engine.lean`; check source
  `tests/engine/EngineCheck.lean`; existing fixtures
  `tests/engine/fixtures/message_stream_completed.jsonl`,
  `tests/engine/fixtures/message_stream_divergent_content.jsonl`, and
  `tests/engine/fixtures/message_stream_divergent_usage.jsonl`; runner
  `tests/engine/run.sh`; scenario sections `### EN19`–`### EN20` and the EN18 amendment
  in this file.
- **Focused command (runs EN1–EN20 in one suite):** `nix develop "path:$PWD" -c
  tests/engine/run.sh` from the worktree root; exits nonzero on any mismatch.
- **Scope fences:** no new engine outcome is added beyond
  `EngineOutcome.messageDelta`; message reassembly, mismatch detection, and the
  `message_end` delivery path keep their pinned EN17–EN18 behavior. Scenario ids are
  `EN`-prefixed.

### EN18 amendment — Divergent streams emit the raw deltas before the delivered/mismatch pair

- **Added expectation for EN18(a) and EN18(b):** For each divergent fixture the
  collected outcomes are exactly
  `[.messageDelta (some "msg-1") <text_start>, .messageDelta (some "msg-1") (.textDelta 0 "hello" <partial>), .messageDelta (some "msg-1") (.textDelta 0 " world" <partial>), .messageDelta (some "msg-1") <text_end>, .messageDelivered (some "msg-1") <end-frame message>, .messageMismatch (some "msg-1") <assembled>]`
  in that order, with full typed values for every event and the existing delivered and
  mismatch operand bindings retained. Base observation: as recorded above, each
  divergent fixture yields exactly the delivered/mismatch pair at `88c89d9` with zero
  fragment events.

### EN19 — Raw delta sequence over a faithful text stream

- **Actor:** A protocol client consuming a scripted faithful assistant-message stream
  through the pure engine.
- **Boundary:** `Engine.step` on the public `OmpRpc.Engine` surface.
- **Given:** A fresh `EngineState.new`; the six frames of existing fixture
  `message_stream_completed.jsonl` sharing `messageId` `msg-1`: `message_start`;
  `text_start` at contentIndex `0`; two `text_delta` frames carrying `"hello"` and
  `" world"`; `text_end` at contentIndex `0` with content `"hello world"`; and a matching
  `message_end` delivering the same assistant message plus `completedAt` `20`.
- **When:** The six decoded frames are fed to `Engine.step` in order, threading the state
  from each step into the next.
- **Then:** Every step succeeds with no reply; the collected outcomes are exactly
  `[.messageDelta (some "msg-1") <text_start event>, .messageDelta (some "msg-1") (.textDelta 0 "hello" <partial>), .messageDelta (some "msg-1") (.textDelta 0 " world" <partial>), .messageDelta (some "msg-1") <text_end event>, .messageDelivered (some "msg-1") <end message>]`
  in that order, binding each full typed event and the frame's `messageId`; the fixture's
  update events are asserted to equal the typed expected event sequence; the final state
  equals `EngineState.new`.
- **Why:** Each assistant `message_update` surfaces its exact typed event as one
  `messageDelta` outcome bound to the frame's `messageId`, followed by the delivered
  message at `message_end`; `message_start` stays outcomeless.

### EN20 — Orphan thinking and tool-call deltas pass through

- **Actor:** A protocol client feeding orphan `message_update` frames carrying thinking
  and tool-call deltas to the pure engine.
- **Boundary:** `Engine.step` on the public `OmpRpc.Engine` surface.
- **Given:** Two `message_update` frames built in Lean from typed values, each with
  `messageId := none`: one carrying
  `.thinkingDelta 0 "think" <partial>` with a partial thinking content block, and one
  carrying `.toolCallDelta 0 "{\"command\":\"ls\"}" <partial>` with a partial tool-call
  content block.
- **When:** Each frame is fed to `Engine.step` from a fresh `EngineState.new`.
- **Then:** Each step emits exactly one outcome
  `[.messageDelta none <exact event>]` with no reply, and the state's
  `messageAssembly` equals the pure
  `AssistantMessageAccumulator.new.apply none <event>` and holds an assembled message
  for `none`.
- **Why:** Orphan deltas without a prior `message_start` still surface their exact typed
  event with `messageId := none` while applying to the accumulator exactly as before.

## E6 decision record — tier-3 envelope observer

Fields shared by scenarios EN21–EN28; each scenario's own section states its actor,
boundary, given, when, and observable outcome.

- **Reachability: `new surface` for EN21–EN28.** Base observation at revision
  `0aaacf56aac0a035a7549ff6ef8a46941e55998c`, extracted with
  `git archive 0aaacf56aac0a035a7549ff6ef8a46941e55998c | tar -x -C <fresh temporary
  directory outside the repository>`: `OmpRpc/Wire.lean`'s decode dispatch falls
  through to `unknown_frame` carrying the whole frame object, and `OmpRpc/Engine.lean`'s
  `handleFrame` maps every unrecognized frame — `unknown_frame` included — to no
  outcome via its catch-all arm, so a tier-3 frame produces no engine outcome and no
  session event, and the typed envelope does not exist under any name. A detector
  scanning the extracted base's `OmpRpc/` for the seven tier-3 wire names
  (`model_changed`, `thinking_level_changed`, `retry_fallback_applied`,
  `retry_fallback_succeeded`, `auto_retry_start`, `auto_retry_end`,
  `extension_ui_request`) finds no match; the affirmative control for the same detector
  finds the `set_auto_retry` command name, proving the detector works. Compile-safe
  base probe: stepping a `Frame.unknown_frame` object whose `type` member is
  `"model_changed"` through the base `Engine.step` on `EngineState.new` observes
  `outcomes == []`, while the pinned EN8/EN9 settlement scenarios demonstrate the same
  step path observes outcomes when one exists. No cut is constructed: the contract runs
  green against the final bytes.
- **Mock shape:** none. Every scenario drives pure library functions (`EngineState.new`,
  `Engine.step`) over frames decoded from hand-written sanitized JSONL fixtures through
  the public `decodeFrame`. No scenario reaches a network, model, clock, or other
  external system; the only filesystem input is the suite's own fixtures.
- **Repository paths:** subject `OmpRpc/Engine.lean` (the tier-3 observer:
  `Tier3EventKind`, `Tier3EventKind.ofWireName?`, `EngineOutcome.tier3Event`, and the
  `handleFrame` arm for `.unknown_frame`); check source `tests/engine/EngineCheck.lean`;
  fixtures `tests/engine/fixtures/event_<wire_name>.jsonl` (seven) and
  `tests/engine/fixtures/event_unknown_kind.jsonl`; runner `tests/engine/run.sh`;
  scenario sections `### EN21`–`### EN28` in this file.
- **Focused command (runs EN1–EN28 in one suite):** `nix develop "path:$PWD" -c
  tests/engine/run.sh` from the worktree root; exits nonzero on any mismatch.
- **Scope fences:** the seven named kinds are the only frames the observer lifts;
  every other `unknown_frame` — unmapped `type`, missing or non-string `type`,
  non-object frame — keeps the pre-existing behavior (no outcome, state unchanged).
  Frame-level decoding (`OmpRpc/Wire.lean`) is untouched; tier-1 and tier-2 decoding
  unchanged. No existing scenario's expectation changes; the only `EngineCheck.lean`
  change is the compile-only `outcomeStr` arm. Scenario ids are `EN`-prefixed.

### EN21 — A `model_changed` frame surfaces through the tier-3 envelope

- **Actor:** A protocol client stepping a decoded frame through the public
  `Engine.step`.
- **Boundary:** The returned `EngineStep.outcomes`, with `EngineStep.replies` and the
  next state as absence assertions.
- **Given:** One-line fixture `event_model_changed.jsonl`,
  `{"type":"model_changed","model":"demo-model"}`.
- **When:** The line's bytes are decoded with `decodeFrame defaultMaxFrameBytes`,
  yielding `.unknown_frame raw`, and the decoded frame is stepped through
  `Engine.step` on `EngineState.new`.
- **Then:** The step yields exactly `[.tier3Event .modelChanged raw]` by full operand
  equality: the kind operand is the literal `.modelChanged` constructor, the frame's
  `type` member equals `some (.str "model_changed")`, and the payload operand equals
  the decoded frame's own `raw` — the whole frame object including its `type` member,
  compared against the decoded value rather than a retyped fixture copy. The step
  emits no replies and leaves the state equal to `EngineState.new`.
- **Why:** A named tier-3 event is observed by pattern match on the typed constructor,
  never by re-parsing the raw JSON in the payload.

### EN22 — A `thinking_level_changed` frame surfaces through the tier-3 envelope

- **Actor:** A protocol client stepping a decoded frame through the public
  `Engine.step`.
- **Boundary:** The returned `EngineStep.outcomes`, with `EngineStep.replies` and the
  next state as absence assertions.
- **Given:** One-line fixture `event_thinking_level_changed.jsonl`,
  `{"type":"thinking_level_changed","thinkingLevel":"high"}`.
- **When:** The line's bytes are decoded with `decodeFrame defaultMaxFrameBytes`,
  yielding `.unknown_frame raw`, and the decoded frame is stepped through
  `Engine.step` on `EngineState.new`.
- **Then:** The step yields exactly `[.tier3Event .thinkingLevelChanged raw]` by full
  operand equality: the kind operand is the literal `.thinkingLevelChanged`
  constructor, the frame's `type` member equals `some (.str "thinking_level_changed")`,
  and the payload operand equals the decoded frame's own `raw` — the whole frame
  object including its `type` member, compared against the decoded value rather than a
  retyped fixture copy. The step emits no replies and leaves the state equal to
  `EngineState.new`.
- **Why:** A named tier-3 event is observed by pattern match on the typed constructor,
  never by re-parsing the raw JSON in the payload.

### EN23 — A `retry_fallback_applied` frame surfaces through the tier-3 envelope

- **Actor:** A protocol client stepping a decoded frame through the public
  `Engine.step`.
- **Boundary:** The returned `EngineStep.outcomes`, with `EngineStep.replies` and the
  next state as absence assertions.
- **Given:** One-line fixture `event_retry_fallback_applied.jsonl`,
  `{"type":"retry_fallback_applied","attempt":1}`.
- **When:** The line's bytes are decoded with `decodeFrame defaultMaxFrameBytes`,
  yielding `.unknown_frame raw`, and the decoded frame is stepped through
  `Engine.step` on `EngineState.new`.
- **Then:** The step yields exactly `[.tier3Event .retryFallbackApplied raw]` by full
  operand equality: the kind operand is the literal `.retryFallbackApplied` constructor,
  the frame's `type` member equals `some (.str "retry_fallback_applied")`, and the
  payload operand equals the decoded frame's own `raw` — the whole frame object
  including its `type` member, compared against the decoded value rather than a
  retyped fixture copy. The step emits no replies and leaves the state equal to
  `EngineState.new`.
- **Why:** A named tier-3 event is observed by pattern match on the typed constructor,
  never by re-parsing the raw JSON in the payload.

### EN24 — A `retry_fallback_succeeded` frame surfaces through the tier-3 envelope

- **Actor:** A protocol client stepping a decoded frame through the public
  `Engine.step`.
- **Boundary:** The returned `EngineStep.outcomes`, with `EngineStep.replies` and the
  next state as absence assertions.
- **Given:** One-line fixture `event_retry_fallback_succeeded.jsonl`,
  `{"type":"retry_fallback_succeeded","attempt":2}`.
- **When:** The line's bytes are decoded with `decodeFrame defaultMaxFrameBytes`,
  yielding `.unknown_frame raw`, and the decoded frame is stepped through
  `Engine.step` on `EngineState.new`.
- **Then:** The step yields exactly `[.tier3Event .retryFallbackSucceeded raw]` by full
  operand equality: the kind operand is the literal `.retryFallbackSucceeded`
  constructor, the frame's `type` member equals
  `some (.str "retry_fallback_succeeded")`, and the payload operand equals the decoded
  frame's own `raw` — the whole frame object including its `type` member, compared
  against the decoded value rather than a retyped fixture copy. The step emits no
  replies and leaves the state equal to `EngineState.new`.
- **Why:** A named tier-3 event is observed by pattern match on the typed constructor,
  never by re-parsing the raw JSON in the payload.

### EN25 — An `auto_retry_start` frame surfaces through the tier-3 envelope

- **Actor:** A protocol client stepping a decoded frame through the public
  `Engine.step`.
- **Boundary:** The returned `EngineStep.outcomes`, with `EngineStep.replies` and the
  next state as absence assertions.
- **Given:** One-line fixture `event_auto_retry_start.jsonl`,
  `{"type":"auto_retry_start","attempt":1,"delayMs":500}`.
- **When:** The line's bytes are decoded with `decodeFrame defaultMaxFrameBytes`,
  yielding `.unknown_frame raw`, and the decoded frame is stepped through
  `Engine.step` on `EngineState.new`.
- **Then:** The step yields exactly `[.tier3Event .autoRetryStart raw]` by full operand
  equality: the kind operand is the literal `.autoRetryStart` constructor, the frame's
  `type` member equals `some (.str "auto_retry_start")`, and the payload operand equals
  the decoded frame's own `raw` — the whole frame object including its `type` member,
  compared against the decoded value rather than a retyped fixture copy. The step
  emits no replies and leaves the state equal to `EngineState.new`.
- **Why:** A named tier-3 event is observed by pattern match on the typed constructor,
  never by re-parsing the raw JSON in the payload.

### EN26 — An `auto_retry_end` frame surfaces through the tier-3 envelope

- **Actor:** A protocol client stepping a decoded frame through the public
  `Engine.step`.
- **Boundary:** The returned `EngineStep.outcomes`, with `EngineStep.replies` and the
  next state as absence assertions.
- **Given:** One-line fixture `event_auto_retry_end.jsonl`,
  `{"type":"auto_retry_end","attempt":1}`.
- **When:** The line's bytes are decoded with `decodeFrame defaultMaxFrameBytes`,
  yielding `.unknown_frame raw`, and the decoded frame is stepped through
  `Engine.step` on `EngineState.new`.
- **Then:** The step yields exactly `[.tier3Event .autoRetryEnd raw]` by full operand
  equality: the kind operand is the literal `.autoRetryEnd` constructor, the frame's
  `type` member equals `some (.str "auto_retry_end")`, and the payload operand equals
  the decoded frame's own `raw` — the whole frame object including its `type` member,
  compared against the decoded value rather than a retyped fixture copy. The step
  emits no replies and leaves the state equal to `EngineState.new`.
- **Why:** A named tier-3 event is observed by pattern match on the typed constructor,
  never by re-parsing the raw JSON in the payload.

### EN27 — An `extension_ui_request` frame surfaces through the tier-3 envelope

- **Actor:** A protocol client stepping a decoded frame through the public
  `Engine.step`.
- **Boundary:** The returned `EngineStep.outcomes`, with `EngineStep.replies` and the
  next state as absence assertions.
- **Given:** One-line fixture `event_extension_ui_request.jsonl`,
  `{"type":"extension_ui_request","requestId":"req-1","title":"Choose a provider"}`.
- **When:** The line's bytes are decoded with `decodeFrame defaultMaxFrameBytes`,
  yielding `.unknown_frame raw`, and the decoded frame is stepped through
  `Engine.step` on `EngineState.new`.
- **Then:** The step yields exactly `[.tier3Event .extensionUiRequest raw]` by full
  operand equality: the kind operand is the literal `.extensionUiRequest` constructor,
  the frame's `type` member equals `some (.str "extension_ui_request")`, and the
  payload operand equals the decoded frame's own `raw` — the whole frame object
  including its `type` member, compared against the decoded value rather than a
  retyped fixture copy. The step emits no replies and leaves the state equal to
  `EngineState.new`.
- **Why:** A named tier-3 event is observed by pattern match on the typed constructor,
  never by re-parsing the raw JSON in the payload.

### EN28 — Unknown kinds keep the no-outcome envelope

- **Actor:** A protocol client stepping a decoded frame through the public
  `Engine.step`.
- **Boundary:** The returned `EngineStep.outcomes`, with `EngineStep.replies` and the
  next state as absence assertions.
- **Given:** One-line fixture `event_unknown_kind.jsonl`,
  `{"type":"quantum_sync","detail":"not-a-tier-3-event"}`, and, additionally, a
  non-object unknown frame constructed in Lean,
  `Frame.unknown_frame (.str "hello")`.
- **When:** The fixture's bytes are decoded with `decodeFrame defaultMaxFrameBytes`,
  yielding `.unknown_frame raw`, and both frames are stepped through `Engine.step` on
  `EngineState.new`.
- **Then:** The fixture step yields `outcomes == []`, `replies == []`, and a state
  equal to `EngineState.new`; the non-object unknown frame yields no outcome as well,
  with no replies and the state unchanged.
- **Why:** The observer lifts only the seven named kinds; genuinely unknown kinds keep
  the existing envelope (no outcome), so an application's fallback pattern-match still
  catches what the observer does not name.

Affirmative control in the same run: EN21's named-kind fixture produces exactly one
`.tier3Event` outcome through the same step path and the same assertion helper, so the
absence asserted here is a detected absence, not a detector that matches nothing.

## E7 decision record — tool-result delivery

Fields shared by scenarios EN29–EN31; each scenario's own section states its actor,
boundary, given, when, and observable outcome.

- **Rule:** a `message_end` whose message is a `toolResult` is delivered whether or not
  an assembly is in flight for its `messageId`. A tool result is never streamed as
  deltas, so there is nothing to compare: it fires no `messageMismatch`, and it neither
  consumes nor changes an in-flight assistant assembly.
- **Other roles:** the rule covers `toolResult` only. An orphan assistant `message_end`
  still emits nothing (pinned by M5). User, developer, custom and the remaining roles
  keep their behavior too: they are the host's own input or session records rather than
  the result of a step the host is waiting on, and delivering them would add an event to
  every prompt for existing hosts.
- **Reachability: `red` for EN29, EN30 and EN31's tool-result step at base revision
  `29dc158cf5e15a89cab2ef708e4d849e4e0d6795`.** The base's `message_end` arm emits
  nothing when `messageAssembly.assemble?` is `none`, and otherwise delivers the message
  with a `messageMismatch` and forgets the assembly. EN31's user-message step is green at
  the base and is the control that the rule is not wider than stated.
- **Mock shape:** none. Every scenario drives `Engine.step` over frames decoded from
  hand-written sanitized JSONL fixtures through the public `decodeFrame`, re-keyed to
  another `messageId` in Lean where stated, or built from typed values.
- **Repository paths:** subject `OmpRpc/Engine.lean`; check source
  `tests/engine/EngineCheck.lean`; fixtures
  `tests/engine/fixtures/tool_result_message.jsonl` (new) and
  `tests/engine/fixtures/message_stream_completed.jsonl`; runner `tests/engine/run.sh`.
- **Focused command (runs EN1–EN31 in one suite):** `nix develop "path:$PWD" -c tests/engine/run.sh` from the worktree root; exits nonzero on any mismatch.
- **Scope fences:** assistant reassembly, mismatch detection and delivery keep their
  pinned EN17–EN20 and M5–M6 behavior. Scenario ids are `EN`-prefixed.

### EN29 — A tool result is delivered once between the assistant messages around it

- **Actor:** A protocol client consuming an agent loop with one tool call.
- **Boundary:** `Engine.step` on the public `OmpRpc.Engine` surface.
- **Given:** A fresh `EngineState.new`; the six frames of `message_stream_completed.jsonl`
  (`msg-1`); the `message_start` and `message_end` of `tool_result_message.jsonl`
  (`msg-2`, a `toolResult` whose `details` holds a nested array, objects and a `null`);
  and the six assistant frames again, re-keyed to `msg-3`.
- **When:** The fourteen frames are stepped in order, threading the state.
- **Then:** The outcomes are exactly the four `msg-1` deltas, `messageDelivered` for
  `msg-1`, one `.messageDelivered (some "msg-2") (.toolResult <result>)` equal in every
  field including `details`, the four `msg-3` deltas, and `messageDelivered` for `msg-3`.
  There is no `messageMismatch` and no reply, and the final state equals
  `EngineState.new`.
- **Why:** A host receives a tool's structured result in the stream, in order, without
  fetching the messages after the turn.

### EN30 — A tool result leaves an open assistant stream alone

- **Actor / boundary:** as EN29.
- **Given:** The first five frames of `message_stream_completed.jsonl`, the two
  tool-result frames, and the assistant `message_end`, all with `messageId := none`.
- **When:** The frames are stepped in that order.
- **Then:** The tool-result frames emit exactly
  `[.messageDelivered none (.toolResult <result>)]` and leave the state equal to the one
  before them, with the assistant assembly still present; the assistant `message_end`
  then emits exactly its `messageDelivered`, with no `messageMismatch`.
- **Why:** `messageId` is optional on the wire, so a tool result can share the key of an
  assistant stream; it must not be compared with that stream or discard it.

### EN31 — Only tool results are delivered without an in-flight assembly

- **Actor / boundary:** as EN29.
- **Given:** A user message's `message_start` and `message_end`; and, separately, the
  tool-result `message_end` without its `message_start`.
- **When:** Each sequence is stepped from a fresh `EngineState.new`.
- **Then:** The user message emits nothing and leaves the state fresh; the tool result
  emits exactly one `messageDelivered` with the full message.
- **Why:** Delivery of a tool result depends only on its end frame, and other roles gain
  no new event.
