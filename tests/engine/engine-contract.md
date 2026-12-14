# Session engine behavior checks

The behavior checks under `tests/engine/` drive the public `EngineState.new`,
`Engine.submit`, `Engine.step`, `EngineOutcome`, `EngineRequest`, and `EngineError`
surface of `OmpRpc.Engine`. They are deterministic, call no network or model, use
hand-written sanitized JSONL fixtures from `tests/engine/fixtures/` decoded through the
public `decodeFrame`, and build frames in Lean from typed values where a fixture would be
noise. `tests/engine/run.sh` builds the library and check executable and exits nonzero on
any mismatch.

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
  in `OmpRpc/Chunk.lean`, and the `Frame` constructors in `OmpRpc/Value.lean`; the only
  "engine" occurrences are prose mentions in `ROADMAP.md` and `README.md`. No cut is
  constructed: the contract runs green against the current tree bytes.
- **Mock shape:** none. Every scenario drives pure library functions
  (`EngineState.new`, `Engine.submit`, `Engine.step`) over frames decoded from
  hand-written sanitized JSONL fixtures through the public `decodeFrame` or built in Lean
  from typed values. No scenario reaches a network, model, clock, or other external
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
  `EN`-prefixed to stay distinct from ledger ids.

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
