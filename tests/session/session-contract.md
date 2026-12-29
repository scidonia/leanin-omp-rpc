# Session behavior checks

The behavior checks under `tests/session/` drive the public entry points of
`OmpRpc.Session` — the pure `Session.submit`/`Session.step` core and
`Session.snapshot`/`Session.restore` pair, the machine-form `Session.handshake`,
`Session.send`, `Session.pump`, and `Session.attach` drivers over the injected
`HookInterface`, and the precondition-guarded `Session.teardown` machine — over
deterministic scripted frames and hand-written sanitized JSONL fixtures. They call no
network, model, clock, or real child process; the hook entries of the machine-form
mock are served synchronously in-process
by the scripted substrate — observations are the typed event lists and recorded
hook-action logs the entry points return. `tests/session/run.sh` builds the library and
check executable and exits nonzero on any mismatch.

This file is the check area's decision record, maintained with the check area. It
carries twenty record sections — the pure submission/correlation core (SS1–SS10), the
hook-driven driver (SS11–SS16), teardown with stretch-failure bookkeeping (SS17–SS22),
abort and cancellation semantics (SS23–SS26), cross-submit settlement (SS27), the
machine-form driver boundary (SS11–SS27), streaming delta surfacing (SS28–SS29), typed
completion refusal (SS30–SS31), typed completion accessors (SS32–SS34) with the no-data
ack amendment (SS35), the tier-3 envelope pass-through (SS36–SS43), session attach (SS44),
the attach typed refusal (SS45), teardown after attach (SS46), state snapshot and restore
(SS47) with its decode-limit amendment (SS47b), attach precondition discipline (SS48),
prompt completion awaiting (SS49), driver event waits (SS50–SS53), and tool-result
delivery (SS54). The scenarios SS1–SS54 and fixtures
below are the pinned contract surface; the observed red and green results against each
base are run records, not recorded here.

## Decision record (shared by SS1–SS10; each scenario's section states its given, when, then, and why)

- **Reachability: `new surface`.** Base observation at revision
  `7de7b2cc51387b8f2ba9d5b7ac7507b3e4a51297` (the base revision the check area was
  created against, extracted with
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
  and frames decoded from hand-written sanitized JSONL fixtures read by this harness only;
  the harness's `IO` use is reading those fixtures, printing, and serving the scripted
  machine-form hook substrate described in the driver record below. There is no clock,
  child, network, or model. Determinism comes from pure entry points over scripted
  frames.
- **Relational assertions:** a returned frame asserts by exact equality against the
  expected public `Frame` constructor call built from the same params; the completion
  registry's command name asserts against the wire name derived from the expected frame
  by the harness's exhaustive `frameType` matcher (never retyped beside the actual
  frame), so a registry label that diverges from the wire type fails; exactly-once
  asserts by counted predicates (`completedCount`/`promptCompletedCount` == 1) beside a
  stale event asserted for the duplicate; every event-list assertion binds the
  correlation id, the command name, and the full frame together, so a token-preserving
  near-miss (same id, wrong command; same command, wrong id) fails.
- **Repository paths:** subject `OmpRpc/Session.lean` and the one `OmpRpc.lean` facade
  line; check source `tests/session/SessionCheck.lean`; scenario record
  `tests/session/session-contract.md`; fixtures `tests/session/fixtures/` (55
  hand-written sanitized JSONL files); runner `tests/session/run.sh`; package files
  `tests/session/lakefile.lean`, `tests/session/lean-toolchain`,
  `tests/session/lake-manifest.json`.
- **Focused command (runs SS1–SS10 in one suite):** `nix develop "path:$PWD" -c
  bash tests/session/run.sh` from the worktree root; exits nonzero on any mismatch.
- **Design decisions pinned here:** one terminal failure observation per correlation id
  — a failed response under a prompt-like command (`prompt` or `abort_and_prompt`)
  surfaces as `promptNotAccepted` only (no generic `failed` event); `failed` is the
  class for every other command. Generalized from prompt-only when the stretch-failure
  rule in the teardown record section landed (see below). `prompt` and `bash` render
  through `Engine.submit` so the engine
  owns the prompt table and the bash capability withholding; every other command renders
  from its public `Frame` constructor with the id from `EngineState.nextId`.
  `abort_and_prompt` additionally registers in the pending-prompt table so its terminal
  `prompt_result` correlates. `negotiate_protocol` is excluded from `SessionRequest`:
  the handshake owns it as an engine reply. `abort_retry` is in the surface under the
  full-tier-1 command mandate.
- **Scope fences (updated as the record grew):** every `SessionError` constructor is now
  pinned — hook failures and EOF by SS16, engine refusals by SS10/SS16/SS20, the
  teardown refusals and the drain deadline by SS17–SS20, the attach refusal by SS45, and
  the attach precondition by SS48. The follow-up settlement fence
  from the driver record is resolved by the observed ruling in the teardown record
  below: the first settle is
  the final settle, and SS18 pins the drain delivering the queued follow-up's response.
  Remaining fences: engine internals stay pinned by EN1–EN18 and M5–M6; nothing here
  re-pins them.

## Decision record — hook-driven driver (shared by SS11–SS16)

- **Reachability: `new surface` for each of SS11–SS16.** Base observation at revision
  `716fe35` (the revision before the driver was introduced — the commit that landed the
  pure core; extracted with
  `git archive 716fe35 | tar -x -C <fresh temporary directory outside the repository>`):
  the driver boundary is absent under any name — a detector scanning that tree for
  `Converse.handshake`, `Converse.send`, `Converse.pump`, `ConversePump`,
  `parseErrors` on `ConverseState`, and any code writing `stretchOpen := true` or
  resetting `engine.settled` finds no match. Equivalent-exposure checks, named: (1)
  `Session.run` at that revision offers a hook-driven lifecycle with typed
  spawn/write/read failures and parse-error accumulation (SE3), but it is the
  one-prompt-per-child driver — no send/pump decomposition, no caller-driven command
  surface, no stretch bookkeeping — so it is not the same boundary under another name;
  (2) `ConverseState.stretchOpen` exists at `716fe35` as a pure-core field but no code
  ever
  sets it true or reads it for settlement semantics, and the pure `settled` passthrough
  is single-shot sticky — no stretch boundary exists. Affirmative control for the
  detector: it finds `Session.run`, `SessionHooks`, `Engine.step`, `Converse.submit`,
  and `Converse.step` at that revision (the pure-core surface as it stood). No cut is
  constructed: the
  contract runs green against the current tree bytes.
- **Mock shape (extends the pure-core mock):** the `ScriptEntry` script is served from an
  `IO.Ref ScriptState` through `HookInterface` entries (scripted results, the recorded
  `ScriptAction` log, and setup-error capture); an exhausted script is a loud setup
  failure. Each machine entry runs synchronously through the generated
  `run ops args (completion : LeanIn.Async.CompletionOf SessionError R)`, delivering its
  result or typed raise into `IO.Ref` cells with no executor, and the final state is
  read back from the `IO.Ref`. The mock records spawn, every write with its exact bytes,
  and every `readChunk` with its armed budget through the `readChunk` action entry
  (always `none` in SS11–SS16); each scripted read entry delivers a raw byte chunk
  whose bytes are the newline-terminated line (`lineRead` appends the delimiter), so
  line framing, cap refusal, CRLF handling, suffix retention and the lenient EOF
  remainder live in `SessionDriverState.framing` rather than in the hook (the P36
  amendment below). closeStdin and terminate are scripted and recorded once the
  teardown scenarios landed. No real child, network, model, or clock; the hook entries
  are served synchronously by the scripted mock.
- **Relational assertions (extends the pure-core forms):** the action log asserts exact
  order
  and exact write bytes — `String.toUTF8 (encodeFrame <expected frame> ++ "\n")` — so
  "replies written immediately" and "the steer reaches the wire while the prompt is in
  flight" bind the operand frame to its log position; per-stage state assertions
  (`stretchOpen`, `engine.settled`, registry, pending tables) bind the settlement
  bookkeeping to the stage that caused it; exactly-once asserts by counted predicates
  (`settledCount`, `completedCount`, `promptCompletedCount`) across the accumulated
  queue.
- **Repository paths:** subject `OmpRpc/Session.lean` (the driver section); check
  source, record, fixtures, runner, and package files as the first record section lists;
  8 new
  fixtures.
- **Focused command (runs SS1–SS16 in one suite):** `nix develop "path:$PWD" -c
  bash tests/session/run.sh` from the worktree root; exits nonzero on any mismatch.

## Decision record — teardown and stretch-failure bookkeeping (shared by SS17–SS22)

- **Settlement ruling (observed basis):** a reported live-omp capture (omp v19.6.1, no
  model call) shows that with a follow-up queued mid-run, omp emits exactly one
  settlement pair — `prompt_result`
  with `sessionSettled: true` for the original prompt id, then `session_settled` —
  after the queued follow-up drains inside the same agent cycle; the follow-up receives
  only its response ack, no `prompt_result` of its own. Ruling: the stretch closing at
  the first settle is correct — that settle IS the final settle under omp deferred
  settlement; no re-arm on follow_up; teardown at settle cannot interrupt queued work,
  because the drain after closeStdin delivers the queued follow-up's response (pinned by
  SS18).
- **Reachability: `new surface` for SS17–SS20; `red` for SS21–SS22.** For SS17–SS20,
  base observation at revision
  `7aebba1` (the revision before teardown was introduced — the commit that landed the
  hook-driven driver; extracted with
  `git archive 7aebba1 | tar -x -C <fresh temporary directory outside the repository>`):
  the teardown boundary is absent under any name — a detector scanning that tree finds
  no `Converse.teardown`, no `drainToEof` within `OmpRpc/Converse.lean`, no
  `ConverseError.shutdownDeadlineExpired`, no `teardownAfterTeardown`, and no write or
  match of `tornDown := true`. Two declarations reserved by the pure-core surface exist
  there
  but carry no boundary: `teardownWithOpenStretch` is declared on `ConverseError` in
  `OmpRpc/Converse.lean` at `7aebba1` yet never constructed and never matched by any
  code, and the `tornDown` field is declared there and read only by `Converse.submit`'s
  post-teardown refusal guard — nothing sets it
  true, because no teardown route exists to raise or record either. The absence is the
  route, not the identifiers.
  Equivalent-exposure check, named: `Session.run` at that revision walks spawn,
  intake, closeStdin, armed drain, terminate and surfaces
  `SessionError.shutdownDeadlineExpired` (SE4), but it is the one-prompt lifecycle — no
  caller-held state, no precondition gates on caller state, no post-teardown refusal
  semantics — so it is not the same boundary under another name. Affirmative control for
  the detector, with these anchors: it finds `Session.run`
  (Session.lean:208), `SessionError.shutdownDeadlineExpired` (Session.lean:66),
  `SessionHooks` (Session.lean:89) — anchors into files this item never changed — and
  `Converse.handshake`, `Converse.send`, and `Converse.pump` in `OmpRpc/Converse.lean`
  at that revision, cited by symbol (the driver surface as it stood). No
  cut is constructed: the contract runs green against the current tree bytes.
  For SS21–SS22 the classification is `red`, reproducing an existing defect. The
  nominated base is the commit that landed teardown without the stretch-failure rule
  (`fe4f949`) — the defect state — not `7aebba1`, where SS21/SS22 cannot run because
  teardown does not exist there. At that revision code inspection verified the defect:
  the
  `promptNotAccepted` path produces its event without touching the stretch bookkeeping,
  while the rejected prompt's submission opened the stretch, so `stretchOpen` stays true
  forever and `Converse.teardown` refuses indefinitely — a session whose only prompt was
  rejected can never settle and can never be torn down, conflicting with the outcome's
  "per-command typed failures leave the session reusable" and "teardown waits for the
  final settle". The red is reconstructed with `git archive fe4f949 |
  tar -x -C <fresh temporary directory outside the repository>` and expects SS21/SS22 to
  fail at their own `Then` — the teardown-succeeds assertions — then runs green on the
  corrected tree.
  Base-compatible port (prerequisite-blocked resolution): the verbatim port does not
  compile at the defect-state base because `ConverseState.stretchOpeners` is introduced
  by the correction itself, so the red runs on a base-compatible port of fe4f949 that
  omits
  exactly the `stretchOpeners` conjuncts and their diagnostic renderers — SS21's
  post-failure conjunct reduces to `!stretchOpen`; SS22's stage conjuncts reduce to
  `stretchOpen` alone at the B-rejection, steer-failure, and pre-close stages, and to
  `!stretchOpen` after A's rejection. Every other assertion remains and is load-bearing
  for the red: the mid-script `.error .teardownWithOpenStretch` refusals with zero-hook
  action-log equality, the post-failure stretch-closed conjuncts, and the final
  teardown-succeeds assertions (`.ok` with `tornDown == true`, the exact
  closeStdin/armed-read/terminate action log, exactly-once counts, and the
  post-teardown `submissionAfterTeardown` refusal). At fe4f949 the retained
  assertions fail on the defect itself — the stretch never closes, so the final
  teardowns refuse — which is the assertion-level red; the run record states which
  revision each command used (fe4f949 for the red, the corrected tree for the green) and
  the dropped conjuncts.
- **Mock shape (extends the driver mock):** the closeStdin and terminate hooks are now
  scripted and recorded actions; the harness counts them (`closeStdinCount`,
  `terminateCount`) so exactly-once terminate and zero-hook refusals assert by count
  beside the exact action log. Drain reads record their armed budget (`some budget`).
  The IO-Ref-backed `HookInterface` substrate records the scripted actions and results
  for the machine-form entries. No real child, network, model, or clock.
- **Relational assertions (extends the driver forms):** refusal scenarios assert the exact
  typed constructor, an action log identical to the pre-call log (zero hooks), and
  unchanged caller state across every bookkeeping field (`stretchOpen`, `tornDown`,
  `engine.settled`, pending tables, events); the success scenario asserts the exact
  drain action log — closeStdin once, armed reads at `some budget` in order, terminate
  exactly once — beside the drained state's events, parse errors, and `tornDown` flag;
  the post-teardown refusals assert with the action log unchanged by them.
- **Repository paths:** subject `OmpRpc/Session.lean` (the teardown and stretch-failure
  sections); check   source, record, fixtures, runner, and package files as the first record section
  lists; three fixtures added for SS21/SS22 (26 total).
- **Focused command (runs SS1–SS22 in one suite):** `nix develop "path:$PWD" -c
  bash tests/session/run.sh` from the worktree root; exits nonzero on any mismatch.
- **Stretch-failure rule:** a settlement
  stretch exists to keep the session open while submitted work can still produce
  settlement. `SessionDriverState.stretchOpeners` records the correlation ids of
  stretch-opening submissions (`prompt`, `abort_and_prompt`) outstanding in the current
  stretch; a second prompt submitted under an open stretch is additional settleable
  work, not a re-arm. When the failure path emits `promptNotAccepted` for an id in that
  list, the id is removed, and when the list empties the stretch closes exactly as a
  settle closes it — the engine's settlement was already re-armed at open, so the
  failure-closed stretch needs no settle. Failures for non-stretch-opening commands
  leave the stretch untouched. Companion: the one-terminal-failure rule in the core
  record generalized to prompt-like commands. The
  teardown gates are unchanged — the open stretch remains the only gate, and the rule
  makes the gate honest for a session whose only prompt was rejected.

## Decision record — abort and cancellation semantics (shared by SS23–SS26)

- **Ruling (pinned by SS23/SS26, stated in the module documentation):** an abort
  command's own response completes that submission once under its correlation id and is
  not a settlement event; it never closes a stretch. A stretch closes only on the
  settlement observation — a `prompt_result` with status aborted and
  `sessionSettled := true` (the engine emits `promptCompleted` then `settled`), or a
  following `session_settled`. An aborted prompt's `prompt_result` with
  `sessionSettled := false` leaves the stretch open until the settlement arrives. Aborts
  leave the outstanding-opener bookkeeping untouched: an abort is not an opener failure,
  and the opener's terminal `prompt_result` is settlement-capable. Basis: the engine
  settles only on `session_settled` or a `prompt_result` with `sessionSettled := true`
  (its own pinned rules, EN9–EN10 — no abort-specific engine rule to fork), a reported
  live-omp capture (omp v19.6.1, no model call) shows omp defers settlement until queued
  work drains, and the stretch principle — it tracks work that can still produce
  settlement.
- **Reachability: `red` for each of SS23–SS26, produced by a named staged cut.** The
  pinned behavior exists at the nominated base — the change this record accompanies is
  documentation, not
  logic — so these scenarios pin it for the first time, and a verbatim base run passes.
  Pass alone is not accepted: the red is produced by disabling the pinned behavior in
  the isolated copy, per scenario. Base observation at revision `9377e38` (the revision
  before this record landed — the commit carrying the stretch-failure rule; extracted
  with `git archive 9377e38 | tar -x -C <fresh temporary directory outside the
  repository>`):
  - SS23's cut: an `abort` response closes the stretch in the response-mapping arm.
    Fails at "abort response leaves the stretch open pending settlement". Its isolated
    run also fails SS26, which asserts the same behavior from the deferred-settlement
    order — a corroborating co-failure under the condition above, with SS1–SS22 all
    unchanged.
  - SS24's cut: `bash` responses emit no completion event. Fails at "cancelled bash
    response completes bash once".
  - SS25's cut: duplicate terminators for `abort_and_restore_queue`,
    `abort_and_deliver_queue`, and `cancel_subagent` emit a second completion instead of
    the stale observation. Fails at "duplicate restore response surfaces stale".
  - SS26's cut: a `promptCompleted` with status `aborted` closes the stretch regardless
    of the settlement flag. Fails at "deferred settlement keeps the stretch open".
  Each cut is checked against the staged-cut conditions in the same isolated run: it
  has a caller on the boundary path the scenario drives, it is deterministic, and
  running the full session suite under the cut leaves every previously pinned
  scenario's outcome unchanged. A sibling scenario from the same record section may
  fail under the same cut when it asserts the very behavior the cut disables — that
  co-failure is corroborating, not contaminating: two witnesses of one behavior both
  failing is what the cut reaching the pinned behavior looks like. The contaminating
  outcomes the condition rejects are changes to scenarios that do not drive the cut
  behavior. The green side runs on the current tree.
- **Mock shape:** unchanged from the teardown record — the IO-Ref-backed scripted
  `HookInterface` substrate, recorded actions including closeStdin and terminate,
  counted predicates beside exact logs.
- **Relational assertions:** as the prior records — exact event lists binding
  correlation id, command name, and full frame; counted exactly-once predicates; exact
  action logs binding write bytes and armed budgets to their positions; stretch
  bookkeeping asserted per stage (`stretchOpen`, `engine.settled`, outstanding openers).
- **Fence (no scenario pins it):** at pump EOF with a stretch still open, the stretch
  stays open and teardown keeps refusing — the library ships no reconnect/resume, the
  child is gone, and closing automatically would decide policy; the caller inspects the
  typed state and starts from a fresh state over a new child.
- **Repository paths:** subject `OmpRpc/Session.lean` (the module documentation of the
  abort ruling; the production change is documentation only); check source, record,
  fixtures, runner,
  and package files as the first record section lists; twelve fixtures added (38 total).
- **Focused command (runs SS1–SS26 in one suite):** `nix develop "path:$PWD" -c
  bash tests/session/run.sh` from the worktree root; exits nonzero on any mismatch.

## Decision record — cross-submit settlement (SS27)

- **Ruling (what the fix implements):** a bare `session_settled` frame produces no
  outcome while any prompt is still `awaitingResult` in `engine.pendingPrompts` — the
  awaiting-gate. The frame is the deferred echo of a settlement already observed, and
  the re-armed stretch closes only on its own opener's terminal outcome. Once no prompt
  is awaiting, a bare `session_settled` settles as before (SS26's deferred shape stays
  green because its opener has already completed when its bare frame arrives); the
  correlated `prompt_result` settle path is untouched (SS14's second settle). The gate
  is silent: no new `EngineOutcome`, `SessionEvent`, or `SessionError` constructor is
  added, matching the engine's existing already-settled path.
- **Reachability: `red`.** Base observation at revision
  `5a3e1975dae0a05dfb4ca59d35a127f2ebd1370e` (the item base, clean HEAD): the boundary
  exists under this name — `Converse.send`/`Converse.pump` step bare `session_settled`
  frames, the re-arm at `OmpRpc/Converse.lean:384` clears `engine.settled`, the bare
  settle re-fires at `OmpRpc/Engine.lean:267-274`/`:362`, and `foldOutcome` closes the
  open stretch at `OmpRpc/Converse.lean:516-524`. The pinned contracts cover the twin
  only before any next submit; the cross-submit ordering is unpinned there.
  Affirmative control in the same suite: SS26 is green at that revision — the same
  fixture frame driven by the same harness closes a first-settlement stretch — showing
  the detector reaches the boundary. Expected failure: the twin-stage assertions —
  events `[]`, `stretchOpen` true, `settledCount` still 1 — fail at the base, where the
  twin pump returns exactly `[.settled]`, closes the stretch (`stretchOpen` false,
  openers `[]`, `engine.settled` true), and `settledCount` reaches 2 with prompt 3
  unstarted. The red is reconstructed with
  `git archive 5a3e1975dae0a05dfb4ca59d35a127f2ebd1370e | tar -x -C <fresh temporary
  directory outside the repository>`; the scenario's assertions are base-compatible and
  run verbatim there. Deterministic: pure entry points over scripted frames, no clock
  or thread.
- **Mock shape:** unchanged from the teardown and abort records — the IO-Ref-backed
  scripted `HookInterface` substrate with the synchronous machine runner; scripted hook
  results and a recorded action log; closeStdin and terminate scripted and counted;
  exhausted script is a loud setup failure. No real child, network, model, or clock.
- **Relational assertions:** as the prior records — exact event lists binding
  correlation id, command name, and full frame; the twin stage asserts the exact empty
  event list beside `stretchOpen`, `stretchOpeners`, `engine.settled`,
  `engine.pendingPrompts == [("2", .completed), ("3", .awaitingResult)]` (binding the
  gate's operand to its table), and `settledCount`; the re-armed settlement asserts its
  exact `[.promptCompleted "3" (.result true .completed none), .settled]` beside the
  session-wide counted exactly-once predicates; the final teardown asserts the exact
  action log with closeStdin and terminate exactly once.
- **Repository paths:** subject `OmpRpc/Engine.lean` (the awaiting-gate at the
  bare-frame intake site and docstrings) and `OmpRpc/Session.lean` (docstrings only);
  check source, record, fixtures, runner, and package files as the first record section
  lists; one fixture added (39 total).
- **Focused command (runs SS1–SS27 in one suite):** `nix develop "path:$PWD" -c
  bash tests/session/run.sh` from the worktree root; exits nonzero on any mismatch.

## Decision record — machine-form driver boundary (shared by SS11–SS27)

- **Ruling:** the hook-driven driver entries are compiled `async def` machines over the
  public `HookInterface` callback record with raise type `SessionError`; the CPS hook
  record is deleted and the transport builds and drives the `HookInterface` route. A raw
  `IO.Error` entering the raise channel maps once through `IntoRaise` to
  `SessionError.hookFailed`; the eight existing typed refusal constructors are unchanged.
- **Reachability: `new surface`.** Base observation at revision
  `3044acb1d559704f2e0ee4a98bb243bb992c47d9`: the machine-form boundary is absent under
  any name — a detector scanning the base tree finds no `async def`, no
  `Machine.awaitOp`, and no `Task.EAsync` in `OmpRpc/Session.lean`. Affirmative control
  for the same detector: it finds the CPS hook record, `Session.handshake`,
  `Session.send`, `Session.pump`, and `Session.teardown` (the CPS boundary the contracts
  already pin). The scenario contracts are unchanged and accepted by their pinned green
  replay on the final bytes; no cut is constructed.
- **Mock-shape revision:** scripts, logs, assertions, and scenario ids are unchanged;
  the harness serves the same `ScriptEntry` scripts from an `IO.Ref ScriptState` through
  `HookInterface` entries and drives the generated `run` synchronously with a
  `CompletionOf SessionError` completion into cells (no executor). Exhausted script
  remains a loud setup failure.
- **Byte-stream read revision (P36):** the machine-form boundary is unchanged, while
  scripted read entries now deliver `SessionRead.chunk` payloads through
  `HookInterface.readChunk` and the recorded action is `readChunk`; the scripts feed
  newline-terminated raw line chunks and the driver owns line framing, the 1 MiB cap,
  suffix retention, CRLF/bare-CR stripping and EOF-remainder delivery (see the P36
  amendment below).
- **`hookFailed` fence:** `SessionError.hookFailed` is unpinned — the scripted hooks
  never invoke the outer failure continuation, so no scenario observes it; it exists for
  `IntoRaise` totality and honest labelling of raw machine-level hook failures.
- **Awaiting-gate (ADOPTED-KEEP):** the awaiting-gate is kept; `race2` is not adopted for
  settlement. Rationale: the gate adds zero match sites and its contract surface is
  exactly SS27, while an adopted `race2` would need exactly-once loser-settlement
  machinery for a losing read that is not genuinely disposable — the armed drain reads
  own the stream during teardown and a loser could consume a real frame. `race2` remains
  available only for a future terminal-stop arm with a genuinely disposable losing read;
  no such arm exists in this driver's surface.
- **Inherited reds remain the evidence:** SS21/SS22 at `fe4f949`, SS23–SS26 staged cuts
  at `9377e38`, and SS27 at `5a3e1975dae0…` are carried unchanged; this conversion adds
  no new red-producing behavior change and manufactures no cut.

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

- `response_negotiate_protocol_1.jsonl`:
  `{"id":"1","type":"response","command":"negotiate_protocol","success":true,"data":{"protocolVersion":2}}`
- `response_prompt_ack_2.jsonl`:
  `{"id":"2","type":"response","command":"prompt","success":true,"data":{"agentInvoked":true}}`
- `response_prompt_ack_3.jsonl`:
  `{"id":"3","type":"response","command":"prompt","success":true,"data":{"agentInvoked":true}}`
- `response_steer_3.jsonl`: `{"id":"3","type":"response","command":"steer","success":true}`
- `response_follow_up_3.jsonl`:
  `{"id":"3","type":"response","command":"follow_up","success":true}`
- `prompt_result_settled_2.jsonl`:
  `{"id":"2","type":"prompt_result","agentInvoked":true,"status":"completed","sessionSettled":true}`
- `prompt_result_settled_3.jsonl`:
  `{"id":"3","type":"prompt_result","agentInvoked":true,"status":"completed","sessionSettled":true}`
- `response_abort_and_prompt_3.jsonl`:
  `{"id":"3","type":"response","command":"abort_and_prompt","success":true}`
- `malformed.jsonl`: `not json` (invalid JSON text, sanitized)
- `response_prompt_failure_2.jsonl`:
  `{"id":"2","type":"response","command":"prompt","success":false,"error":"rejected","code":"context_full"}`
- `response_prompt_failure_3.jsonl`:
  `{"id":"3","type":"response","command":"prompt","success":false,"error":"rejected","code":"context_full"}`
- `response_steer_4.jsonl`:
  `{"id":"4","type":"response","command":"steer","success":false,"error":"busy","code":"session_busy"}`
- `response_abort_3.jsonl`: `{"id":"3","type":"response","command":"abort","success":true}`
- `prompt_result_aborted_settled_2.jsonl`:
  `{"id":"2","type":"prompt_result","agentInvoked":true,"status":"aborted","sessionSettled":true}`
- `prompt_result_aborted_2.jsonl`:
  `{"id":"2","type":"prompt_result","agentInvoked":true,"status":"aborted","sessionSettled":false}`
- `session_settled.jsonl`: `{"type":"session_settled"}`
- `response_prompt_ack_4.jsonl`:
  `{"id":"4","type":"response","command":"prompt","success":true,"data":{"agentInvoked":true}}`
- `prompt_result_settled_4.jsonl`:
  `{"id":"4","type":"prompt_result","agentInvoked":true,"status":"completed","sessionSettled":true}`
- `response_bash_cancelled_2.jsonl`:
  `{"id":"2","type":"response","command":"bash","success":true,"data":{"output":"","cancelled":true,"truncated":false,"totalLines":0,"totalBytes":0,"outputLines":0,"outputBytes":0}}`
- `response_abort_bash_3.jsonl`: `{"id":"3","type":"response","command":"abort_bash","success":true}`
- `response_get_state_4.jsonl`: `{"id":"4","type":"response","command":"get_state","success":true}`
- `response_abort_and_restore_queue_2.jsonl`:
  `{"id":"2","type":"response","command":"abort_and_restore_queue","success":true,"data":{"steering":[{"text":"queued steer"}],"followUp":[]}}`
- `response_abort_and_deliver_queue_3.jsonl`:
  `{"id":"3","type":"response","command":"abort_and_deliver_queue","success":true,"data":{"aborted":true}}`
- `response_cancel_subagent_4.jsonl`:
  `{"id":"4","type":"response","command":"cancel_subagent","success":true,"data":{"cancelled":true}}`



The area owns its own copies of every fixture it uses (self-contained check areas per
AGENTS.md); `ready_v2_capability.jsonl` carries the same bytes as its session-area twin.

### SS1 — Submission renders expected frames, registers correlation, queues no events

- **Actor:** a session caller driving `Session.submit` from `session_check` over
  deterministic scripted frames.
- **Boundary:** `Session.submit` on the public pure core surface of `OmpRpc.Session`;
  the returned frame, next state (engine tables, registry, event queue) are the external
  boundary the scenario observes.
- **Given:** fresh `SessionDriverState.new`; params `set_label { entryId := "e1", label :=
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

### SS2 — Out-of-order responses correlate to their own submissions exactly once

- **Actor / boundary:** as SS1, with `Session.step` consuming the responses.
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

### SS3 — Duplicate terminator surfaces stale, never a second success

- **Actor / boundary:** as SS2.
- **Given:** fresh state; `.abort` submitted (id 1); the same `response_abort_1` frame
  stepped twice.
- **When:** two `step` calls with the identical frame.
- **Then:** first step events exactly `[.completed "1" "abort" <frame>]`; second step
  events exactly `[.staleCompletion "1" "abort" <frame>]`; `completedCount "1" == 1` in
  the accumulated queue (the control that rejects the near-miss of a second success);
  the queue keeps completion then stale.
- **Why:** exactly-once completion holds under a repeated terminator: the duplicate is
  an observation, never a second completion.

### SS4 — Per-command failure surfaces typed for its own command, session reusable

- **Actor / boundary:** as SS2.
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

### SS5 — Prompt completes once across response and prompt_result

- **Actor / boundary:** as SS2.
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

### SS6 — Full-surface render sweep

- **Actor / boundary:** as SS1.
- **Given:** one (request, expectedFrame) pair for every `SessionRequest` constructor
  (50 commands, prompt and bash included; `negotiate_protocol` is excluded by design);
  each expected frame is the public `Frame` constructor call from the same params with
  `some "1"`.
- **When:** each request submitted from a fresh `SessionDriverState.new`.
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

### SS7 — Uncorrelated terminators pass through, no completion fabricated

- **Actor / boundary:** as SS2.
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

### SS8 — Failed prompt response surfaces promptNotAccepted only, session reusable

- **Actor / boundary:** as SS2.
- **Given:** fresh state; `.prompt` submitted (id 1); `response_prompt_failure_1`
  (success false, error "rejected", code "context_full") stepped; then `.get_state`
  submitted (id 2) and `response_get_state_2` stepped.
- **When:** the two submit/step rounds above.
- **Then:** the failure step's events are exactly `[.promptNotAccepted "1" (some
  "rejected") (some "context_full")]` — no `failed` event (one terminal failure
  observation per id); the engine's
  pending-prompt entry is dropped (`pendingPrompts == []`); the registry records the
  prompt `finished`; `promptCompletedCount "1" == 0` (a dropped prompt owes no
  completion); the next command completes exactly once
  (`[.completed "2" "get_state" <frame>]`).
- **Why:** the prompt failure class is `promptNotAccepted`, one terminal observation per
  id, and the session stays open and reusable after it.

### SS9 — abort_and_prompt correlates through the prompt table

- **Actor / boundary:** as SS2.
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

### SS10 — Ready reply passthrough, engine refusal typed, reuse after refusal

- **Actor / boundary:** as SS2.
- **Given:** fresh state; `ready_v2_capability` stepped; the same frame stepped again;
  then `.get_state` submitted from the state returned by the first step and
  `response_get_state_2` stepped.
- **When:** the steps above.
- **Then:** the first step is `.ok` with `replies` exactly
  `[Frame.negotiate_protocol (some "1") { protocolVersion := 2 }]` and `events == []`
  (the engine's handshake reply surfaces through `SessionStep.replies` untouched); the
  second step is exactly `.error (.engineFailed .duplicateReady)`; the refused step
  returns no state, so the next submission mints id "2" from the pre-refusal state (the
  control) and completes exactly once
  (`[.completed "2" "get_state" <frame>]`).
- **Why:** engine replies pass through to the caller verbatim, an engine refusal
  surfaces as the typed `engineFailed` error, and a submission made after a refusal
  still correlates and completes exactly once.

### SS11 — Handshake walks once over the hooks

- **Actor:** a session caller driving `Session.handshake` from `session_check` over
  the scripted `HookInterface` entries driven through the machine runner.
- **Boundary:** `Session.handshake` on the public driver surface; the recorded
  hook-action log and the returned state are the external boundary the scenario
  observes.
- **Given:** script: spawn ok; read none → `ready_v2_capability`; write ok; read none →
  `response_negotiate_protocol_1`.
- **When:** `Session.handshake` over the scripted hooks.
- **Then:** `.ok state` where `engine.negotiated` is true, `pendingCommands` is empty
  (the negotiate reply correlated and was consumed), `nextId == 2` (the first caller id
  is minted after the handshake), `submissions` is empty, `stretchOpen` is false,
  `events` is exactly `[.completed "1" "negotiate_protocol" <decoded frame>]`,
  `parseErrors` is empty; the action log is exactly spawn; readChunk none; write
  `String.toUTF8 (encodeFrame (.negotiate_protocol (some "1") { protocolVersion := 2 })
  ++ "\n")`; readChunk none.
- **Why:** the handshake walks once, writes the engine's reply immediately, correlates
  its own command, opens no stretch, and registers no caller submission; the exhausted
  script fails loudly if the loop walked a second time.

### SS12 — Steer while a prompt is in flight keeps the settlement stretch open

- **Actor / boundary:** as SS11, driving `Session.send` and `Session.pump` after the
  handshake.
- **Given:** after the handshake: send `.prompt` (id 2); pump → `response_prompt_ack_2`;
  send `.steer` while the prompt is in flight (id 3); pump → `response_steer_3`; pump →
  `prompt_result_settled_2`.
- **When:** the scripted sequence above.
- **Then:** the prompt submission opens the stretch (`stretchOpen` true, `settled`
  false); the prompt ack completes the prompt command and the stretch stays open; the
  steer submission keeps the stretch open and registers awaiting correlation; the steer
  response completes exactly once and the stretch still is open with `settledCount 0`;
  the settlement pump produces exactly
  `[.promptCompleted "2" (.result true .completed none), .settled]` and closes the
  stretch; `settledCount == 1` for the stretch; the steer's `completedCount == 1`; the
  queue keeps the full emission order; the action log shows the steer write reaching the
  wire between the pumps (the pinned "reaches the model" half).
- **Why:** settlement stretches stay open across steering activity: the steer neither
  closes nor re-arms the stretch, and the stretch's settle closes it exactly once with
  the prompt completion.

### SS13 — Follow-up before settle completes exactly once after the prompt

- **Actor / boundary:** as SS12.
- **Given:** after the handshake: send `.prompt` (id 2); pump → `response_prompt_ack_2`;
  send `.follow_up` before settle (id 3); pump → `prompt_result_settled_2`; pump →
  `response_follow_up_3`.
- **When:** the scripted sequence above.
- **Then:** the follow-up submission keeps the stretch open and registers awaiting
  correlation; the settled prompt_result produces exactly
  `[.promptCompleted "2" (.result true .completed none), .settled]` while the follow-up
  has not completed (control: `completedCount "3" == 0` at that stage); the follow-up
  response then completes exactly once (`completedCount "3" == 1` overall); the session
  settled once across the follow-up activity (`settledCount == 1`, stretch closed); the
  queue keeps prompt-before-follow-up order; the action log binds the follow-up write to
  its position.
- **Why:** the pinned interaction — a follow-up submitted before settle neither steals
  nor pre-empts the prompt's completion; it completes exactly once after it. Whether omp
  opens a new settlement stretch for the follow-up's own run is a fence, not pinned
  here.

### SS14 — Each stretch settles exactly once across two stretches

- **Actor / boundary:** as SS12.
- **Given:** after the handshake: send `.prompt` (id 2); pump → `response_prompt_ack_2`;
  pump → `prompt_result_settled_2`; send `.abort_and_prompt` (id 3); pump →
  `response_abort_and_prompt_3`; pump → `prompt_result_settled_3`.
- **When:** the scripted sequence above.
- **Then:** the first stretch settles once with
  `[.promptCompleted "2" (.result true .completed none), .settled]` and closes with
  `engine.settled` true; the `abort_and_prompt` submission reopens the stretch and
  re-arms the engine's settlement (`stretchOpen` true, `settled` false,
  `pendingPrompts == [("2", .completed), ("3", .awaitingResult)]`); its response
  completes its command; the second stretch still is open before its settle with
  `settledCount` still 1; the second settlement produces exactly
  `[.promptCompleted "3" (.result true .completed none), .settled]`; at the end
  `settledCount == 2` across both stretches, each `promptCompleted` once, the
  `abort_and_prompt` completed once, and the final state has the stretch closed with
  `engine.settled` true.
- **Why:** each stretch's settle is observed exactly once — the re-arm through the
  engine's public `settled` field makes a second settlement observable instead of
  swallowed by the engine's single-shot stickiness.

### SS15 — Parse-error recovery is typed and non-fatal

- **Actor / boundary:** as SS11, driving the handshake and pumps with malformed lines.
- **Given:** script: spawn ok; read none → `malformed`; read none →
  `ready_v2_capability`; write ok; read none → `response_negotiate_protocol_1`; write
  ok; read none → `malformed`; read none → `response_prompt_ack_2`; read none →
  `prompt_result_settled_2`; with `.prompt` (id 2) sent after the handshake.
- **When:** the scripted sequence above.
- **Then:** the handshake accumulates one malformed parse error and still negotiates
  (`nextId == 2`); the malformed pump line returns `.parseError` and accumulates a
  second; the event queue is unchanged by parse errors; the engine and stretch
  bookkeeping are untouched by them; the next lines complete the prompt and settle the
  stretch exactly once; the action log shows no write for the malformed lines.
- **Why:** a recoverable single-line decode failure is typed, accumulated, and
  non-fatal — the driver's intake continues and the session completes normally.

### SS16 — Hook failures, EOF, and engine refusals surface typed

- **Actor / boundary:** as SS11, over eight small scripts, each exhausting at its
  failing hook.
- **Given:** eight scripts: spawn error "exec failed"; handshake write error "broken
  pipe" after the ready read; pump read error "read broke"; pump unarmed `timedOut`;
  pump EOF; pump of a second `ready_v2_capability` line from a post-ready state; send
  write error "pipe closed"; pump reply-write error "reply write failed" after the
  negotiate write.
- **When:** each script run against its entry point.
- **Then:** spawn failure is exactly `.error (.spawnFailed "exec failed")` with action
  log `[spawn]` — no other hook runs; the handshake write failure is exactly
  `.error (.writeFailed "broken pipe")` after the negotiate write; the pump read
  failure is exactly `.error (.readFailed "read broke")`; the unarmed timeout is
  exactly `.error (.readFailed <unarmed-read detail>)`; pump EOF is
  `.ok (.eof, <state unchanged>)`; the duplicate ready through the pump is exactly
  `.error (.engineFailed .duplicateReady)` with log `[readChunk none]` and no write; the
  send write failure is exactly `.error (.writeFailed "pipe closed")` with log
  `[write get_state bytes]`; the pump reply-write failure is exactly
  `.error (.writeFailed "reply write failed")` after the negotiate write.
- **Why:** every hook and engine refusal surfaces as the typed `SessionError` naming
  the failing path, EOF is a caller-decided terminal with state unchanged, and the
  action log pins that a refused step performs no further hooks.

### SS17 — Teardown with an open stretch refuses typed and changes nothing

- **Actor:** a session caller driving `Session.teardown` from `session_check` over
  the scripted `HookInterface` entries driven through the machine runner.
- **Boundary:** `Session.teardown` on the public driver surface; the typed refusal,
  the recorded hook-action log, and the caller-held state are the external boundary the
  scenario observes.
- **Given:** after the handshake, a `.prompt` (id 2) sent while its stretch is open
  (`stretchOpen` true, `settled` false); no further scripted hook results exist.
- **When:** `Session.teardown 5000 <state>` over the scripted hooks.
- **Then:** the result is exactly `.error .teardownWithOpenStretch`; the action log is
  byte-identical to the pre-call log — zero closeStdin and zero terminate calls (the
  count controls); the caller-held state is unchanged in every bookkeeping field:
  `stretchOpen` still true, `tornDown` false, `engine.settled` false, the prompt still
  registered in `pendingCommands`, the event queue untouched.
- **Why:** a teardown attempt before the final settle is a typed refusal that performs
  no hook and changes nothing; the exhausted script would fail loudly if any hook ran.

### SS18 — Teardown after the final settle: close, armed drain, exactly-once terminate

- **Actor / boundary:** as SS17, over the full handshake→prompt→settle→teardown path.
- **Given:** after the handshake: send `.prompt` (id 2); pump →
  `response_prompt_ack_2`; send `.follow_up` (id 3); pump → `prompt_result_settled_2`
  (the stretch closes — the settle that is final per the ruling above); then teardown
  with budget 5000 over a drain script: read `response_follow_up_3`, read `malformed`,
  read EOF.
- **When:** `Session.teardown 5000 <settled state>` over the scripted hooks, then the
  post-teardown refusals.
- **Then:** the stretch is closed before the call; teardown returns `.ok` with
  `tornDown` true and `stretchOpen` false; the drain processed the queued follow-up's
  response so its completion lands exactly once (`completedCount "3" == 1`) after the
  settle — the ruling's "teardown at settle cannot interrupt queued work"; the drain
  parse error is accumulated; the action log is exactly: (handshake and caller writes as
  scripted) closeStdin; readChunk (some 5000) ×3; terminate — `closeStdinCount == 1`,
  `terminateCount == 1`; after it, `Session.submit` and `Session.send` both refuse
  exactly `.error .submissionAfterTeardown` and a second teardown refuses exactly
  `.error .teardownAfterTeardown` — each with the action log unchanged by the refusal.
- **Why:** teardown after the final settle closes stdin, drains to EOF under the armed
  budget — completing in-flight submissions exactly once as their lines arrive — and
  terminates exactly once, after which every mutating entry point refuses typed.

### SS19 — Timed-out armed drain surfaces typed, terminates once, state retryable

- **Actor / boundary:** as SS17, over the settled path with a draining drain.
- **Given:** after the handshake, prompt ack, and settlement (stretch closed), teardown
  with budget 5000 over a drain script whose first armed read returns `timedOut`.
- **When:** `Session.teardown 5000 <settled state>` over the scripted hooks.
- **Then:** the result is exactly `.error .shutdownDeadlineExpired`; the action log is
  exactly: (handshake and caller writes) closeStdin; readChunk (some 5000); terminate —
  `terminateCount == 1` and no read after the timed-out one; the caller-held state is
  unchanged: settled, stretch closed, `tornDown` false (the failed attempt is retryable
  from the caller's state).
- **Why:** an expired armed drain deadline surfaces as the typed
  `shutdownDeadlineExpired` after exactly one terminate, mirroring the session driver's
  drain rule, and leaves the caller's state honest for a retry.

### SS20 — Fatal drain outcomes surface typed and still terminate exactly once

- **Actor / boundary:** as SS17, over three small drain scripts.
- **Given:** three teardowns from a closed-stretch state: drain read error "read broke";
  drain line whose engine reply write fails ("reply write failed"); drain line that is a
  duplicate `ready` frame from a post-ready state (engine refusal).
- **When:** each `Session.teardown 5000 <state>` over the scripted hooks.
- **Then:** the read failure is exactly `.error (.readFailed "read broke")`; the reply
  write failure is exactly `.error (.writeFailed "reply write failed")`; the engine
  refusal is exactly `.error (.engineFailed .duplicateReady)`; each action log ends
  closeStdin, the armed reads actually made, terminate — `terminateCount == 1` in all
  three; no outcome after the fatal one.
- **Why:** every fatal drain outcome surfaces typed and still terminates the child
  exactly once — no path leaves an unreaped child or an untyped failure.

### SS21 (base-compatible port) — red reconstruction note

In the base-compatible port of fe4f949 (see the Reachability field), SS21's
`stretchOpeners` conjunct is omitted and the post-failure assertion is
`!s2.stretchOpen`; every other Then clause runs unchanged, and the failing clause at
the defect-state base is the final teardown-succeeds assertion.

### SS21 — A rejected sole prompt closes the stretch; teardown then succeeds

- **Actor / boundary:** as SS17, over the send→reject→teardown path.
- **Given:** after the handshake, `.prompt` sent (id 2) with its stretch open; then a
  failed prompt response (`response_prompt_failure_2`); then teardown with budget 5000.
- **When:** `teardown` (while open, first), the failure pump, then `teardown` again.
- **Then:** the first teardown — while the stretch is open — refuses exactly
  `.error .teardownWithOpenStretch` with zero hook calls and the action log unchanged
  (the affirmative control that the gate still fires when it should); the failure pump
  produces exactly `[.promptNotAccepted "2" (some "rejected") (some "context_full")]`
  (no generic `failed` event) and closes the stretch — `stretchOpen == false`,
  `stretchOpeners == []`, `engine.settled == false`; the second teardown succeeds:
  `.ok` with `tornDown == true`, action log exactly closeStdin; readChunk (some 5000);
  terminate, `closeStdinCount == 1`, `terminateCount == 1`; post-teardown `submit`
  refuses exactly `.error .submissionAfterTeardown`.
- **Why:** the rejected prompt's stretch can never settle, so it closes on the failure
  exactly as a settle closes it — the session whose only prompt was rejected is
  reusable right up to and including teardown.

### SS22 (base-compatible port) — red reconstruction note

In the base-compatible port of fe4f949, SS22's `stretchOpeners` conjuncts
are omitted: the B-rejection, steer-failure, and pre-close stage assertions reduce to
`stretchOpen` alone, the post-A-rejection assertion to `!stretchOpen`; every other Then
clause runs unchanged, and the failing clauses at the defect-state base are the
post-A-rejection stretch-closed conjunct and the final teardown-succeeds assertions.

### SS22 — Only the last outstanding opener's failure closes the stretch

- **Actor / boundary:** as SS17, over a two-prompt stretch with a non-opener failure.
- **Given:** after the handshake: `.prompt` A sent (id 2); `.prompt` B sent (id 3) under
  the same stretch; B's failed response pumped; teardown attempted; `.steer` sent (id 4);
  steer's failed response pumped; teardown attempted; A's failed response pumped; then
  teardown with budget 5000.
- **When:** the scripted sequence above.
- **Then:** B's rejection produces `[.promptNotAccepted "3" ...]` and leaves the stretch
  OPEN with `stretchOpeners == ["2"]` — A still outstanding (control: teardown refuses,
  zero hooks); the steer's failure produces `[.failed "steer" "4" (some "busy") (some
  "session_busy")]` and leaves the stretch OPEN (control: teardown refuses, zero hooks —
  a non-opener failure never closes it); A's rejection produces
  `[.promptNotAccepted "2" ...]`, empties `stretchOpeners`, and closes the stretch; the
  final teardown succeeds: `.ok` with `tornDown == true`, `terminateCount == 1`; the
  event queue keeps emission order throughout.
- **Why:** the stretch closes exactly when nothing submitted under it can still produce
  settlement — opener failures remove only their own id, non-opener failures never
  close, and the last outstanding opener's failure closes it.

### SS23 — Abort mid-cycle: settlement closes, session reusable, teardown succeeds

- **Actor / boundary:** as the teardown scenarios' actor, driving send, pump, and
  teardown across an aborted cycle.
- **Given:** after the handshake: send `.prompt` (id 2); pump → `response_prompt_ack_2`;
  send `.abort` (id 3); pump → `response_abort_3`; pump →
  `prompt_result_aborted_settled_2` (status aborted, sessionSettled true); send `.prompt`
  (id 4); pump → `response_prompt_ack_4`; pump → `prompt_result_settled_4`; teardown with
  budget 5000 over an EOF drain.
- **When:** the scripted sequence above.
- **Then:** the prompt opens the stretch (outstanding opener "2"); the abort submission
  registers awaiting without disturbing it; the abort response completes the abort
  exactly once and leaves the stretch open pending settlement; the aborted settled
  result produces exactly `[.promptCompleted "2" (.result true .aborted none), .settled]`
  and closes the stretch (openers cleared, engine settled); the next prompt reopens and
  re-arms (opener "4") and completes and settles once; counted once each: the abort, both
  prompt completions, both prompt submissions, two settles; teardown succeeds
  (`tornDown`, one closeStdin, one terminate); the action log binds every write and read
  to its position.
- **Why:** an abort mid-cycle leaves the session reusable — the settlement observation
  closes the stretch, the next command opens a fresh one, and nothing completes twice.

### SS24 — bash cancelled mid-flight completes once without corrupting the session

- **Actor / boundary:** as SS23.
- **Given:** send `.bash "sleep 60"` (id 2, no stretch); send `.abort_bash` (id 3); pump
  → `response_abort_bash_3`; pump → `response_bash_cancelled_2`; pump the same bash
  response again; send `.get_state` (id 4); pump → `response_get_state_4`; teardown over
  an EOF drain.
- **When:** the scripted sequence above.
- **Then:** bash registers awaiting without opening a stretch; the abort_bash response
  completes abort_bash once and leaves bash awaiting; the cancelled bash response
  completes bash once (success true, `cancelled: true`); the duplicate surfaces exactly
  `.staleCompletion "2" "bash" <frame>`; both submissions terminal; the next command
  completes; no stretch opened and no settle observed across the whole run; teardown
  succeeds with one closeStdin and one terminate; the action log is exact.
- **Why:** a bash submit-and-cancel completes or cancels exactly once without
  corrupting the session — the duplicate terminator is stale, the session stays
  unsettled and reusable, and teardown works.

### SS25 — the abort_and_* family and cancel_subagent correlate exactly once out of order

- **Actor / boundary:** as SS23.
- **Given:** send `.abort_and_restore_queue` (2), `.abort_and_deliver_queue` (3),
  `.cancel_subagent` (4); pump the responses out of order (4, 2, 3), then the restore
  response again; teardown over an EOF drain.
- **When:** the scripted sequence above.
- **Then:** all three registered awaiting; the out-of-order completions each bind their
  own id, command name, and full frame; the duplicate restore response surfaces exactly
  `.staleCompletion "2" "abort_and_restore_queue" <frame>`; each command counted once;
  the queue keeps emission order; the family leaves the session reusable and unsettled
  (no stretch opened, no settle observed); teardown succeeds with one closeStdin and one
  terminate.
- **Why:** the abort-and-queue family and subagent cancellation ride the same id
  correlation — exactly once, out-of-order safe, duplicate stale — without any stretch
  or settlement side effect.

### SS26 — deferred settlement: the unsettled aborted result keeps the stretch open

- **Actor / boundary:** as SS23.
- **Given:** send `.prompt` (2); pump → `response_prompt_ack_2`; send `.abort` (3); pump
  → `response_abort_3`; pump → `prompt_result_aborted_2` (status aborted,
  sessionSettled false); pump → `session_settled`; send `.get_state` (4); pump →
  `response_get_state_4`; teardown over an EOF drain.
- **When:** the scripted sequence above.
- **Then:** the abort response completes once and leaves the stretch open; the aborted
  result produces exactly `[.promptCompleted "2" (.result true .aborted none)]` — no
  settled event — and the stretch stays open (opener "2" outstanding);
  `session_settled` produces exactly `[.settled]` and closes it (openers cleared, engine
  settled); the next command completes once; counted once each: abort, prompt
  completion, next command, one settle; teardown succeeds.
- **Why:** settlement, not the abort, closes the stretch — with settlement deferred the
  stretch stays open across the prompt's terminal result, and the deferred
  `session_settled` closes it.

### SS27 — Deferred settlement twin does not close a re-armed stretch

- **Actor / boundary:** as SS23, driving send, pump, and teardown across a settled
  prompt followed by a re-armed second prompt.
- **Given:** after the handshake: send `.prompt` (id 2); pump → `response_prompt_ack_2`;
  pump → `prompt_result_settled_2` (first settlement observed, stretch closes); send
  `.prompt` (id 3, the re-arm); pump → `session_settled` (the bare twin, before prompt
  3's ack); pump → `response_prompt_ack_3`; pump → `prompt_result_settled_3`; teardown
  with budget 5000 over an EOF drain.
- **When:** the scripted sequence above.
- **Then:** the first stretch settles once with
  `[.promptCompleted "2" (.result true .completed none), .settled]` and closes; the
  second prompt re-arms the stretch (`stretchOpen` true, `engine.settled` false,
  `stretchOpeners == ["3"]`, `engine.pendingPrompts == [("2", .completed),
  ("3", .awaitingResult)]`); the twin pump produces exactly `[]` (no `.settled` event)
  and leaves the stretch open and unsettled with `stretchOpeners == ["3"]`,
  `engine.pendingPrompts == [("2", .completed), ("3", .awaitingResult)]`, and
  `settledCount == 1`; the prompt ack completes exactly once and leaves that state
  intact; the second settlement produces exactly
  `[.promptCompleted "3" (.result true .completed none), .settled]` and closes the
  stretch; counted once each: both prompt acks, both prompt completions, two settles;
  teardown succeeds (`tornDown`, one closeStdin, one terminate) with the exact action
  log.
- **Why:** after a settlement is observed, a re-armed stretch ignores the deferred bare
  `session_settled` twin: the new stretch closes only on its own opener's terminal
  outcome, and no settled event is reported for a prompt omp has not started.

## Decision record — streaming delta surfacing (SS28–SS29)

- **Reachability: `new surface` for SS28 and SS29.** Base observation at revision
  `88c89d96866924b338f66096f579613447c20126`, extracted with
  `git archive 88c89d96866924b338f66096f579613447c20126 | tar -x -C <fresh temporary
  directory outside the repository>`: `OmpRpc/Session.lean` carries the
  `messageDelivered`/`messageMismatch` passes into `SessionEvent`, but has no event
  carrying an individual streaming delta under any name — `foldOutcome` maps only
  `.messageDelivered` and `.messageMismatch` from the engine's streaming outcomes, and
  `Session.pump` admits each line through `Session.step` without any delta event. A
  detector scanning `OmpRpc/Session.lean` at that revision for `messageDelta` finds no
  match. Affirmative control for the same detector: it finds the `.messageDelivered`
  mapping arm (`OmpRpc/Session.lean:610`), the `.messageMismatch` arm (`:612`), and the
  pinned SS11–SS27 scenarios demonstrate those session boundaries. Compile-safe base
  probes running the scripted `HookInterface` substrate against that revision observed:
  pumping the ready handshake, prompt ack, `message_start`, two `text_delta`
  `message_update` lines, a matching `message_end`, and a settled `prompt_result`
  yielded per pump: ack `.line [.completed "2" "prompt" <ack>] []`; `message_start`
  `.line [] []`; each `text_delta` line `.line [] []` (zero fragment-bearing events);
  matching `message_end` `.line [.messageDelivered (some "msg-1") <end>] []`; and
  `prompt_result` `.line [.promptCompleted "2" (.result true .completed none), .settled] []`;
  the queued events were exactly a completed negotiate response, the completed prompt
  ack, `messageDelivered (some "msg-1")`, `promptCompleted`, and `settled`. Pumping the
  same lines with a divergent `message_end` differed only at that pump:
  `.line [.messageDelivered (some "msg-1") <divergent end>, .messageMismatch (some "msg-1") <assembled>] []`,
  with both events in the queued list and still zero fragment events. No cut is
  constructed: the contract runs green against the final bytes.
- **Mock shape:** unchanged from the earlier records — the IO-Ref-backed scripted
  `HookInterface` substrate with synchronous machine runner, scripted read/write results
  and a recorded action log. The streaming `message_start`/`message_update`/`message_end`
  lines are built in Lean as typed `Frame` values and encoded with `encodeFrame` into
  scripted line bytes; no new fixture files and no real child, network, model, or clock.
- **Relational assertions:** exact typed event lists per pump — each `.line` carries the
  full `SessionEvent.messageDelta` value including the exact `AssistantMessageEvent`
  (with its `partial` snapshot) and `messageId` `some "msg-1"` — beside the complete
  queued-event list binding delta-before-delivered order, the completed prompt and
  negotiate frames, and the settled/completed tail unchanged. `mismatchCount` counts
  `messageMismatch` events so SS28 asserts zero and SS29 asserts one beside the exact
  list.
- **Repository paths:** subject `OmpRpc/Session.lean`; check source
  `tests/session/SessionCheck.lean`; record `tests/session/session-contract.md`; runner
  `tests/session/run.sh`; scenario sections `### SS28`–`### SS29` in this file. No new
  fixtures.
- **Focused command (runs SS1–SS29 in one suite):** `nix develop "path:$PWD" -c
  bash tests/session/run.sh` from the worktree root; exits nonzero on any mismatch.
- **Scope fences:** `SessionEvent.messageDelta` is the only new event surface; the
  engine's reassembly and mismatch semantics remain pinned by EN17–EN20, and
  `message_start`/delivered/settled behavior stays unchanged. Scenario ids are `SS`-prefixed.

### SS28 — Pump-time delta surfacing over a matching stream

- **Actor:** A session caller driving `Session.handshake`, `Session.send`, and
  `Session.pump` from `session_check` over the scripted in-process `HookInterface`
  substrate.
- **Boundary:** `Session.pump` on the public `OmpRpc.Session` driver surface; the pumped
  `.line` events, replies, queued state, and action log are observed.
- **Given:** After the handshake (spawn, ready, negotiate write, negotiate response),
  a `.prompt` send (id `2`), then scripted lines: prompt ack `response_prompt_ack_2`;
  `message_start` (assistant, empty content, `messageId` `msg-1`); two `message_update`
  lines with `text_delta` events `"hel"` then `"lo world"` at contentIndex `0` and
  partial snapshots whose text is `"hel"` then `"hello world"`;
  a matching `message_end` delivering `"hello world"` with `completedAt` `20`; and
  settled `prompt_result_settled_2`.
- **When:** `Session.pump` is called once per scripted line in order after the prompt
  send.
- **Then:** The ack pump emits `[.completed "2" "prompt" <ack>]`; the `message_start`
  pump emits `[]`; each `text_delta` pump emits exactly one
  `.messageDelta (some "msg-1") (.textDelta 0 <fragment> <partial>)` with the exact
  typed event and no reply; the matching `message_end` pump emits exactly
  `[.messageDelivered (some "msg-1") <end message>]` with no `.messageMismatch`; the
  settled `prompt_result` pump emits
  `[.promptCompleted "2" (.result true .completed none), .settled]`. The queued events
  are exactly the negotiate completion, prompt ack completion, the two exact
  `messageDelta` events in fragment order, `messageDelivered`, `promptCompleted`, and
  `settled`, with `mismatchCount == 0`; the recorded action log binds the writes and
  reads to their positions.
- **Why:** Streaming deltas surface through `Session.pump` with their exact typed events
  and frame `messageId` before the delivered message, while a matching end frame adds no
  mismatch and the completed/settled events are unchanged.

### SS29 — Pump-time delta surfacing with a divergent end frame

- **Actor / boundary:** as SS28.
- **Given:** As SS28, except the scripted `message_end` delivers the assistant message
  with text `"goodbye world"` (and `completedAt` `20`) while the two streamed
  `text_delta` fragments remain `"hel"` and `"lo world"` (assembling to `"hello world"`).
- **When:** The same sequence of `Session.pump` calls.
- **Then:** The two `text_delta` pumps each emit exactly
  `.messageDelta (some "msg-1") (.textDelta 0 <fragment> <partial>)`; the divergent
  `message_end` pump emits exactly
  `[.messageDelivered (some "msg-1") <divergent end message>, .messageMismatch (some "msg-1") <assembled>]`
  with the assembled assistant message unmasked (`completedAt := none`); the settled
  `prompt_result` pump emits the unchanged completion and settlement events. The queued
  events are exactly the negotiate completion, prompt ack, both exact `messageDelta`
  events, `messageDelivered`, `messageMismatch` with bound operands, `promptCompleted`,
  and `settled`, with `mismatchCount == 1`; the action log is exact.
- **Why:** Deltas surface before the delivered/mismatch pair at pump time, and the
  mismatch observation binds the delivered divergent end frame to the faithful streamed
  assembly.

## Decision record — typed completion refusal (SS30–SS31)

- **Reachability: `red` for SS30 and SS31.** Base observation at revision
  `32092faa98f69177ca9eb5a851984bf60bd036fd`, extracted with
  `git archive 32092faa98f69177ca9eb5a851984bf60bd036fd | tar -x -C <fresh temporary
  directory outside the repository>`: `responseEvents` maps every non-failed correlated
  response to `.completed` regardless of data shape (base `OmpRpc/Session.lean:546-551`),
  so the base-compatible ported scenarios observe each malformed or mismatched success
  ack complete as `.completed` (`completedCount == 1`), failing their `completedCount == 0`
  assertions while the control completion and uncorrelated passthrough hold.
- **Actor:** caller of `Session.submit` + `Session.step` (pure core) over hand-written
  scripted JSONL fixtures.
- **Boundary:** the driver's success-response → event mapping for a correlated response
  whose decoded data does not bind to the submitted command's declared payload family —
  `responseEvents` over `bindResponseData`, including the no-registry-record fallback
  keyed on the frame's command name. `.uncorrelatedFrame` and `staleCompletion`
  passthrough are outside the boundary and must not change.
- **Observable outcome:** a success response that decodes but whose data is outside the
  submitted command's declared family emits exactly one
  `SessionEvent.completionRefused (id, command, detail)` — `id` bound to the submitted
  correlation id, `command` bound to the submitted command name, `detail` the exact
  refusal string
  `response data for command '<command>' does not bind to its declared payload family: expected <declared>, got <actual>`
  — with no `.completed` for that id and the submission marked finished; affirmative
  controls prove the refusal does not over-apply.
- **Base-compatible port (red side):** at the base revision the `completionRefused`
  constructor does not exist, so the ported scenarios replace exactly the refusal-event
  equality assertions with the base-visible form `completedCount "<id>" == 0` (the
  submission does not complete), which fails at base because the count is 1; they retain
  the submission-finished assertion, the steer-ack completion control, the uncorrelated
  unknown-command passthrough control, and the uncorrelated no-completion control. Every
  other assertion is dropped only where it references the new constructor, matching the
  SS21/SS22 port pattern.
- **Mock shape:** no external system. Typed values built in Lean plus hand-written
  sanitized JSONL fixtures read by this harness only; pure deterministic entry points;
  no clock, child, network, or model. Fixture ids align with the engine-assigned
  correlation ids of the existing SS1–SS10 idiom: SS30 submits steer/abort/get_state in
  that order (ids 1/2/3) and uses the third id; SS31 submits steer/abort/get_state/get_state
  (ids 1/2/3/4), using id 3 for variant (a) and the second get_state's id 4 for variant
  (b).
- **Fixtures (exact bytes):**
  - `response_get_state_nodata_1.jsonl`:
    `{"id":"3","type":"response","command":"get_state","success":true}`
  - `response_set_slow_mode_mismatch_1.jsonl`:
    `{"id":"3","type":"response","command":"set_slow_mode","success":true,"data":{"enabled":true}}`
  - `response_unknown_cmd_raw_1.jsonl`:
    `{"id":"4","type":"response","command":"frobnicate","success":true,"data":{"note":"untyped"}}`
- **Repository paths:** subject `OmpRpc/Session.lean`; check source
  `tests/session/SessionCheck.lean` (`runSS30`/`runSS31` and `main` registration after
  `runSS29`); record `tests/session/session-contract.md`; fixtures
  `tests/session/fixtures/`; runner `tests/session/run.sh`.
- **Focused command (runs SS1–SS31 in one suite):** `nix develop "path:$PWD" -c bash
  tests/session/run.sh` from the worktree root; exits nonzero on any mismatch.
- **Explicitly unpinned:** the no-registry-record fallback's frame-command keying is
  observable only by synthesizing a driver state whose engine holds a pending id the
  registry lacks — wiring, not a caller path; it stays an implementation detail of the
  boundary statement, not a scenario.

### SS30 — A typed command's success response without `data` refuses completion

- **Actor:** A session caller driving `Session.submit` and `Session.step` from
  `session_check` over hand-written scripted JSONL fixtures.
- **Boundary:** The driver's success-response → event mapping on the pure
  `OmpRpc.Session` core surface; the step's emitted events, queued state, and submission
  registry are observed.
- **Given:** Fresh `SessionDriverState.new`; `.steer`, `.abort`, `.get_state` submitted
  in that order (ids 1, 2, 3); `response_get_state_nodata_1` (id 3, command `get_state`,
  success, no `data` member) and `response_steer_1` (id 1, command `steer`, success, no
  `data` member).
- **When:** `Session.step` consumes `response_get_state_nodata_1`, then `Session.step`
  consumes `response_steer_1`.
- **Then:** The get_state step's events are exactly
  `[.completionRefused "3" "get_state" "response data for command 'get_state' does not bind to its declared payload family: expected sessionState, got noData"]`;
  `completedCount "3" == 0` in that step's accumulated queue; the registry records id 3
  `finished` (alongside ids 1 and 2 still `awaiting`); the steer ack completes as exactly
  `[.completed "1" "steer" <frame>]` — affirmative control that a declared no-data
  command's data-less success still completes.
- **Why:** A success response for a typed command whose decoded data is `noData` surfaces
  a typed refusal naming the submitted command and the parse refusal detail, never a
  `.completed`, while a no-data command's bare ack keeps completing.

### SS31 — Payload-family mismatch and untyped raw data refuse; uncorrelated and no-data controls hold

- **Actor:** As SS30.
- **Boundary:** As SS30; the refusal binds the submitted command name and correlation id
  even when the response frame carries a different command.
- **Given:** Fresh `SessionDriverState.new`; `.steer`, `.abort`, `.get_state`,
  `.get_state` submitted in that order (ids 1, 2, 3, 4);
  `response_set_slow_mode_mismatch_1` (id 3, command `set_slow_mode`, data
  `{"enabled":true}`), `response_steer_1` (id 1), `response_unknown_cmd_raw_1` (id 4,
  command `frobnicate`, data `{"note":"untyped"}`, which the wire decodes to `.raw`);
  plus a fresh state for the uncorrelated control.
- **When:** `Session.step` consumes `response_set_slow_mode_mismatch_1`, then
  `response_steer_1`, then `response_unknown_cmd_raw_1`; separately `Session.step`
  consumes `response_unknown_cmd_raw_1` from a fresh state with no pending submissions.
- **Then:** Variant (a)'s step emits exactly
  `[.completionRefused "3" "get_state" "response data for command 'get_state' does not bind to its declared payload family: expected sessionState, got enabled"]`,
  `completedCount "3" == 0`, and marks id 3 `finished`; the steer ack completes as
  exactly `[.completed "1" "steer" <frame>]`; variant (b)'s step emits exactly
  `[.completionRefused "4" "get_state" "response data for command 'get_state' does not bind to its declared payload family: expected sessionState, got raw"]`,
  `completedCount "4" == 0`, and marks id 4 `finished`; the uncorrelated step emits
  exactly `[.uncorrelatedFrame <frame>]` unchanged with `completedCount "4" == 0` —
  affirmative controls that unknown commands pass through when uncorrelated and that
  declared no-data commands still complete.
- **Why:** Refusal binds both operands — the submitted command's declared payload family
  (`sessionState`) and the actual decoded constructor (`enabled`, `raw`) — under the
  submitted correlation id, and does not over-apply to uncorrelated frames or no-data
  commands.

## Decision record — typed completion accessors (SS32–SS34)

- **Reachability: `new surface` at base revision
  `32092faa98f69177ca9eb5a851984bf60bd036fd`.** Base observation: the base tree was
  extracted outside the repository with
  `git archive 32092faa98f69177ca9eb5a851984bf60bd036fd | tar -x -C <fresh temporary
  directory outside the repository>`.
  The detector scan in that copy,
  `grep -rn "completedData?\|completedPayloadFor?\|selectCompleted\|completedSessionState?\|completedBashResult?\|completedSubagents?" --include="*.lean" .`,
  found no matches (exit 1): the accessor boundary is absent under any name at the base.
  Affirmative control for the same detector, run in the same copy,
  `grep -rn "inductive SessionEvent\|inductive ResponseData\|def responseEvents" --include="*.lean" OmpRpc/`,
  matched:
  `OmpRpc/Session.lean:144:inductive SessionEvent where`,
  `OmpRpc/Session.lean:546:private def responseEvents (id command : String) (response : Frame) :`,
  and `OmpRpc/Value.lean:828:inductive ResponseData where`.
  No cut is constructed; the contracts are pinned green on the final bytes.
- **Actor:** caller of the public `Session.completed*?` accessors over `SessionEvent`
  values — positives produced by `Session.submit` + `Session.step` over scripted frames,
  near-miss controls as directly constructed `SessionEvent` values (the accessor
  boundary takes the event, so a constructed event is a legitimate control input, not a
  boundary crossing).
- **Boundary:** the accessor family — `Session.completedData?` plus the 30 per-family
  accessors — each binding the event's submitted command name, the response frame's own
  command name (must equal it), and the payload constructor family.
- **Observable outcome:** each per-family accessor returns `some <exact typed payload>`
  exactly for its command set's well-formed success completion and `none` for everything
  else — a different command's event, a same-command event carrying a different payload
  family, a refused/failed/non-response event. `completedData?` returns the decoded data
  of any success completion.
- **Mock shape:** no external system. Positives: typed values built in Lean and frames
  decoded from hand-written sanitized JSONL fixtures or constructed as public `Frame`
  values, driven through `Session.submit`/`Session.step`. Controls: constructed
  `SessionEvent` values. No clock, child, network, or model.
- **Repository paths:** subject `OmpRpc/Session.lean`; check source
  `tests/session/SessionCheck.lean` (`runSS32`–`runSS34` and `main` registration after
  `runSS31`); record `tests/session/session-contract.md`; fixtures
  `tests/session/fixtures/`; runner `tests/session/run.sh`.
- **Focused command:** `nix develop "path:$PWD" -c bash tests/session/run.sh` from the
  worktree root; exits nonzero on any mismatch.
- **Fixture bytes (exact):**
  - `response_get_subagents_1.jsonl`:
    `{"id":"1","type":"response","command":"get_subagents","success":true,"data":{"subagents":[{"id":"sub-1","index":0,"agent":"scout","agentSource":"bundled","status":"running","lastUpdate":7}]}}`
    — the subagent object carries exactly the required fields
    `id`, `index`, `agent`, `agentSource`, `status`, and `lastUpdate` that `decodeSubagentSnapshot`
    reads before its optional fields; id `1` matches the first submission from a fresh
    state.
- **Explicitly unpinned:** accessor behavior on a `staleCompletion` event and the
  no-record-fallback path; the accessors' `none`-on-non-completed behavior is covered by
  the constructed-event controls in SS32 and the refusal/failure/uncorrelated controls in
  SS34.

### SS32 — Headline typed accessors bind fixture payloads; near-miss events yield none

- **Actor:** A session caller driving `Session.submit` and `Session.step` and reading the
  emitted event through the public `Session.completed*?` accessors.
- **Boundary:** The public accessor surface over `SessionEvent`, fed positives from the
  pure `OmpRpc.Session` driver and controls as directly constructed events.
- **Given:** Existing fixtures `response_get_state_2` (id 2, command `get_state`, data
  `{"sessionId":"session-2"}`), `response_bash_cancelled_2` (id 2, command `bash`,
  cancelled bash payload), and new `response_get_subagents_1` (id 1, command
  `get_subagents`, minimal subagent snapshot); three fresh states each submitting the
  preceding command needed to mint the fixture's correlation id (`steer` then `get_state`
  for id 2; `steer` then `bash` for id 2; `get_subagents` first for id 1); constructed
  events: `.completed "9" "get_state"` with frame command `get_state` carrying
  `.enabled true`; `.completed "9" "get_state"` with frame command `set_slow_mode`
  carrying `.sessionState <fixture state>`; `.completionRefused "9" "get_state" <detail>`;
  `.failed "get_state" "9" (some "busy") (some "session_busy")`.
- **When:** `Session.step` consumes each fixture response; the constructed events are fed
  directly to the accessors.
- **Then:** Each response step emits its `.completed` event carrying the raw fixture
  frame; `completedSessionState?` returns exactly `some <fixture-derived SessionState>`,
  `completedBashResult?` returns exactly `some <fixture-derived BashResult>`, and
  `completedSubagents?` returns exactly `some <fixture-derived subagent list>`. On the
  get_state event, `completedBashResult?` and `completedSubagents?` are `none` and
  `completedData?` is exactly `some (.sessionState <fixture-derived SessionState>)`. The
  same-command/wrong-family event, the same-family/wrong-frame-command event, the
  completionRefused event, and the failed event each yield `none` from
  `completedSessionState?`, and the last two yield `none` from `completedData?`.
- **Why:** Each headline accessor binds the submitted command, the response frame's
  command, and the payload constructor family to the exact typed value decoded from a
  serialized fixture, and rejects wrong-family, wrong-frame-command, refused, and failed
  near-misses.

### SS33 — Shared-family accessors bind every command in their declared set

- **Actor:** A session caller driving `Session.submit` and `Session.step` and reading the
  emitted event through `Session.completedCancellation?` and `Session.completedEnabled?`.
- **Boundary:** The shared-family accessors over `SessionEvent`, with positives through
  the driver.
- **Given:** Five fresh states submitting, respectively, `new_session`, `switch_session`,
  `cancel_subagent`, `set_slow_mode`, and `set_ask_dialog`; each stepped with a
  constructed `.response` for id 1 carrying `.cancellation { cancelled := true }`,
  `.cancellation { cancelled := false }`, `.cancellation { cancelled := true }`,
  `.enabled true`, and `.enabled false`.
- **When:** `Session.step` consumes each constructed success response.
- **Then:** Each step emits its completion with the raw constructed frame;
  `completedCancellation?` returns exactly the `CancellationResult` payload for each of
  the `new_session`, `switch_session`, and `cancel_subagent` events;
  `completedEnabled?` returns exactly the flag for each of the `set_slow_mode` and
  `set_ask_dialog` events. On the `set_slow_mode` event `completedCancellation?` is
  `none`; on the `new_session` event `completedEnabled?` is `none`.
- **Why:** Multi-command payload families bind every declared command name to the exact
  payload and do not leak across families.

### SS34 — Every remaining family binds its exact payload; refused, failed, and uncorrelated events yield none

- **Actor:** A session caller driving `Session.submit` and `Session.step` and reading the
  emitted event through each remaining public `Session.completed*?` accessor.
- **Boundary:** The remaining 25 per-family accessors over `SessionEvent`, with positives
  through the driver and refusal/failure/uncorrelated controls.
- **Given:** For each remaining accessor family, a fresh state submitting its command and
  stepping a constructed protocol-valid success `.response` for id 1 carrying the typed
  payload: `remove_queued_message`, `promote_queued_message`, `abort_and_restore_queue`,
  `abort_and_deliver_queue`, `clear_context`, `open_session`, `set_fast_mode`,
  `cycle_thinking_level` (both a selected level and the nullable `none` result),
  `get_available_thinking_levels`, `set_cache_warming`, `get_session_lease`, `goal`,
  `set_todos`, `set_event_filter`, `set_host_tools`, `set_host_uri_schemes`,
  `set_subagent_subscription`, `set_model`, `cycle_model` (both a selected result and the
  nullable `none` result), `get_available_models`, `get_model_picker`,
  `get_available_commands`, `get_session_stats`, `get_messages`, and
  `get_messages_page`. Controls: a fresh state submitting `steer`, `abort`, `get_state`
  and stepping the data-less fixture `response_get_state_nodata_1` (driver-produced
  `.completionRefused`); a constructed `.failed "get_state" "1" (some "busy") (some
  "session_busy")` event; and a fresh state stepping the unattached response frame
  `.response (some "77") "abort" true .noData none none` (driver-produced
  `.uncorrelatedFrame`).
- **When:** `Session.step` consumes each constructed success frame; the three controls
  are produced by their described steps or constructed directly.
- **Then:** Each success step emits its completion with the raw constructed frame and its
  accessor returns exactly the typed payload (`completedThinkingLevelCycle?` and
  `completedModelCycle?` return `some <result>` for the selected result and `some none`
  for the nullable `none` result). The refusal step emits
  `.completionRefused "3" "get_state" "response data for command 'get_state' does not bind to its declared payload family: expected sessionState, got noData"`,
  and `completedData?` and `completedSessionState?` are `none` on it; `completedData?` is
  `none` on the failed event; the unattached step emits `[.uncorrelatedFrame <frame>]` and
  `completedData?` is `none` on that event.
- **Why:** Every remaining non-prompt tier-1 payload family has an exact typed binding,
  including both nullable shapes, and accessors never read a refusal, failure, or
  uncorrelated observation as data.

## Decision record amendment — no-data ack accessor (SS35)

- **Amended boundary:** The accessor family additionally includes
  `Session.completedAck? : SessionEvent → Option Unit`, binding the no-data command set
  (`steer`, `follow_up`, `abort`, `resume`, `abort_bash`, `set_steering_mode`,
  `set_follow_up_mode`, `set_interrupt_mode`, `set_auto_compaction`,
  `set_auto_retry`, `abort_retry`, `set_thinking_level`, `set_session_name`,
  `steer_subagent`, `set_label`) together with the response frame's command-name
  equality and the `.noData` declared payload family through
  `selectCompleted`/`completedPayloadFor?`. `abort_and_prompt` stays excluded under the
  prompt fence.
- **Reachability: `new surface` at base revision
  `32092faa98f69177ca9eb5a851984bf60bd036fd`.** Base observation: the base tree was
  extracted outside the repository with
  `git archive 32092faa98f69177ca9eb5a851984bf60bd036fd | tar -x -C <fresh temporary
  directory outside the repository>`.
  The detector scan in that copy,
  `grep -rn "completedAck?" --include="*.lean" .`,
  found no matches (exit 1), and the extended scan adding `completedAck?` to the six
  existing accessor symbols
  (`completedData?`, `completedPayloadFor?`, `selectCompleted`,
  `completedSessionState?`, `completedBashResult?`, `completedSubagents?`) likewise
  found no matches (exit 1): the ack accessor boundary is absent under any name at the
  base. Affirmative control for the same detector, run in the same copy,
  `grep -rn "inductive SessionEvent\|inductive ResponseData\|def responseEvents" --include="*.lean" .`,
  matched `OmpRpc/Session.lean:144:inductive SessionEvent where`,
  `OmpRpc/Session.lean:546:private def responseEvents (id command : String) (response : Frame) :`,
  and `OmpRpc/Value.lean:828:inductive ResponseData where`.
  No cut is constructed; the contract is pinned green on the final bytes.
- **No-record fallback event command:** In `foldOutcome`'s no-record
  fallback the event command now prefers the response frame's command over the engine's
  registered command (`OmpRpc/Session.lean:970` in the correction tree; at base the
  fallback passed the engine's command to `responseEvents`). The path stays explicitly
  unpinned wiring under the C2 record's caveat.
- **Actor:** A session caller driving `Session.submit` and `Session.step` and reading
  the emitted event through `Session.completedAck?`.
- **Boundary:** The `Session.completedAck?` accessor over `SessionEvent`, with
  positives through the driver and near-miss controls.
- **Given:** For each of the 15 no-data commands, a fresh state submitting that command
  and stepping a constructed `.response (some "1") "<command>" true .noData none none`
  success frame. Controls: a fresh state submitting `steer` then `get_state` and
  stepping the protocol-valid fixture `response_get_state_2`; a constructed steer event
  carrying `.raw` data; a fresh state submitting `steer`, `abort`, `get_state` and
  stepping the data-less fixture `response_get_state_nodata_1` (driver-produced
  `.completionRefused`); a constructed `.failed "steer" "9" (some "busy") (some
  "session_busy")` event; and a fresh state submitting `set_slow_mode` and stepping a
  constructed `.enabled true` success frame.
- **When:** `Session.step` consumes each constructed or fixture response; the
  constructed events are fed directly to `completedAck?`.
- **Then:** Each no-data command's step emits its driver completion
  `.completed "1" "<command>" <frame>` carrying the raw frame and
  `completedAck? == some ()` for that command individually. `completedAck?` is `none` on
  the driver-produced `get_state` completion, on the constructed steer event carrying
  `.raw` data, on the driver-produced `completionRefused` event, on the constructed
  `.failed` event, and on the driver-produced `set_slow_mode` completion.
- **Why:** The no-data ack accessor binds set membership and the declared `.noData`
  payload family while rejecting typed-command completions and refused or failed
  observations.

## Decision record — tier-3 envelope pass-through (SS36–SS43)

Fields shared by scenarios SS36–SS43; each scenario's own section states its given,
when, then, and why.

- **Reachability: `new surface` for SS36–SS43.** Base observation at revision
  `0aaacf56aac0a035a7549ff6ef8a46941e55998c`, extracted with
  `git archive 0aaacf56aac0a035a7549ff6ef8a46941e55998c | tar -x -C <fresh temporary
  directory outside the repository>`: at the base, a frame whose `type` member names a
  tier-3 event decodes through `OmpRpc/Wire.lean`'s fall-through to
  `Frame.unknown_frame`, produces no engine outcome (`OmpRpc/Engine.lean`'s
  `handleFrame` catch-all), and therefore produces no `SessionEvent` — the session
  layer carries no tier-3 event under any name. A detector scanning the extracted
  base's `OmpRpc/` for the seven tier-3 wire names and for `tier3Event` finds no
  match; the affirmative control for the same detector finds the existing
  pass-through arms and the `SessionEvent` inductive, proving the detector works.
  Compile-safe base probe: stepping a `Frame.unknown_frame` object whose `type`
  member is `"model_changed"` through the base `Session.step` on
  `SessionDriverState.new` observes `events == []`, while the pinned SS1–SS10
  scenarios demonstrate the same step path observes events when the engine produces
  an outcome. No cut is constructed: the contract runs green against the final bytes.
- **Mock shape:** none. Every scenario drives the pure public `Session.step` over
  frames decoded from hand-written sanitized JSONL fixtures through the public
  `decodeFrame` on `SessionDriverState.new`. No hook, child, clock, network, or model
  is involved; the only filesystem input is the suite's own fixtures.
- **Repository paths:** subject `OmpRpc/Session.lean` (`SessionEvent.tier3Event` and
  the `foldOutcome` pass-through arm); check source `tests/session/SessionCheck.lean`;
  fixtures `tests/session/fixtures/event_<wire_name>.jsonl` (seven) and
  `tests/session/fixtures/event_unknown_kind.jsonl`; runner `tests/session/run.sh`;
  scenario sections `### SS36`–`### SS43` in this file.
- **Focused command (runs SS1–SS43 in one suite):** `nix develop "path:$PWD" -c
  tests/session/run.sh` from the worktree root; exits nonzero on any mismatch.
- **Scope fences:** the pass-through is the only new session surface — the driver adds
  no state change, no stretch interaction, no completion bookkeeping for tier-3
  events; `SessionEvent.tier3Event` is the only new event constructor, appended after
  the existing ones. Tier-1 and tier-2 decoding and every existing event's shape are
  unchanged. No existing scenario's expectation changes; the only
  `SessionCheck.lean` change is the compile-only `eventStr` arm. Scenario ids are
  `SS`-prefixed.

### SS36 — A `model_changed` frame passes through as one typed event

- **Actor:** A session caller stepping a decoded frame through the public
  `Session.step` on `SessionDriverState.new`.
- **Boundary:** The returned `SessionStep.events`, with `SessionStep.replies` and the
  next state's event queue as absence/ordering assertions.
- **Given:** One-line fixture `event_model_changed.jsonl`,
  `{"type":"model_changed","model":"demo-model"}`.
- **When:** The line's bytes are decoded with `decodeFrame defaultMaxFrameBytes`,
  yielding `.unknown_frame raw`, and the decoded frame is stepped through
  `Session.step` on `SessionDriverState.new`.
- **Then:** The step's events equal exactly `[.tier3Event .modelChanged raw]` by full
  operand equality — the kind operand is the literal `.modelChanged` constructor, the
  frame's `type` member equals `some (.str "model_changed")`, and the payload operand
  equals the decoded frame's own `raw` (the whole frame object including its `type`
  member, compared against the decoded value, never a retyped fixture copy); the next
  state's event queue equals the same single event; `replies == []`; no completion,
  stale, or uncorrelated event is fabricated.
- **Why:** A tier-3 event reaches the caller as one typed event carrying the engine's
  envelope unchanged — pattern match without parsing raw JSON.

### SS37 — A `thinking_level_changed` frame passes through as one typed event

- **Actor:** A session caller stepping a decoded frame through the public
  `Session.step` on `SessionDriverState.new`.
- **Boundary:** The returned `SessionStep.events`, with `SessionStep.replies` and the
  next state's event queue as absence/ordering assertions.
- **Given:** One-line fixture `event_thinking_level_changed.jsonl`,
  `{"type":"thinking_level_changed","thinkingLevel":"high"}`.
- **When:** The line's bytes are decoded with `decodeFrame defaultMaxFrameBytes`,
  yielding `.unknown_frame raw`, and the decoded frame is stepped through
  `Session.step` on `SessionDriverState.new`.
- **Then:** The step's events equal exactly
  `[.tier3Event .thinkingLevelChanged raw]` by full operand equality — the kind
  operand is the literal `.thinkingLevelChanged` constructor, the frame's `type`
  member equals `some (.str "thinking_level_changed")`, and the payload operand equals
  the decoded frame's own `raw` (the whole frame object including its `type` member,
  compared against the decoded value, never a retyped fixture copy); the next state's
  event queue equals the same single event; `replies == []`; no completion, stale, or
  uncorrelated event is fabricated.
- **Why:** A tier-3 event reaches the caller as one typed event carrying the engine's
  envelope unchanged — pattern match without parsing raw JSON.

### SS38 — A `retry_fallback_applied` frame passes through as one typed event

- **Actor:** A session caller stepping a decoded frame through the public
  `Session.step` on `SessionDriverState.new`.
- **Boundary:** The returned `SessionStep.events`, with `SessionStep.replies` and the
  next state's event queue as absence/ordering assertions.
- **Given:** One-line fixture `event_retry_fallback_applied.jsonl`,
  `{"type":"retry_fallback_applied","attempt":1}`.
- **When:** The line's bytes are decoded with `decodeFrame defaultMaxFrameBytes`,
  yielding `.unknown_frame raw`, and the decoded frame is stepped through
  `Session.step` on `SessionDriverState.new`.
- **Then:** The step's events equal exactly
  `[.tier3Event .retryFallbackApplied raw]` by full operand equality — the kind
  operand is the literal `.retryFallbackApplied` constructor, the frame's `type`
  member equals `some (.str "retry_fallback_applied")`, and the payload operand equals
  the decoded frame's own `raw` (the whole frame object including its `type` member,
  compared against the decoded value, never a retyped fixture copy); the next state's
  event queue equals the same single event; `replies == []`; no completion, stale, or
  uncorrelated event is fabricated.
- **Why:** A tier-3 event reaches the caller as one typed event carrying the engine's
  envelope unchanged — pattern match without parsing raw JSON.

### SS39 — A `retry_fallback_succeeded` frame passes through as one typed event

- **Actor:** A session caller stepping a decoded frame through the public
  `Session.step` on `SessionDriverState.new`.
- **Boundary:** The returned `SessionStep.events`, with `SessionStep.replies` and the
  next state's event queue as absence/ordering assertions.
- **Given:** One-line fixture `event_retry_fallback_succeeded.jsonl`,
  `{"type":"retry_fallback_succeeded","attempt":2}`.
- **When:** The line's bytes are decoded with `decodeFrame defaultMaxFrameBytes`,
  yielding `.unknown_frame raw`, and the decoded frame is stepped through
  `Session.step` on `SessionDriverState.new`.
- **Then:** The step's events equal exactly
  `[.tier3Event .retryFallbackSucceeded raw]` by full operand equality — the kind
  operand is the literal `.retryFallbackSucceeded` constructor, the frame's `type`
  member equals `some (.str "retry_fallback_succeeded")`, and the payload operand
  equals the decoded frame's own `raw` (the whole frame object including its `type`
  member, compared against the decoded value, never a retyped fixture copy); the next
  state's event queue equals the same single event; `replies == []`; no completion,
  stale, or uncorrelated event is fabricated.
- **Why:** A tier-3 event reaches the caller as one typed event carrying the engine's
  envelope unchanged — pattern match without parsing raw JSON.

### SS40 — An `auto_retry_start` frame passes through as one typed event

- **Actor:** A session caller stepping a decoded frame through the public
  `Session.step` on `SessionDriverState.new`.
- **Boundary:** The returned `SessionStep.events`, with `SessionStep.replies` and the
  next state's event queue as absence/ordering assertions.
- **Given:** One-line fixture `event_auto_retry_start.jsonl`,
  `{"type":"auto_retry_start","attempt":1,"delayMs":500}`.
- **When:** The line's bytes are decoded with `decodeFrame defaultMaxFrameBytes`,
  yielding `.unknown_frame raw`, and the decoded frame is stepped through
  `Session.step` on `SessionDriverState.new`.
- **Then:** The step's events equal exactly `[.tier3Event .autoRetryStart raw]` by
  full operand equality — the kind operand is the literal `.autoRetryStart`
  constructor, the frame's `type` member equals `some (.str "auto_retry_start")`, and
  the payload operand equals the decoded frame's own `raw` (the whole frame object
  including its `type` member, compared against the decoded value, never a retyped
  fixture copy); the next state's event queue equals the same single event;
  `replies == []`; no completion, stale, or uncorrelated event is fabricated.
- **Why:** A tier-3 event reaches the caller as one typed event carrying the engine's
  envelope unchanged — pattern match without parsing raw JSON.

### SS41 — An `auto_retry_end` frame passes through as one typed event

- **Actor:** A session caller stepping a decoded frame through the public
  `Session.step` on `SessionDriverState.new`.
- **Boundary:** The returned `SessionStep.events`, with `SessionStep.replies` and the
  next state's event queue as absence/ordering assertions.
- **Given:** One-line fixture `event_auto_retry_end.jsonl`,
  `{"type":"auto_retry_end","attempt":1}`.
- **When:** The line's bytes are decoded with `decodeFrame defaultMaxFrameBytes`,
  yielding `.unknown_frame raw`, and the decoded frame is stepped through
  `Session.step` on `SessionDriverState.new`.
- **Then:** The step's events equal exactly `[.tier3Event .autoRetryEnd raw]` by full
  operand equality — the kind operand is the literal `.autoRetryEnd` constructor, the
  frame's `type` member equals `some (.str "auto_retry_end")`, and the payload operand
  equals the decoded frame's own `raw` (the whole frame object including its `type`
  member, compared against the decoded value, never a retyped fixture copy); the next
  state's event queue equals the same single event; `replies == []`; no completion,
  stale, or uncorrelated event is fabricated.
- **Why:** A tier-3 event reaches the caller as one typed event carrying the engine's
  envelope unchanged — pattern match without parsing raw JSON.

### SS42 — An `extension_ui_request` frame passes through as one typed event

- **Actor:** A session caller stepping a decoded frame through the public
  `Session.step` on `SessionDriverState.new`.
- **Boundary:** The returned `SessionStep.events`, with `SessionStep.replies` and the
  next state's event queue as absence/ordering assertions.
- **Given:** One-line fixture `event_extension_ui_request.jsonl`,
  `{"type":"extension_ui_request","requestId":"req-1","title":"Choose a provider"}`.
- **When:** The line's bytes are decoded with `decodeFrame defaultMaxFrameBytes`,
  yielding `.unknown_frame raw`, and the decoded frame is stepped through
  `Session.step` on `SessionDriverState.new`.
- **Then:** The step's events equal exactly `[.tier3Event .extensionUiRequest raw]`
  by full operand equality — the kind operand is the literal `.extensionUiRequest`
  constructor, the frame's `type` member equals `some (.str "extension_ui_request")`,
  and the payload operand equals the decoded frame's own `raw` (the whole frame object
  including its `type` member, compared against the decoded value, never a retyped
  fixture copy); the next state's event queue equals the same single event;
  `replies == []`; no completion, stale, or uncorrelated event is fabricated.
- **Why:** A tier-3 event reaches the caller as one typed event carrying the engine's
  envelope unchanged — pattern match without parsing raw JSON.

### SS43 — Unknown kinds append no event

- **Actor:** A session caller stepping decoded frames through the public
  `Session.step` on `SessionDriverState.new`.
- **Boundary:** The returned `SessionStep.events`, with `SessionStep.replies` and the
  next state's event queue as absence assertions.
- **Given:** One-line fixture `event_unknown_kind.jsonl` (`type` `quantum_sync`), and,
  additionally, a non-object unknown frame constructed in Lean,
  `Frame.unknown_frame (.str "hello")`.
- **When:** Each is stepped through `Session.step` on `SessionDriverState.new`.
- **Then:** Each step yields `events == []`, `replies == []`, and a next state whose
  event queue stays empty — a genuinely unknown kind appends no event; the existing
  envelope (no engine outcome, hence no session event) catches what the observer does
  not name.
- **Why:** The pass-through lifts only the seven named kinds; genuinely unknown kinds
  keep the existing envelope.

Affirmative control in the same run: SS36's named-kind fixture produces exactly one
`.tier3Event` event through the same step path and the same assertion helper, so the
absence asserted here is a detected absence, not a detector that matches nothing.

## Decision record — session attach (SS44)

- **Reachability: `new surface`.** Base observation at revision
  `0aaacf56aac0a035a7549ff6ef8a46941e55998c` (the item base, clean HEAD; extracted with
  `git archive 0aaacf56aac0a035a7549ff6ef8a46941e55998c | tar -x -C <fresh temporary directory
  outside the repository>`): the attach boundary is absent under any name — a detector scanning
  that tree's `OmpRpc/Session.lean` for `Session.attach`, `attachNegotiateLoop`, `attachBindLoop`,
  `attachSessionUnknown`, `submissionFinished`, and `bindVerified` finds no match, and the module
  ends at `Session.teardown`. Equivalent-exposure check, named: `Session.handshake` at that
  revision takes no caller state and starts from `SessionDriverState.new`, and `Session.send`,
  `Session.pump`, and `Session.teardown` take no spawn step, so no public entry spawns a child
  against a caller-provided rehydrated state — the attach boundary is genuinely absent, not renamed.
  Affirmative control for the same detector: it finds `Session.handshake`, `Session.send`,
  `Session.pump`, `Session.teardown`, `handshakeLoop`, and `drainToEof` at that revision. No cut is
  constructed: the contract runs green against the current tree bytes.
- **Mock shape (extends the driver mock):** the scripted fake child serves the attach script from
  the `IO.Ref ScriptState` through `HookInterface` entries — spawn ok; ready bytes; two writes;
  negotiate response id "3"; open_session response id "4"; then the pump leg reads the steer
  response id "2". The rehydrated state is built inside the same `runScript` program by
  `handshakeM` and `sendM` (negotiate id "1" correlated; `.steer` id "2" in flight; `nextId` 3) —
  a previous driver's state, never a hand-built record. Recorded actions carry exact write bytes
  and armed budgets; an exhausted script is a loud setup failure. No real child, network, model, or
  clock.
- **Relational assertions (extends the driver forms):** the action log asserts exact order and
  exact write bytes, binding each of attach's exactly two writes — the negotiate reply under id "3"
  and the `open_session` bind under id "4" — to its full frame and log position; the returned state
  asserts the rehydrated registry, pending tables, stretch flag, negotiated flag, `nextId`, and
  empty `parseErrors` exactly, with the bind entry appended and the steer entry still awaiting —
  the engine-generated negotiate reply never enters the driver registry (only `Session.submit`
  appends, the handshake semantics SS11 pin); its completion is pinned through
  `engine.pendingCommands` consumption and the counted predicate `completedCount "3" == 1`;
  completion counts are counted predicates per id (each of "2", "3", "4" exactly
  once), and the pump leg asserts its exact event list; the steer frame appears in no attach write,
  pinning "resumes without re-submitting in-flight work" at the wire.
- **Repository paths:** subject `OmpRpc/Session.lean` (the attach section); check source, record,
  fixtures, runner, and package files as the first record section lists; three fixtures added
  (`response_negotiate_protocol_3.jsonl`, `response_open_session_4.jsonl`,
  `response_steer_2.jsonl`; 54 total).

- New fixtures (exact bytes):
  - `response_negotiate_protocol_3.jsonl`:
    `{"id":"3","type":"response","command":"negotiate_protocol","success":true,"data":{"protocolVersion":2}}`
  - `response_open_session_4.jsonl`:
    `{"id":"4","type":"response","command":"open_session","success":true,"data":{"cancelled":false,"resumed":true,"sessionId":"sess-1"}}`
  - `response_steer_2.jsonl`:
    `{"id":"2","type":"response","command":"steer","success":true}`
- **Focused command (runs SS1–SS44 in one suite):** `nix develop "path:$PWD" -c bash
  tests/session/run.sh` from the worktree root; exits nonzero on any mismatch.
- **Negotiation ruling:** the rehydrated engine copy has its `negotiated` flag cleared before
  intake, so the fresh child's `ready` frame re-runs the ready/negotiate handshake against the
  preserved pending tables — `handleReady` re-advertises the frame limits and bash capability,
  resets the chunk assembler, and registers the negotiate reply under the next minted id ("3").
  Because `negotiated` flips true on the ready frame itself, attach's negotiate loop exits before
  the negotiate response arrives; the bind is submitted and written immediately after the negotiate
  reply, and both responses are consumed inside the bind read-loop, which exits only when the
  bind's own correlation id ("4") is finished. The negotiate completion inside the bind loop is
  accepted exactly once — correlation is id-owned and emission-order independent (SS2 semantics).
  Attach writes exactly two frames: the negotiate reply and the bind frame.

### SS44 — Attach binds a rehydrated state to a fresh child and resumes without re-submission

- **Actor:** a session caller driving `Session.attach` and `Session.pump` from `session_check`
  over the scripted `HookInterface` entries driven through the machine runner.
- **Boundary:** `Session.attach` on the public driver surface; the recorded hook-action log, the
  returned driver state, and the pump result are the external boundary the scenario observes.
- **Given:** a rehydrated state built by driving real machines: `handshakeM` over spawn ok → ready
  → write → negotiate response id "1", then `sendM` `.steer { message := "go", images := none }`
  (id "2" written and registered awaiting, `nextId` 3). Fresh child script continues on the same
  ref: spawn ok; read none → `ready_v2_capability`; write ok; write ok; read none →
  `response_negotiate_protocol_3`; read none → `response_open_session_4` (`sessionId` "sess-1").
- **When:** `Session.attach` over the scripted hooks with session id "sess-1", then one `pumpM`
  with the script extended by read none → `response_steer_2`.
- **Then:** `.ok state` where `engine.negotiated` is true, `submissions` is exactly
  `[("2", { command := "steer", status := .awaiting }), ("4", { command := "open_session",
  status := .finished })]` — the engine-generated negotiate reply is never registered in the
  driver registry (only `Session.submit` appends; the handshake semantics SS11 pin), and the
  negotiate completion is pinned through `engine.pendingCommands` consumption and
  `completedCount "3" == 1` —
  `engine.pendingCommands` is exactly `[("2", "steer")]`, `engine.pendingPrompts` is empty,
  `stretchOpen` is false, `engine.nextId` is 5, `parseErrors` is empty; the attach-stage action log
  is exactly spawn; readChunk none; write `String.toUTF8 (encodeFrame (.negotiate_protocol (some
  "3") { protocolVersion := 2 }) ++ "\n")`; write `String.toUTF8 (encodeFrame (.open_session (some
  "4") { sessionDir := none, sessionId := some "sess-1", provider := none, modelId := none })
  ++ "\n")`; readChunk none; readChunk none — two writes total, the steer frame among none of them;
  the pump result is exactly `.line [.completed "2" "steer" <decoded steer frame>] []` and the
  accumulated queue counts `completedCount "3"`, `completedCount "4"`, and `completedCount "2"`
  all exactly 1, with the steer registry entry now `finished`.
- **Why:** attach binds a rehydrated state to a freshly spawned child under the requested session
  id — renegotiating over the preserved tables, verifying the bind against the decoded
  `openSession` payload's session id, disturbing no in-flight bookkeeping — and the session's
  in-flight work completes exactly once on the resumed stream without ever being re-sent.

## Decision record — attach typed refusal (SS45)

- **Reachability: `new surface`.** Base observation at revision
  `0aaacf56aac0a035a7549ff6ef8a46941e55998c` (the item base, shared with the SS44 record's probe):
  the attach boundary is absent under any name — the detector over `Session.attach`,
  `attachNegotiateLoop`, `attachBindLoop`, `attachSessionUnknown`, `submissionFinished`, and
  `bindVerified` finds no match in `OmpRpc/Session.lean`, and the equivalent-exposure check shows
  no public entry spawns a child against a caller-provided rehydrated state (`Session.handshake`
  takes no caller state; `Session.send`, `Session.pump`, `Session.teardown` take no spawn step).
  The typed-refusal boundary for a child that never saw the session id is therefore genuinely
  absent, not renamed; the brief's "red at base" wording for this evidence bullet is superseded by
  the record's `new surface` classification — an assertion red is unreachable where the boundary
  itself is absent, and a compile failure is not a red. Affirmative control: SS44 green on the
  final bytes — the same harness and rehydrated state shape reach the bind-verification boundary
  and pass on its success arm. No cut is constructed: the contract runs green against the current
  tree bytes.
- **Mock shape (extends the driver mock):** identical substrate to SS44 — the rehydrated state is
  built inside the same `runScript` program by `handshakeM` and `sendM` (negotiate id "1"
  correlated; `.steer` id "2" in flight; `nextId` 3); the fresh child's script serves ready, the
  negotiate response id "3", and an `open_session` response id "4" whose payload reports session id
  `"other"` instead of the requested `"sess-1"`. No real child, network, model, or clock.
- **Relational assertions (extends the driver forms):** the refusal asserts the exact typed
  constructor with its operand bound — `.attachSessionUnknown "sess-1"`, naming the requested
  session id the caller chose, not the `"other"` id the child reported, and no other constructor;
  the error arm carries no driver state; the action log asserts exact order and exact write bytes
  across the rehydration leg and the attach stage, terminating at the read that carried the
  wrong-session response — no closeStdin, terminate, or further read runs after the refusal; the
  attach stage writes exactly the negotiate reply and the bind frame, binding the refusal path to
  the same write discipline SS44 pins.
- **Fence (no scenario pins it):** a bind response reporting failure (`success:false`) or a
  success payload outside the `openSession` family reaches the same `bindVerified` rule and raises
  the same constructor through the same code path; SS45 pins the refusal class through the
  wrong-sessionId case only.
- **Repository paths:** subject `OmpRpc/Session.lean` (the attach verification branch, unchanged
  since the attach slice); check source, record, fixtures, runner, and package files as the first
  record section lists; one fixture added (`response_open_session_4_other.jsonl`; 55 total).
- **Focused command (runs SS1–SS45 in one suite):** `nix develop "path:$PWD" -c bash
  tests/session/run.sh` from the worktree root; exits nonzero on any mismatch.

### SS45 — Attach onto a child without the session id refuses typed

- **Actor:** a session caller driving `Session.attach` from `session_check` over the scripted
  `HookInterface` entries driven through the machine runner.
- **Boundary:** `Session.attach`'s bind-verification raise path on the public driver surface; the
  typed error value and the recorded hook-action log are the external boundary the scenario
  observes.
- **Given:** the same rehydrated state shape as SS44 — `handshakeM` then `sendM` `.steer
  { message := "go", images := none }` (id "2" awaiting, `nextId` 3); fresh child script: spawn
  ok; read none → `ready_v2_capability`; write ok; write ok; read none →
  `response_negotiate_protocol_3`; read none → `response_open_session_4_other` (success, payload
  `sessionId` `"other"`).
- **When:** `Session.attach` over the scripted hooks with session id `"sess-1"`.
- **Then:** `.error (.attachSessionUnknown "sess-1")` — the constructor exact and its payload the
  requested session id, never the child's reported id; no driver state returned; the full action
  log is exactly spawn; readChunk none; write negotiate id "1" bytes; readChunk none; write steer id
  "2" bytes; spawn; readChunk none; write negotiate id "3" bytes; write bind id "4" bytes; readChunk
  none; readChunk none — the log ends at the read that carried the refusal, with no closeStdin, no
  terminate, and no further hook.
- **Why:** a child that has never seen the session id cannot be bound silently: the bind
  verification compares the decoded `openSession` payload's session id against the requested id
  and raises the typed refusal naming that requested id, stopping every hook at the frame that
  carried the mismatch.

## Decision record — teardown after attach (SS46)

- **Reachability: `new surface`.** Base observation at revision
  `0aaacf56aac0a035a7549ff6ef8a46941e55998c` (the item base, shared with the SS44/SS45 records'
  probe): the attach-then-teardown composite boundary is absent under any name — the detector over
  the attach identifiers finds no match in `OmpRpc/Session.lean`, and the equivalent-exposure check
  shows no public entry spawns a child against a caller-provided rehydrated state, so no route
  reaches `Session.teardown` through attach. Teardown itself exists at that revision and is pinned
  by SS17–SS22 over hand-driven states; what is absent is the sequence — teardown governed by
  stretch bookkeeping inherited through a rehydrated attach. Affirmative control: SS44 green on
  the final bytes (the harness reaches attach on the same rehydrated-shape state) and SS17–SS22
  green unmodified (the guard and settle semantics the sequence reuses are already pinned) —
  together they show the detector reaches both halves the scenario composes. No cut is
  constructed: the contract runs green against the current tree bytes.
- **Mock shape (extends the driver mock):** one `runScript` program chains real machines over one
  script ref: `handshakeM`; `sendM .prompt` (id "2" opens the stretch, openers `["2"]`, engine
  settled flag re-armed false); `pumpM` → `response_prompt_ack_2` (prompt accepted, still awaiting
  its terminal result); `attachM "sess-1"` over the fresh child (ready, negotiate response id "3",
  `open_session` response id "4" reporting `"sess-1"`); the refused teardown; `pumpM` →
  `prompt_result_settled_2`; the successful teardown (closeStdin, one armed read at `some budget`
  returning EOF, terminate); the refused post-teardown send. Reuses six existing fixtures; adds
  none. No real child, network, model, or clock.
- **Relational assertions (extends the driver forms):** the inherited stretch bookkeeping is
  asserted per stage against its own field values (`stretchOpen`, `stretchOpeners`, `engine.settled`,
  `engine.pendingPrompts`) — through the attach unchanged, closed only by the settle; the
  mid-stretch refusal asserts the exact typed constructor, an action log identical to the pre-call
  log (zero hooks), and every bookkeeping field unchanged; the settle stage asserts its exact
  event list `[.promptCompleted "2" (.result true .completed none), .settled]` beside
  session-wide counted predicates (`settledCount == 1`, `promptCompletedCount "2" == 1`); the
  successful teardown asserts the exact closeStdin → armed-read (`some budget`) → terminate-once
  log with counted exactly-once predicates and `tornDown == true`; the post-teardown refusal
  asserts `submissionAfterTeardown` with the log unchanged by it.
- **Repository paths:** subject `OmpRpc/Session.lean` (the sequence composes the attach slice and
  the unchanged teardown; no production change); check source, record, fixtures, runner, and
  package files as the first record section lists; no fixtures added by SS46 (55 total after the
  SS45 fixture).
- **Focused command (runs SS1–SS46 in one suite):** `nix develop "path:$PWD" -c bash
  tests/session/run.sh` from the worktree root; exits nonzero on any mismatch.
- **Settlement ruling (inherited, restated for the attached state):** the stretch closes at the
  first settle — the `prompt_result` with `sessionSettled: true` for the inherited prompt id is
  the final settle under omp deferred settlement, exactly as SS14/SS18/SS26 pin for fresh
  sessions; attach neither closes nor re-arms the inherited stretch, and teardown obeys the same
  open-stretch gate it always did. The attached session tears down no differently than a fresh
  one once its inherited work settles.

### SS46 — Teardown after attach obeys the final-settle guard

- **Actor:** a session caller driving `Session.attach`, `Session.pump`, and `Session.teardown`
  from `session_check` over the scripted `HookInterface` entries driven through the machine
  runner.
- **Boundary:** the teardown-after-attach sequence on the public driver surface; the typed
  refusals, the returned states' stretch and teardown fields, and the recorded hook-action log are
  the external boundary the scenario observes.
- **Given:** a rehydrated mid-prompt state built by real machines — `handshakeM` (negotiate id
  "1"); `sendM .prompt { message := "work", images := none, streamingBehavior := none }` (id "2",
  stretch open, openers `["2"]`, `engine.settled` re-armed false); `pumpM` →
  `response_prompt_ack_2` (accepted, awaiting its `prompt_result`); then `attachM "sess-1"` over
  the fresh child (spawn ok; ready; write negotiate id "3"; write bind id "4"; read
  `response_negotiate_protocol_3`; read `response_open_session_4`).
- **When:** four stages over the attached state: `teardownM budget` while the stretch is open;
  `pumpM` → `prompt_result_settled_2`; `teardownM budget` with the armed budget; `sendM .abort`.
- **Then:** the first stage is exactly `.error .teardownWithOpenStretch` with the action log
  unchanged (zero hooks) and every bookkeeping field unchanged; before it, attach returned
  `.ok` with `stretchOpen == true`, `stretchOpeners == ["2"]`, `engine.settled == false`,
  `engine.pendingPrompts == [("2", .awaitingResult)]` (inherited, untouched); the settle stage's
  pump result is exactly `.line [.promptCompleted "2" (.result true .completed none), .settled] []`
  with `settledCount == 1`, `promptCompletedCount "2" == 1`, `stretchOpen == false`,
  `stretchOpeners == []`; the second teardown succeeds — closeStdin exactly once, one armed read
  at `some budget` reaching EOF, terminate exactly once, `tornDown == true`; the final send is
  exactly `.error .submissionAfterTeardown` with the log unchanged by it.
- **Why:** an attached session is governed by the same final-settle guard as a fresh one: the
  inherited stretch keeps teardown refused until the inherited work settles, the settle closes it
  through the existing CV/SS semantics unchanged, and teardown then drains and terminates exactly
  as SS18/SS20 pin — attach adds no new teardown rule.

## Decision record — state snapshot and restore (SS47)

- **Reachability: `new surface`.** Base observation at revision
  `0aaacf56aac0a035a7549ff6ef8a46941e55998c` (the item base, extracted with
  `git archive 0aaacf56aac0a035a7549ff6ef8a46941e55998c | tar -x -C <fresh temporary directory
  outside the repository>`): the rehydration-serialization boundary is absent under any name — a
  detector scanning that tree for `Session.snapshot`, `Session.restore`,
  `AssistantMessageAssembly.ofMessage`, `AssistantMessageAccumulator.snapshot`, and
  `snapshotShapeError` finds no match, and no code at the base serializes or reconstructs a
  driver state. Equivalent-exposure check, named: `OmpRpc/Wire.lean` at the base carries only the
  public `encodeFrame`/`decodeFrame` pair and private frame/message codecs — they encode frames
  and messages, never a `SessionDriverState`; the accumulator's public surface
  (`apply`/`assemble?`/`forget`/`new`) serializes nothing. Affirmative control for the same
  detector: it finds `encodeFrame`, `decodeFrame`, `AssistantMessageAccumulator.apply`,
  `AssistantMessageAccumulator.assemble?`, `AssistantMessageAccumulator.forget`,
  `AssistantMessageAccumulator.new`, `ChunkAssembler.new`, and the public
  `ChunkAssembler.maxReassembledBytes` field at that revision — the exact vocabulary the snapshot
  surface composes. No cut is constructed: the contract runs green against the current tree bytes.
- **Mock shape (pure data; no hooks):** the mid-flight state is built by driving the real pure
  core — `Session.step` over the `ready` fixture, `Session.submit` of a `.prompt` (id "2", opening
  a settlement stretch with openers `["2"]`), then inline-constructed `message_start` and
  `message_update` frames (the SS28–SS29 streaming convention) advancing an in-flight assembly for
  `messageId` `"msg-1"`, so the queued event list is non-empty. No real child, network, model, or
  clock; no `ScriptM` substrate.
- **Relational assertions (extends the pure-core forms):** the round-trip binds both directions
  through public values — the per-entry form (the restored accumulator's
  public snapshot equals the original entry list `[(messageId, assembled)]` with
  `assemble?`-equal messages, messageId and assembled message each bound) AND the full-state BEq
  round-trip (`restore (snapshot st) == .ok { st with events := [], parseErrors := [] }`, every
  serialized field carried at once including a nonempty framing state with its queued
  lines, partial-line chunk boundaries and buffered count, contiguous `contentIndex`
  construction); ephemeral emptiness
  is asserted against a non-empty source queue; a malformed snapshot (missing field; embedded
  frame decoding to a non-assistant payload) refuses with an error naming the `"session snapshot"`
  context; and the documented non-contiguous caveat is pinned as observable behavior — a
  `contentIndex`-1-only assembly restores `assemble?`-equal but not BEq-equal (blocks renumber
  from zero on the `.done` rebuild).
- **Snapshot fence (restated):** a snapshot is valid only between complete intakes — the chunk
  assembler must be idle, because the snapshot records only its public reassembly cap
  (`ChunkAssembler.pending` is private); restore resets the assembler idle at the recorded cap.
  `SessionDriverState.framing` is serialized in the `framing` field as hex-encoded ready
  lines (stream order), hex-encoded partial-line chunks (newest-first) and the buffered
  byte count, and restores with identical line queue, chunk boundaries and count.
  `events` and `parseErrors` are ephemeral and restore empty.
- **Repository paths:** subject `OmpRpc/Message.lean` (the granted pair) and `OmpRpc/Session.lean`
  (the snapshot/restore section); check source, record, fixtures, runner, and package files as the
  first record section lists; no fixtures added by SS47 (55 total; the `ready` frame reuses the
  existing fixture, message frames are inline per SS28–SS29).
- **Focused command (runs SS1–SS47 in one suite):** `nix develop "path:$PWD" -c bash
  tests/session/run.sh` from the worktree root; exits nonzero on any mismatch.

### SS47 — Snapshot serializes a mid-flight state and restore reconstitutes it

- **Actor:** a session caller driving the pure `Session.submit`/`Session.step` core and the pure
  `Session.snapshot`/`Session.restore` pair from `session_check`; no hooks are involved.
- **Boundary:** `Session.snapshot` and `Session.restore` on the public surface of `OmpRpc.Session`;
  the JSON object and the restored state are the external boundary the scenario observes.
- **Given:** a mid-flight state built by real entry points: `Session.step` over the
  `ready_v2_capability` fixture (negotiated, `nextId` 2); `Session.submit .prompt { message :=
  "work", images := none, streamingBehavior := none }` (id "2"; stretch open, openers `["2"]`,
  `pendingPrompts [("2", .awaitingResult)]`, `pendingCommands [("2", "prompt")]`, `nextId` 3);
  `Session.step` of an inline `message_start` seeding the assembly for `"msg-1"` and an inline
  `message_update` (`textStart` contentIndex 0, `textDelta` 0) advancing it — the state's queued
  events are non-empty. A second construction varies only the assembly's `contentIndex` to 1 for
  the caveat assertion. A third construction carries framing state with queued ready lines
  `["head", "line"]` and partial-line chunks `["tail", "par"]` newest first
  (`buffered := 7`).
- **When:** `Session.snapshot` of both states; `Session.restore` of each JSON object, of a
  field-removed tamper, and of a tampered `messageAssemblies` entry whose embedded frame decodes
  to a non-assistant payload.
- **Then:** each restore of an honest snapshot is `.ok restored` where the restored accumulator's
  public snapshot equals the original's entry list with `assemble?`-equal messages;
  `restored == { original with events := [], parseErrors := [] }` by BEq for the contiguous
  construction; the restored event queue and parse errors are empty while the original's are not;
  both tampered snapshots restore to `.error` with messages carrying the `"session snapshot"`
  context; the framed construction's restored `framing` equals the original ready lines,
  partial-line chunks and buffered count and restores BEq-equal to its projected original;
  the contentIndex-1 construction
  restores `assemble?`-equal per entry but is not BEq equal to its projected original.
- **Why:** the rehydratable fields of a mid-flight driver state — pending tables, registry,
  stretch bookkeeping, teardown flag, engine limits and flags, the in-flight message assemblies —
  survive a serialize/restore round-trip faithfully enough to BEq, the ephemeral queues reset, a
  malformed snapshot refuses instead of defaulting, and the one honest divergence (block
  renumbering for non-contiguous streams) is exactly the documented caveat, not a hidden loss.

## Decision record amendment — snapshot decode limit (SS47b)

- **Amended behavior:** `Session.restore` decodes each embedded `message_end` frame under the
  snapshot's own recorded `maxFrameBytes` frame limit instead of the default 1 MiB limit. No
  field-order change: `maxFrameBytes` is the first field `restore` deserializes, before
  `messageAssemblies`.
- **Why the amendment:** a child advertising a frame limit above 1 MiB makes larger mid-flight
  assemblies legitimately reachable — the engine honors any advertised limit — so a
  legitimately-held state failed to rehydrate, with the hardcoded decode cap refusing it typed
  (`WireError.frameTooLarge` inside the `"session snapshot"` error) and the failure documented
  nowhere. The round-trip outcome now holds for every limit the driver honored live.
- **Reachability: `red`.** Nominated pre-fix revision: the commit before the fix landed
  (`2dea8d24f4a10a8bece6c562432681bf77b8689b`). The scenario's assertion group fails there with
  exactly that typed refusal against a state the driver legitimately holds under the advertised
  limit; the same scenario bytes are pinned green on the fixed tree. Reconstruction ran in an
  isolated `git archive` copy of the pre-fix revision; scenario bytes are identical between the
  red and green runs.

### SS47b — An assembly held under the advertised limit rehydrates

- **Actor:** a session caller driving `Session.snapshot` and `Session.restore` from
  `session_check` over the pure core, with no hooks.
- **Boundary:** `Session.restore`'s embedded-frame decode limit on the public driver surface; the
  restored state and the refusal message are the external boundary the scenario observes.
- **Given:** a mid-flight state built by real machines over an inline `ready` frame advertising
  `maxFrameBytes := 2097152` (asserted onto the built state), then a prompt submission and inline
  streaming frames advancing an in-flight assembly whose text is 1100000 bytes of `'a'` characters
  (built with `String.ofList (List.replicate 1100000 'a')`, asserted `> defaultMaxFrameBytes`) and
  whose encoded `message_end` frame is 1100376 bytes, so the assembly exceeds the default limit
  while sitting under the advertised one; the queued event list is non-empty.
- **When:** `Session.snapshot` of the state, then `Session.restore` of the JSON object.
- **Then:** `.ok restored` where the restored accumulator's public snapshot equals the original's
  entry list with `assemble?`-equal messages, and
  `restored == { original with events := [], parseErrors := [] }` by BEq; both error paths are
  explicit failing assertions.
- **Why:** the decode limit a snapshot obeys is the limit the session itself advertised — a
  state the driver legitimately holds always rehydrates, not only one assembled under the
  default limit.

## Decision record — attach precondition discipline (SS48)

- **Reachability: `red`.** The pre-fix revision is
  `2dea8d24f4a10a8bece6c562432681bf77b8689b`, the commit immediately before the guard landed.
  The boundary — `Session.attach` over the public surface — exists at that revision, but the
  precondition guard does not exist under any name: attach runs real hooks (spawn; readLine none
  for the ready frame; write of the negotiate reply) and only then fails typed mid-machine with
  `submissionAfterTeardown`, leaking the spawned child. Expected failure: the scenario's exact
  action-log assertion (`current.log == []`) fails at the pre-fix revision because hooks ran —
  that failing observation is the red; the typed-constructor assertion alone passes pre-fix (the
  same constructor surfaces mid-machine) and is necessary but not sufficient. Reconstruction:
  `git archive <pre-fix revision> | tar -x -C <fresh temporary directory outside the
  repository>`, run the scenario there, capture the log-equality failure; then the same scenario
  bytes green on the fixed tree, pinned green on the final bytes. The scenario's script is
  provisioned for the pre-fix path (spawn ok; read ready; write ok) so the pre-fix run executes
  real hooks; post-fix the guard refuses before any hook and the script goes unused (unused
  pending entries are not a setup failure — the harness fails loudly only on a hook call with no
  scripted entry).
- **Ruling (what the fix implements):** attach joins the library's precondition-guard discipline:
  a torn-down state refuses typed (`submissionAfterTeardown` — attach is a submission path) with
  zero hooks before any spawn, mirroring `teardown`'s zero-hook refusals (SS17/SS19). Without it,
  attach over a torn-down state leaks the spawned child after real side effects.
- **Mock shape (extends the driver mock):** the torn-down state is built inside the same
  `runScript` program by real machines — `handshakeM`; `sendM .get_state` (id "2"); `pumpM` →
  `response_get_state_2`; `teardownM budget` (closeStdin; one armed read at `some budget` → EOF;
  terminate; `tornDown := true`) — never hand-built. The attach attempt runs over a fresh script
  provisioned spawn/read/write. All existing fixtures; none new. No real child, network, model,
  or clock.
- **Relational assertions (extends the driver forms):** the refusal asserts the exact typed
  constructor (`.submissionAfterTeardown`) beside the whole-log assertion `log == []` with
  `closeStdinCount == 0` and `terminateCount == 0` — binding "no hook runs" to the full log, the
  assertion that carries the red; the error arm is matched exclusively (an `.ok` arm is an
  explicit failing assertion); the same torn-down state refuses a plain `sendM .abort` with the
  same constructor as the control proving the state really is torn down before attach runs.
- **Repository paths:** subject `OmpRpc/Session.lean` (the attach precondition guard); check
  source, record, fixtures, runner, and package files as the first record section lists; no
  fixtures added (55 total stays).
- **Focused command (runs SS1–SS48 in one suite):** `nix develop "path:$PWD" -c bash
  tests/session/run.sh` from the worktree root; exits nonzero on any mismatch.

### SS48 — Attach refuses a torn-down state before any hook

- **Actor:** a session caller driving `Session.attach` from `session_check` over the scripted
  `HookInterface` entries driven through the machine runner.
- **Boundary:** `Session.attach`'s precondition discipline on the public driver surface; the typed
  refusal and the recorded hook-action log are the external boundary the scenario observes.
- **Given:** a torn-down state built by real machines — handshake (negotiate id "1"); `sendM
  .get_state` (id "2"); `pumpM` → `response_get_state_2`; `teardownM budget` succeeding with
  `tornDown := true` — then a fresh script provisioned spawn ok; read ready; write ok, as if the
  child were cooperative.
- **When:** `Session.attach` over the scripted hooks with session id `"sess-1"` on the torn-down
  state.
- **Then:** exactly `.error .submissionAfterTeardown` — the constructor the submission path owns —
  with the action log exactly empty, `closeStdinCount == 0`, `terminateCount == 0`, and no driver
  state returned; the control `sendM .abort` on the same state refuses with the same constructor.
- **Why:** a torn-down session is closed to every submission path, including attach: the refusal
  is typed, precondition-guarded, and hook-free, so no child is ever spawned against a session
  that has already torn down — the same discipline `teardown` has always obeyed.

## Decision record — prompt completion awaiting (SS49)

- **Reachability: `new surface`.** Base observation at revision
  `0c2b3a9741703b853242227c03474ae6d6421c14` (the pinned item base): the await-completion
  boundary is absent under any name — a detector scanning that revision's
  `OmpRpc/Session.lean` for `awaitCompletion`, `awaitEvent`, `awaitPromptSettlement`,
  `completionAlreadyFinished`, `promptStillAwaitingResult`, and `takeFirstMatch` finds no
  match, and the base `SessionError` declares no completion-refusal constructors.
  `tests/session/session-contract.md:1-8` at that revision lists the session public
  boundaries (`Session.submit`/`Session.step`, `Session.snapshot`/`Session.restore`,
  `Session.handshake`, `Session.send`, `Session.pump`, `Session.attach`, and
  `Session.teardown`) and no waiter. Equivalent-exposure check, named: `Session.step`
  (base `OmpRpc/Session.lean:1064`) processes one decoded frame and emits typed events and
  replies; `Session.pump` (base `OmpRpc/Session.lean:1164`) reads one line, decodes and
  steps it, writes replies, and exposes the step's events through `SessionPump`; and the
  bind-only `Session.attachBindLoop` (base `OmpRpc/Session.lean:1299`) reads unarmed lines
  and steps frames until `submissionFinished bindId state`, returning the whole
  `SessionDriverState` with its queued events left unconsumed. `attachBindLoop` waits only
  for `SubmissionRecord.finished`, and a prompt acknowledgement marks that record finished
  while `pendingPrompts` still awaits the terminal result, so it selects no queued event by
  caller predicate, awaits no correlation id's terminal completion, and awaits no prompt
  settlement. None of the three provides the driver-level ID-specific waiter that consumes
  one matching event from the queue or waits across incoming lines for a correlation id.
  Affirmative control for the same public-declaration/boundary detector: at that revision
  it finds `Session.submit` (`OmpRpc/Session.lean:816`), `Session.step` (`:1064`),
  `Session.handshake` (`:1134`), `Session.send` (`:1147`), `Session.pump` (`:1164`),
  `Session.attachBindLoop` (`:1299`), `Session.attach` (`:1349`), and `Session.teardown`
  (`:1225`). No pre-fix run is made: the base has no await-completion route to invoke, a
  failed compile or invocation is not a red, and no cut is staged; the approved contract
  is pinned and green on the final bytes.
- **Mock shape:** the existing scripted `HookInterface`/`runScript` harness and its
  IO-Ref-backed script state; existing fixtures `response_prompt_ack_1.jsonl` (prompt ack
  with `agentInvoked := true`) and `prompt_result_completed_1.jsonl`; no real child,
  network, model, clock, or new fixture.
- **Relational assertions (extends the driver forms):** the returned `SessionEvent` and
  raised `SessionError` are compared as typed constructors with their embedded correlation
  ids bound to the requested correlation id (also bound to the submitted prompt frame's id),
  never by rendered tokens alone; the hook-action log binds the second call's exactly-one
  scripted chunk read (`[.readChunk none]`) and the third call's zero additional reads (log
  unchanged), and no private helper or implementation field is pinned.
- **Repository paths:** subject `OmpRpc/Session.lean` (the await-completion combinators);
  check source, record, fixtures, runner, and package files as the first record section
  lists; no fixtures added (55 total stays).
- **Focused command (runs SS1–SS49 in one suite):** `nix develop "path:$PWD" -c bash
  tests/session/run.sh` from the worktree root; exits nonzero on any mismatch.

### SS49 — Prompt completion remains awaitable after its acknowledgement

- **Actor:** an RPC session caller using the public `OmpRpc.Session` API (`Session.submit`,
  `Session.step`, and `Session.awaitCompletion`) from `session_check` over the scripted
  `HookInterface` entries driven through the machine runner.
- **Boundary:** public `Session.awaitCompletion` over a submitted prompt's correlation id,
  driven by the existing scripted `HookInterface` harness; the returned typed event, the
  raised typed error, and the recorded hook-action log are the external boundary the
  scenario observes.
- **Given:** a fresh driver state; `Session.submit` of a prompt (id `"1"`) and `Session.step`
  of the existing successful prompt-ack fixture `response_prompt_ack_1.jsonl`
  (`agentInvoked := true`); one `Session.awaitCompletion "1"` call that consumes the
  queued `.completed "1" "prompt" ...` acknowledgement. The prompt's terminal result has not
  arrived yet; the scripted hook then supplies the existing `prompt_result_completed_1.jsonl`
  line.
- **When:** call `Session.awaitCompletion "1"` again, then, after consuming that result,
  call it a third time.
- **Then:** the second call returns exactly `.promptCompleted "1" (.result true .completed none)`
  for requested id `"1"` and reads exactly one scripted line; the third call raises exactly
  `.completionAlreadyFinished "1"` and performs no additional hook read. This pins both
  the live pending-prompt case and the terminal-consumed case. `awaitPromptSettlement` is a
  distinct boundary and is not exercised here.
- **Why:** a prompt acknowledgement finishes only the response submission record, not the
  prompt's terminal completion: `awaitCompletion` must keep waiting for the prompt's
  `prompt_result` after the ack was consumed, and once that terminal completion has been
  consumed the same id must refuse typed without reading another line.

## Decision record — driver event waits (SS50–SS53)

- **Reachability: `new surface` for each of SS50–SS53.** Base observation at revision
  `0c2b3a9741703b853242227c03474ae6d6421c14` (the pinned item base), with two named roles
  on the same public-declaration/boundary detector:
  - **Absence evidence:** the base `OmpRpc/Session.lean` contains no `awaitEvent`,
    `awaitCompletion`, or `awaitPromptSettlement` route under any name, and the base
    `tests/session/session-contract.md:1-8` lists only `submit`/`step`, snapshot/restore,
    handshake, send, pump, attach, and teardown — no waiter of any kind.
  - **Detector-validity control:** the same public-declaration/boundary inventory finds
    the existing routes at that revision — `Session.submit` (`OmpRpc/Session.lean:816`),
    `Session.step` (`:1064`), `Session.handshake` (`:1134`), `Session.send` (`:1147`),
    `Session.pump` (`:1164`), `Session.attachBindLoop` (`:1299`), `Session.attach`
    (`:1349`), and `Session.teardown` (`:1225`).
  - **Equivalent-exposure check, named:** `step` handles one frame and emits that frame's
    typed events; `pump` admits one line and returns that step's events; neither selects a
    queued event by predicate or waits across lines for one; `send` writes only and
    `teardown` drains to EOF; `attachBindLoop` (base `OmpRpc/Session.lean:1299`) is a
    bind-only read/step loop that returns the whole `SessionDriverState` with queued events
    left unconsumed and waits only for `submissionFinished bindId state`
    (`SubmissionRecord.finished`), so a prompt acknowledgement can finish its submission
    record while `pendingPrompts` still awaits the terminal result; it selects no queued
    event by predicate, awaits no correlation id's terminal completion, and awaits no
    active-prompt settlement. No queued predicate waiter, correlation-id completion waiter,
    or active-prompt settlement waiter exists under another name.
  No pre-fix invocation, staged cut, or manufactured red is used: the public waiter
  boundary is absent at the base, and the same scenario bytes are pinned green on the
  final tree.
- **Mock shape:** the existing scripted `HookInterface`/`runScript` harness and its
  IO-Ref-backed script state; existing fixtures only (`response_abort_1.jsonl`,
  `response_get_state_2.jsonl`, `response_steer_3.jsonl`, `ready_v2_capability.jsonl`,
  `response_negotiate_protocol_1.jsonl`, `response_prompt_ack_2.jsonl`,
  `prompt_result_settled_2.jsonl`, `response_abort_and_prompt_3.jsonl`,
  `prompt_result_settled_3.jsonl`, `response_prompt_failure_1.jsonl`); no real child,
  network, model, clock, or new fixture.
- **Relational assertions (extends the driver forms):** queued-event states assert exact
  event lists in emission order with every event's correlation id, command name, and full
  frame bound together and to the submitted frame's id; one-time observation asserts by
  exact residual lists and counted predicates (`settledCount`, `promptCompletedCount`,
  `completedCount`); hook-action logs bind reads and teardown actions by exact list
  equality so zero-hook refusals and exactly-one-read waits are observable; the
  never-matching wait uses one predicate variable for its affirmative control, its bounded
  scripted `.eof` refusal, and its post-teardown refusal.
- **Repository paths:** subject `OmpRpc/Session.lean` (the wait combinators); check
  source, record, fixtures, runner, and package files as the first record section lists;
  no fixtures added (55 total stays).
- **Focused command (runs SS1–SS53 in one suite):** `nix develop "path:$PWD" -c bash
  tests/session/run.sh` from the worktree root; exits nonzero on any mismatch.

### SS50 — Matching awaits consume events once in queue order; stale is not completion

- **Actor:** a session caller driving the public `OmpRpc.Session` API from
  `session_check` over the scripted `HookInterface` entries.
- **Boundary:** public `Session.awaitCompletion` and `Session.awaitEvent` calls over the
  driver's event queue; the returned typed events, typed refusal, residual queue, and
  recorded hook-action log are the external boundary the scenario observes.
- **Given:** a queue built only through public `Session.submit`/`Session.step`: submit
  `.abort` (id `"1"`), step `response_abort_1.jsonl`, step the same response again to
  append `.staleCompletion "1" "abort" ...`, then submit `.get_state` (id `"2"`) and step
  `response_get_state_2.jsonl`, then submit `.steer` (id `"3"`) and step
  `response_steer_3.jsonl`; the queue is structurally `[.completed "1" "abort" ...,
  .staleCompletion "1" "abort" ..., .completed "2" "get_state" ...,
  .completed "3" "steer" ...]` with each id bound to its submitted frame and each event
  carrying its correlated response frame. No hook is scripted.
- **When:** call `Session.awaitCompletion "1"`; call it again for `"1"`; then call
  `Session.awaitEvent` twice with the same predicate matching `.completed` constructors
  only.
- **Then:** the first `awaitCompletion` returns `.completed "1" "abort" ...` and removes
  only that event, leaving the stale ID1 event and the ID2/ID3 completions; the second
  returns exactly `.error .completionAlreadyFinished "1"` despite the stale ID1 event
  remaining (stale is never a completion); the generic waits return matching ID2 then ID3
  in emission order, removing only those events and leaving exactly `.staleCompletion "1"
  "abort" ...`; every wait performs no hook action and the hook-action log stays empty.
- **Why:** the queue is consumed once in emission order by matching predicates and by
  correlation-id completion waits, and a stale terminator for a finished id can never
  masquerade as that id's completion.

### SS51 — Prompt settlement ignores a buffered prior settle

- **Actor:** a session caller driving `Session.awaitPromptSettlement` from
  `session_check` over the scripted `HookInterface` entries.
- **Boundary:** public `Session.awaitPromptSettlement` for a live stretch opener; the
  returned settlement event, residual queue, stretch/openers/engine-settled state, and
  recorded hook-action log are the external boundary the scenario observes.
- **Given:** the scripted handshake flow (`ready_v2_capability.jsonl`,
  `response_negotiate_protocol_1.jsonl`) yields the live state; first prompt ID `"2"` is
  submitted, stepped with `response_prompt_ack_2.jsonl`, and stepped with
  `prompt_result_settled_2.jsonl`, leaving the old `.settled` buffered before invocation;
  then `.abort_and_prompt` ID `"3"` is submitted, stepped with
  `response_abort_and_prompt_3.jsonl`, and ID `"3"` is the active stretch opener
  (`stretchOpen`, openers `["3"]`, engine settlement re-armed false); the script provides
  `prompt_result_settled_3.jsonl` only for the await.
- **When:** call `Session.awaitPromptSettlement "3"` on that active-opener state.
- **Then:** the wait performs exactly one scripted read and returns exactly `.settled`
  (the new settlement, not the old buffered one); the old `.settled` remains in the
  returned state's event list in its original order, the ID3 `.promptCompleted` remains,
  the new settlement is consumed exactly once (only the old `.settled` remains queued and
  counted once), and the returned state has the stretch closed, openers empty, and
  `engine.settled == true`; ID3 is bound to the active opener, the submitted
  `abort_and_prompt` frame carrying id `"3"`, the fixture's settlement frame id `"3"`,
  and the `.promptCompleted "3" (.result true .completed none)` payload.
- **Why:** a settlement buffered from an earlier stretch cannot satisfy a new active
  prompt's wait; only a settlement emitted after the wait begins closes the wait, while
  earlier queued events are preserved in place.

### SS52 — Rejected active prompt surfaces a typed settlement refusal

- **Actor:** a session caller driving `Session.awaitPromptSettlement` from
  `session_check` over the scripted `HookInterface` entries.
- **Boundary:** public `Session.awaitPromptSettlement` for an active prompt; the raised
  typed refusal and recorded hook-action log are the external boundary the scenario
  observes.
- **Given:** a live active prompt ID `"1"` built with public `Session.submit` of a
  `.prompt` request — frame id `"1"`, `stretchOpen`, openers `["1"]`; the scripted hook
  returns existing `response_prompt_failure_1.jsonl` (response id `"1"`) on the wait's
  first read.
- **When:** call `Session.awaitPromptSettlement "1"`.
- **Then:** exactly `.error .promptRejected "1" (some "rejected") (some "context_full")`
  is raised after exactly one scripted read (`[.readChunk none]`); the wait does not return
  a settlement and does not keep waiting; the requested ID is the active opener and equals
  the fixture response ID.
- **Why:** a prompt rejected while its settlement is awaited terminates the wait typed
  with the rejection detail and code, without waiting for a settlement that cannot arrive.

### SS53 — A never-matching wait refuses typed at EOF and after real teardown without another read

- **Actor:** a session caller driving `Session.awaitEvent` and `Session.teardown` from
  `session_check` over the scripted `HookInterface` entries.
- **Boundary:** public `Session.awaitEvent` with one stable predicate before and after a
  successful public `Session.teardown`; the returned event, typed refusals, residual
  queue, and recorded hook-action log are the external boundary the scenario observes.
- **Given:** a fresh state with no queued events, one predicate matching `.completed`
  events for ID `"1"`, and a scripted hook whose first read is a bounded `.eof`; then a
  state built through public `Session.submit .abort` and `Session.step` with
  `response_abort_1.jsonl` queuing `.completed "1" "abort" ...`; the first `awaitEvent`
  with that same predicate returns the queued completion (affirmative control for the
  exact same detector); a second `Session.step` with the same response leaves only
  `.staleCompletion "1" "abort" ...`; real `Session.teardown` then runs over scripted
  hooks through EOF (closeStdin, armed read EOF, terminate), obtaining a torn-down state.
- **When:** call `Session.awaitEvent` with the same predicate first on the fresh state
  against the bounded scripted `.eof`, then on the torn-down state.
- **Then:** the bounded EOF call raises exactly `.error .awaitEndOfStream` after exactly
  one scripted unarmed read (`[.readChunk none]`); the post-teardown call raises exactly
  `.error .awaitAfterTeardown`, not a stale-completion or end-of-stream error, and performs
  no hook action after teardown: the hook-action log is unchanged from the teardown log
  (`[.readChunk none, .closeStdin, .readChunk (some budget), .terminate]`), and the stale
  ID1 event remains queued in the torn-down state.
- **Why:** a never-matching wait refuses typed at end of stream without re-reading and on
  a torn-down state refuses typed immediately without reading another hook, and the same
  predicate that matched a queued event before teardown proves the refusal is the teardown
  guard rather than a broken predicate.

## Decision record amendment — byte-stream intake machine (P36)

- **Mechanism:** `HookInterface.readChunk` yields raw nonempty child-stdout byte chunks
  through `SessionRead.chunk` (or `.eof` / armed `.timedOut`), with no line cap, suffix
  retention, newline stripping or EOF-remainder handling in the hook. `SessionRead.line`,
  `HookInterface.readLine` and `HookOp.readLine` are deleted; `HookOp.readChunk` routes
  through `Machine.awaitOp ops.push`.
- **Driver ownership:** `SessionDriverState.framing` (public plain data: complete framed
  lines queued in stream order, the current incomplete line's raw chunks newest-first,
  and their buffered byte count) owns line framing under the mandatory
  `defaultMaxFrameBytes` cap including the delimiter, suffix retention across chunks and
  intakes, `\n` removal with at most one immediately preceding `\r` stripped (bare `\r`
  and the extra `\r` of `\r\r\n` preserved), and the lenient byte-for-byte EOF remainder
  delivered once before a later `.eof`. Each arriving raw chunk is scanned once and split
  into queued complete lines plus a trailing partial line, so framing is amortized linear
  for both byte-by-byte long lines and multi-line single chunks with no remaining-suffix
  copy or rescan per line. A capped line without a newline refuses as typed
  `SessionError.readFailed` carrying `exceeded the read cap` and the cap value `1048576`
  with accepted chunks retained and no partial line delivered. One shared
  framing+decode+step+write intake routine serves handshake, pump, await loops, drain
  and attach; queued complete lines are consumed before another hook read, each pump
  returns one framed outcome, and an EOF pump leaves the state unchanged. `SessionPump`,
  the public machine signatures, typed `SessionError` constructors and parse-error
  recovery are unchanged.
- **Scripted substrate and snapshots:** each scripted read entry in `SessionCheck` now
  delivers a newline-terminated raw chunk (`lineRead`) through `readChunk` and the
  recorded action is `readChunk none` / `readChunk (some budget)`; scenario ids and
  event/typed-error/write/state assertions are preserved. `Session.snapshot`/`restore`
  serialize `SessionDriverState.framing` as the `framing` object (hex ready lines, hex
  partial-line chunks and the buffered byte count) and restore it exactly; the SS47
  framed round-trip asserts the queued lines, partial-line chunk boundaries, buffered
  count and full-state BEq equality, while `events`/`parseErrors` stay ephemeral and the
  chunk assembler stays idle-at-recorded-cap between complete intakes.
- **Historical quotes:** earlier Reachability and Base-observation quotes above remain
  byte-unchanged; this amendment records the current mechanism they predate.

## Decision record — tool-result delivery (SS54)

- **Reachability: `red` at base revision `29dc158cf5e15a89cab2ef708e4d849e4e0d6795`.**
  The base engine emits nothing for a `toolResult` `message_end`, so the pump of that
  line returns no event and the queue lacks it.
- **Mock shape:** the existing scripted `HookInterface`/`runScript` harness; message
  frames are typed values encoded with `encodeFrame`. No new fixture.
- **Repository paths:** subject `OmpRpc/Engine.lean` through `OmpRpc/Session.lean`; check
  source `tests/session/SessionCheck.lean`; runner `tests/session/run.sh`.
- **Focused command (runs SS1–SS54 in one suite):** `nix develop "path:$PWD" -c bash tests/session/run.sh` from the worktree root; exits nonzero on any mismatch.
- **Scope fences:** the delivery rule itself, including the other roles, is pinned by
  EN29–EN31.

### SS54 — A tool result reaches the host between two assistant messages

- **Actor:** A session caller driving `Session.handshake`, `Session.send`, and
  `Session.pump` over the scripted `HookInterface` substrate.
- **Boundary:** the events each `Session.pump` returns and the queued
  `SessionDriverState.events`.
- **Given:** After the handshake and a `.prompt` send (id `2`), scripted lines: the prompt
  ack; an assistant message `msg-1` (start, one `text_delta`, end); a `toolResult`
  message `msg-2` (start, end) with structured `details`; an assistant message `msg-3`
  (start, one `text_delta`, end); and the settled `prompt_result`.
- **When:** `Session.pump` is called once per line.
- **Then:** Each pump returns exactly its own line's events: the tool result's
  `message_start` returns none and its `message_end` returns exactly
  `[.messageDelivered (some "msg-2") (.toolResult <result>)]` with `details` intact. The
  queued events are the negotiate completion followed by those same events in line order,
  so the tool result appears once and no `messageMismatch` appears.
- **Why:** A host reads a tool's structured result from the session's events, in order
  with the assistant messages around it.
