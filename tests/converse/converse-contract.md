# Converse behavior checks

The behavior checks under `tests/converse/` drive the public pure `Converse.submit` and
`Converse.step` entry points of `OmpRpc.Converse` over deterministic scripted frames and
hand-written sanitized JSONL fixtures. They call no network, model, clock, or real child
process, and use no callbacks — observations are the typed event lists the entry points
return. `tests/converse/run.sh` builds the library and check executable and exits
nonzero on any mismatch.

This file is the L1 decision record (planner-owned). The scenarios CV1–CV10 and fixtures
below are the contract surface it approves; the red/green observation against the base
is the contract-runner's report, recorded on the run, not here.

## Decision record (shared by CV1–CV10; each scenario's section states its given, when, then, and why)

- **Source:** user's initial message
  (/home/maren/.omp/agent/retro-journal/2026-12-15-sc-omp-rpc-lean-dag-0-1-0-1309-p11.request.md#user:1)
  "the full tier-1 command surface (prompts, steers, follow-ups, aborts, bash, subagent
  operations) submitted at any time over one child process with an arbitrary session
  lifetime, each command id-correlated with exactly-once completion and out-of-order
  safe, with non-blocking submission and observation" — and, for CV4/CV8's reuse
  assertions, "per-command typed failures leave the session reusable" (same record).
- **Reachability: `new surface`.** Base observation at revision
  `7de7b2cc51387b8f2ba9d5b7ac7507b3e4a51297` (the item base, extracted with
  `git archive 7de7b2cc51387b8f2ba9d5b7ac7507b3e4a51297 | tar -x -C <fresh temporary
  directory outside the repository>`): `OmpRpc/Converse.lean` and `tests/converse/` are
  absent, and no async driver boundary exists under any name — the engine correlates
  frames but exposes no submission registry, no queued typed observation events, and no
  full-surface command renderer. A detector scanning the base tree for `Converse.submit`,
  `Converse.step`, `ConverseState`, `ConverseRequest`, `ConverseEvent`, `ConverseError`,
  `ConverseStep`, and `SubmissionRecord` finds no match. Affirmative control for the same
  detector: it finds `Engine.submit`, `Engine.step`, `decodeFrame`, `encodeFrame`, the
  `Frame` constructors, and `SessionHooks` at that revision. No cut is constructed: the
  contract runs green against the current tree bytes.
- **Mock shape:** no external system is reached. Inputs are typed values built in Lean
  and frames decoded from hand-written sanitized JSONL fixtures read by this harness only
  (its sole `IO` use, alongside printing); there is no clock, child, network, model, or
  callback. Determinism comes from pure entry points over scripted frames.
- **Relational assertions:** a returned frame asserts by exact equality against the
  expected public `Frame` constructor call built from the same params; the completion
  registry's command name asserts against the wire name derived from the expected frame
  by the harness's exhaustive `frameType` matcher (never retyped beside the actual
  frame), so a registry label that diverges from the wire type fails; exactly-once
  asserts by counted predicates (`completedCount`/`promptCompletedCount` == 1) beside a
  stale event asserted for the duplicate; every event-list assertion binds the
  correlation id, the command name, and the full frame together, so a token-preserving
  near-miss (same id, wrong command; same command, wrong id) fails.
- **Repository paths:** subject `OmpRpc/Converse.lean` and the one `OmpRpc.lean` facade
  line; check source `tests/converse/ConverseCheck.lean`; scenario record
  `tests/converse/converse-contract.md`; fixtures `tests/converse/fixtures/` (15
  hand-written sanitized JSONL files); runner `tests/converse/run.sh`; package files
  `tests/converse/lakefile.lean`, `tests/converse/lean-toolchain`,
  `tests/converse/lake-manifest.json`.
- **Focused command (runs CV1–CV10 in one suite):** `nix develop "path:$PWD" -c
  bash tests/converse/run.sh` from the worktree root; exits nonzero on any mismatch.
- **Design decisions pinned here:** (D-L1-1) one terminal failure observation per
  correlation id — a failed response under command `prompt` surfaces as
  `promptNotAccepted` only (no generic `failed` event); `failed` is the class for every
  non-prompt command. `prompt` and `bash` render through `Engine.submit` so the engine
  owns the prompt table and the bash capability withholding; every other command renders
  from its public `Frame` constructor with the id from `EngineState.nextId`.
  `abort_and_prompt` additionally registers in the pending-prompt table so its terminal
  `prompt_result` correlates. `negotiate_protocol` is excluded from `ConverseRequest`:
  the handshake owns it as an engine reply. `abort_retry` is in the surface under the
  full-tier-1 mandate (planner scope decision, logged).
- **Scope fences:** teardown, the hook-driven intake walk, the stretch lifecycle, and
  `ConverseError.spawnFailed`/`writeFailed`/`readFailed` are typed surface but unpinned
  here — later slices (L2, L3) pin them at their own boundaries. Engine internals stay
  pinned by EN1–EN18 and M5–M6, the session driver by SE1–SE5; nothing here re-pins them.

## Fixtures (exact bytes)

- `command_set_label_1.jsonl`:
  `{"entryId":"e1","id":"1","label":"bug","type":"set_label"}`
- `response_steer_1.jsonl`: `{"id":"1","type":"response","command":"steer","success":true}`
- `response_abort_1.jsonl`: `{"id":"1","type":"response","command":"abort","success":true}`
- `response_abort_2.jsonl`: `{"id":"2","type":"response","command":"abort","success":true}`
- `response_get_state_2.jsonl`:
  `{"id":"2","type":"response","command":"get_state","success":true}`
- `response_get_state_3.jsonl`:
  `{"id":"3","type":"response","command":"get_state","success":true}`
- `response_steer_failure_1.jsonl`:
  `{"id":"1","type":"response","command":"steer","success":false,"error":"busy","code":"session_busy"}`
- `response_prompt_ack_1.jsonl`:
  `{"id":"1","type":"response","command":"prompt","success":true,"data":{"agentInvoked":true}}`
- `response_prompt_failure_1.jsonl`:
  `{"id":"1","type":"response","command":"prompt","success":false,"error":"rejected","code":"context_full"}`
- `response_abort_and_prompt_1.jsonl`:
  `{"id":"1","type":"response","command":"abort_and_prompt","success":true}`
- `prompt_result_completed_1.jsonl`:
  `{"id":"1","type":"prompt_result","agentInvoked":true,"status":"completed","sessionSettled":false}`
- `prompt_result_aap_1.jsonl`:
  `{"id":"1","type":"prompt_result","agentInvoked":true,"status":"completed","sessionSettled":false}`
- `response_unknown_99.jsonl`:
  `{"id":"99","type":"response","command":"abort","success":true}`
- `response_noid_steer.jsonl`: `{"type":"response","command":"steer","success":true}`
- `ready_v2_capability.jsonl`:
  `{"type":"ready","protocolVersion":1,"supportedProtocolVersions":[1,2],"maxFrameBytes":1048576,"maxReassembledFrameBytes":67108864,"supportsBashExcludeFromContext":true}`

The area owns its own copies of every fixture it uses (self-contained check areas per
AGENTS.md); `ready_v2_capability.jsonl` carries the same bytes as its session-area twin.

### CV1 — Submission renders expected frames, registers correlation, queues no events

- **Actor:** a converse caller driving `Converse.submit` from `converse_check` over
  deterministic scripted frames.
- **Boundary:** `Converse.submit` on the public pure core surface of `OmpRpc.Converse`;
  the returned frame, next state (engine tables, registry, event queue) are the external
  boundary the scenario observes.
- **Given:** fresh `ConverseState.new`; params `set_label { entryId := "e1", label :=
  some "bug" }`, `prompt { message := "hello", images := none, streamingBehavior := none
  }`, `bash { command := "ls", excludeFromContext := some true }`.
- **When:** three sequential `submit` calls: `.set_label`, `.prompt`, `.bash`.
- **Then:** the set_label frame's encoded bytes equal the `command_set_label_1` fixture
  bytes and the frame equals `.set_label (some "1") <labelParams>`; the prompt frame
  equals `.prompt (some "2") <promptParams>`; the bash frame equals
  `.bash (some "3") { command := "ls", excludeFromContext := none }` (capability not yet
  advertised, field withheld — the engine's rule, bound here through the driver);
  `engine.nextId == 4`; `engine.pendingCommands == [("1","set_label"),("2","prompt"),
  ("3","bash")]`; `engine.pendingPrompts == [("2", .awaitingResult)]`;
  `submissions == [("1", set_label, awaiting), ("2", prompt, awaiting), ("3", bash,
  awaiting)]`; `events == []` — submission queues no observations.
- **Why:** submission is non-blocking rendering plus registration: ids minted in
  sequence, every command registered in both the engine's pending-command table and the
  driver registry, and no event until a frame is stepped.

### CV2 — Out-of-order responses correlate to their own submissions exactly once

- **Actor / boundary:** as CV1, with `Converse.step` consuming the responses.
- **Given:** fresh state; `.steer`, `.abort`, `.get_state` submitted in that order (ids
  1, 2, 3); response frames arrive in the order 2 (`response_abort_2`), 3
  (`response_get_state_3`), 1 (`response_steer_1`).
- **When:** three `step` calls in arrival order.
- **Then:** each step's events are exactly the one completion for the id that arrived —
  `.completed "2" "abort" <frame>`, `.completed "3" "get_state" <frame>`,
  `.completed "1" "steer" <frame>` — each binding its own id, registry command name, and
  full frame; the queue keeps emission order; `completedCount` is 1 for each of "1",
  "2", "3"; the registry is all `finished` in submission order; `engine.pendingCommands`
  drops exactly the responded id at each step and is empty after the third.
- **Why:** correlation is id-owned and emission-order independent: the steer's
  completion arrives last yet binds to id 1 and the steer record, never to another
  command's response.

### CV3 — Duplicate terminator surfaces stale, never a second success

- **Actor / boundary:** as CV2.
- **Given:** fresh state; `.abort` submitted (id 1); the same `response_abort_1` frame
  stepped twice.
- **When:** two `step` calls with the identical frame.
- **Then:** first step events exactly `[.completed "1" "abort" <frame>]`; second step
  events exactly `[.staleCompletion "1" "abort" <frame>]`; `completedCount "1" == 1` in
  the accumulated queue (the control that rejects the near-miss of a second success);
  the queue keeps completion then stale.
- **Why:** exactly-once completion holds under a repeated terminator: the duplicate is
  an observation, never a second completion.

### CV4 — Per-command failure surfaces typed for its own command, session reusable

- **Actor / boundary:** as CV2.
- **Given:** fresh state; `.steer` submitted (id 1); `response_steer_failure_1` (success
  false, error "busy", code "session_busy") stepped; then `.abort` submitted (id 2) and
  `response_abort_2` stepped.
- **When:** the two submit/step rounds above.
- **Then:** the failure step's events are exactly `[.failed "steer" "1" (some "busy")
  (some "session_busy")]` — the command name bound to the steer record, not a generic
  label; the next command completes exactly once
  (`[.completed "2" "abort" <frame>]`); the registry records both terminal
  (`finished`); `engine.pendingCommands` is empty after recovery; the queue keeps
  failure then completion in order.
- **Why:** a typed failure class leaves the session state open: the next command mints
  a fresh id, correlates, and completes exactly once.

### CV5 — Prompt completes once across response and prompt_result

- **Actor / boundary:** as CV2.
- **Given:** fresh state; `.prompt` submitted (id 1); `response_prompt_ack_1` (success,
  `agentInvoked: true`) stepped; `prompt_result_completed_1` stepped; the same
  `prompt_result` stepped again.
- **When:** the three steps above.
- **Then:** ack step events exactly `[.completed "1" "prompt" <ack frame>]`;
  prompt_result step events exactly `[.promptCompleted "1" (.result true .completed
  none)]`; duplicate step events exactly `[.staleCompletion "1" "prompt" <frame>]`;
  `completedCount "1" == 1` and `promptCompletedCount "1" == 1` in the accumulated
  queue; the queue keeps all three observations in order.
- **Why:** an accepted prompt's terminal observation is exactly-once across its
  response and its `prompt_result`; the duplicate terminator is stale under the prompt's
  own registry name.

### CV6 — Full-surface render sweep

- **Actor / boundary:** as CV1.
- **Given:** one (request, expectedFrame) pair for every `ConverseRequest` constructor
  (50 commands, prompt and bash included; `negotiate_protocol` is excluded by design);
  each expected frame is the public `Frame` constructor call from the same params with
  `some "1"`.
- **When:** each request submitted from a fresh `ConverseState.new`.
- **Then:** for every pair, the returned frame equals expectedFrame; `pendingCommands ==
  [("1", frameType expectedFrame)]`; `submissions == [("1", { command := frameType
  expectedFrame, status := .awaiting })]`; `events == []`. The expected command name is
  derived by the harness's exhaustive `frameType` matcher, never retyped beside the
  actual frame.
- **Why:** the boundary inventory promises every constructor renders to its public
  `Frame` constructor with an engine-assigned id; the sweep binds the registry name to
  the wire name — the name carried by completion and failure events — for the whole
  surface, not a sample. Controls: a registry name differing from the wire type fails
  via pendingCommands; a dropped-params bug fails by frame equality on param-carrying
  commands.

### CV7 — Uncorrelated terminators pass through, no completion fabricated

- **Actor / boundary:** as CV2.
- **Given:** fresh state; `.abort` submitted (id 1); `response_unknown_99` (id "99")
  stepped; `response_noid_steer` (no id field) stepped; `response_abort_1` stepped.
- **When:** the three steps above.
- **Then:** the first two steps' events are exactly one `.uncorrelatedFrame <frame>`
  each; `completedCount "1" == 0` and `completedCount "99" == 0` after them (no
  completion fabricated for an unknown id); the registry still holds `("1", abort,
  awaiting)`; the final step completes exactly once
  (`[.completed "1" "abort" <frame>]`).
- **Why:** a terminator the engine cannot bind is an observation, never a fabricated
  completion or a refusal, and the real submission still completes after the noise.

### CV8 — Failed prompt response surfaces promptNotAccepted only, session reusable

- **Actor / boundary:** as CV2.
- **Given:** fresh state; `.prompt` submitted (id 1); `response_prompt_failure_1`
  (success false, error "rejected", code "context_full") stepped; then `.get_state`
  submitted (id 2) and `response_get_state_2` stepped.
- **When:** the two submit/step rounds above.
- **Then:** the failure step's events are exactly `[.promptNotAccepted "1" (some
  "rejected") (some "context_full")]` — no `failed` event (D-L1-1); the engine's
  pending-prompt entry is dropped (`pendingPrompts == []`); the registry records the
  prompt `finished`; `promptCompletedCount "1" == 0` (a dropped prompt owes no
  completion); the next command completes exactly once
  (`[.completed "2" "get_state" <frame>]`).
- **Why:** the prompt failure class is `promptNotAccepted`, one terminal observation per
  id, and the session stays open and reusable after it.

### CV9 — abort_and_prompt correlates through the prompt table

- **Actor / boundary:** as CV2.
- **Given:** fresh state; `.abort_and_prompt` submitted (id 1);
  `response_abort_and_prompt_1` stepped; `prompt_result_aap_1` stepped; the same
  `prompt_result` stepped again.
- **When:** the submission and three steps above.
- **Then:** submission registers `pendingPrompts == [("1", .awaitingResult)]` and
  `pendingCommands == [("1", "abort_and_prompt")]`; the response completes exactly once
  under the `abort_and_prompt` registry name; the `prompt_result` surfaces exactly
  `[.promptCompleted "1" (.result true .completed none)]`; the duplicate surfaces
  exactly `[.staleCompletion "1" "abort_and_prompt" <frame>]` — the stale event names
  the submitted command from the registry, not "prompt" (the control); at the end
  `completedCount "1" == 1` and `promptCompletedCount "1" == 1`.
- **Why:** the abort-and-prompt path correlates both its response and its terminal
  `prompt_result` under one id, exactly once, with the duplicate stale under its own
  command name.

### CV10 — Ready reply passthrough, engine refusal typed, reuse after refusal

- **Actor / boundary:** as CV2.
- **Given:** fresh state; `ready_v2_capability` stepped; the same frame stepped again;
  then `.get_state` submitted from the state returned by the first step and
  `response_get_state_2` stepped.
- **When:** the steps above.
- **Then:** the first step is `.ok` with `replies` exactly
  `[Frame.negotiate_protocol (some "1") { protocolVersion := 2 }]` and `events == []`
  (the engine's handshake reply surfaces through `ConverseStep.replies` untouched); the
  second step is exactly `.error (.engineFailed .duplicateReady)`; the refused step
  returns no state, so the next submission mints id "2" from the pre-refusal state (the
  control) and completes exactly once
  (`[.completed "2" "get_state" <frame>]`).
- **Why:** engine replies pass through to the caller verbatim, an engine refusal
  surfaces as the typed `engineFailed` error, and a submission made after a refusal
  still correlates and completes exactly once.
