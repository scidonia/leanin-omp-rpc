# LeanIn transport behavior checks

The behavior checks under `tests/transport/` drive the public surface of
`packages/transport-leanin`: TX1–TX2 and TX4 (no fixtures) drive the public surfaces of
`OmpRpcTransport.LeanIn.Env` (environment merge, `/proc/self/environ` parsing, and
child-environment assembly) — TX1–TX2 are pure assertions over inline Lean byte literals
and TX4 reads the real parent environment; TX5–TX8 and TX10–TX13 drive
`OmpRpcTransport.LeanIn.Child` (`makeHooks`, `runSession`) against the `fake_child`
executable and its four hand-written fixtures under `tests/transport/fixtures/`;
TX14–TX15 drive `.custom` spawn plans through the scripted `fake_wrapper` fixture
(which records the exact argv and environment it received and execs the fake child) via
`runSession` and `makeHooks`, TX16 drives a `.custom` missing-program spawn failure
through `runSession`, and TX17 drives `Session.attach` over plan-built hooks from a
`.custom` plan through `fake_wrapper`, pinning the attach composition; TX9 drives the public `HookInterface` entries against the live `omp --mode rpc` binary
with no fixtures and no model call; SX1–SX4 drive `OmpRpcTransport.LeanIn.Stream`
(`makeStreamHooks`), a scripted in-memory bidirectional stream with no child process —
SX1 drives the returned entries directly, and SX2–SX4 drive the session machines over
the stream hooks with the hand-written fixture transcripts (and an inline oversize
transcript). TX3 is retired with the hand-rolled JSONL
line-assembly module it pinned — P16; the gap keeps the surviving TX1–TX2 and TX4–TX17 ids
stable. `tests/transport/run.sh` builds the library, check
executable, fake child, fake wrapper, the six-scenario `transport_trace` driver, the
seven-scenario `transport_race_trace` driver, the ten-scenario `hook_trace` driver, and
leanin's `tracePair` harness, runs the affirmative-controlled CPS-finalizer census, the
affirmative-controlled deleted-shim census and `HookInterface` structural check, and the
committed-record `tracePair` pairings (see "runSession compiled-finalizer record",
"openChild delivery-versus-bracket race record", and "Machine-typed hook interface and
hook trace record" below), resolves `omp`, and exits nonzero on any mismatch or named setup failure; when
`omp` is absent from `PATH` it prints
`transport: live handshake skipped (omp not found)` and runs the suite in skip-live
mode — TX1–TX2, TX4–TX17, and SX1–SX4 run, TX9 not run (the skip is stated, never
silent; see the TX9 environment contract below).

`OmpRpcTransport.LeanIn.Runner` is the package's shared executable scaffold:
`runExecutable (plan : SpawnPlan) (drive : HookInterface → (LeanIn.Task.Item →
BaseIO Unit) → LeanIn.Task.EAsync SessionError UInt32) : IO UInt32` builds the hooks with
`makeHooks`, creates the single-worker executor and shared push route, runs `drive` on the
carrier loop with a terminate finalizer awaiting `ops.terminate` on every exit path (a
terminate failure surfaces as an outer `IO.Error` that wins over the body result), reports
a typed `SessionError` or outer `IO.Error` to stderr with exit status 1, and otherwise
returns the exit code `drive` produced unchanged.

The transport suite is not the harness for the executable scaffold: no gate-pinned
scenario for `runExecutable` exists in `tests/transport/`. Its focused behavior evidence is
`nix develop "path:$PWD" -c bash demo/repl_check/run.sh` from the repository root, which
builds both demo executables and drives the `repl` main through `runExecutable` over pipes
against the scripted fake `omp` child with no model call; the command exits 0 and reports
PASS for RA, REOF, RM, and RD1–RD3 (record: `demo/repl_check/repl-contract.md`).
`session_demo`'s main uses the same entry and is build-checked only, since executing it
drives a live model. Live-model demo runs are outside the gate. The direct stderr
diagnostic destination and the outer `IO.Error` branch of `runExecutable` are stated in
`Runner.lean`'s module contract rather than pinned by a gate scenario.

## Hooks-surface note

The transport's hook-injection surface is `OmpRpc.Session`'s `HookInterface` entry record:
a `push : LeanIn.Task.Item → BaseIO Unit` route field plus five machine-typed
`LeanIn.Task.EAsync IO.Error` entries — `spawn`, `write`, `readLine`, `closeStdin`, and
`terminate` — with value types `Except String Unit`, `Except String Unit`,
`Except String SessionRead`, `Unit`, and `Unit` respectively. Each entry's value payload
carries the typed result or typed refusal; its failure channel carries a raw `IO.Error`.
The private `HookOp` GADT and `Awaitable HookInterface (HookOp α) α` instance route each
consumer operation through `LeanIn.Async.Machine.awaitOp ops.push`, resuming the machine
with the entry's value and delivering an entry's `.error ioErr` to the machine's failure
channel; the `Session` machine bodies are unchanged.
`makeHooks (push : LeanIn.Task.Item → BaseIO Unit) (plan : SpawnPlan) : IO HookInterface`
resolves `.omp options` through `OmpRpc.Spawn.render`, passes `.custom argv env` verbatim,
and populates the record's `push` route and compiled `async def` entries (`openChild` for
`spawn`, `hookWrite`, `hookReadLine`, `hookCloseStdin`, and `terminateChild` for
`terminate`, which awaits the spawned bracket task's settlement); no CPS callback or
two-continuation fields remain. The transport shims `hookEAsync`, `runHookAction`, and
`ioAct` and the demos' `captureError` are deleted. The spawn bracket, `BufReader` read
path, and `ChildState` are unchanged, and armed reads use one
`LeanIn.Runtime.timeoutRaw` race over the `readLineOnce` machine (the hand-written
`withTimeoutExcept` wrapper is deleted). The private machines `pumpUntilSettled` and
`driveSession` are compiled `async def ... raises SessionError` over that interface
calling `Session.handshake.run`, `Session.send.run`, `Session.pump.run`, and
`Session.teardown.run`; `driveSession` is private, with its end-to-end behavior covered
through `runSession` by TX14/TX16. `runSession` keeps its outer structure and typed result
`Except SessionError SessionDriverState`. TX8/TX9/TX10/TX13 drive the entries directly through
the same public `makeHooks` record; TX5/TX6/TX7/TX11/TX12 drive `runSession`. The package's
other `HookInterface` construction entry is
`makeStreamHooks (transcript : ByteArray) : IO StreamHooks` from
`OmpRpcTransport.LeanIn.Stream`: it builds synchronous
`LeanIn.Task.EAsync.ofAsync (LeanIn.Task.Async.ofIO ...)` entries over a scripted in-memory
bidirectional stream with a non-scheduling `push` route and with no executor, live clock, or
process, under the same documented `readLine` cap and EOF contract. SX1 drives its entries
directly, and SX2–SX4 drive a test-local lifecycle machine built on the public
`Session.handshake`/`Session.send`/`Session.pump`/`Session.teardown` machines over it (SX3
drives `Session.handshake`/`Session.send` step-by-step). `tests/transport/run.sh` builds the
ten-scenario `hook_trace` driver, pairs `records/hooks-preflip-cps.trace` against it, and
runs the affirmative-controlled deleted-shim census and `HookInterface` structural check
(see "Machine-typed hook interface and hook trace record" below). The historical
base-observation quotes naming the deleted CPS hook record remain verbatim in the reachability
sections below.

## Decision record

Fields shared by scenarios TX1–TX2 and TX4; each scenario's own section states its actor,
boundary, given, when, and observable outcome.

- **Reachability: `new surface` for each of TX1–TX2 and TX4.** Base observation at revision
  `df827a01ed9437ccfac522f63b678a5c6f7e5c48`: `packages/transport-leanin/` and
  `tests/transport/` do not exist, and no module named `OmpRpcTransport.*` or
  `OmpRpc.Transport.*` exists under any name — the environment-merge, parent-environ
  parse, and child-env boundaries are absent. Affirmative control for
  the same search at that revision: it finds the consumed core surfaces present —
  `SessionHooks`, `Session.run`, `Spawn.render`, `RenderedSpawn`, `encodeFrame`,
  `decodeFrame`, `Frame.get_state`. No cut is constructed; each contract runs green
  against the final bytes.
- **Mock shape:** no child process, network, model, or clock. Scenarios TX1–TX2 are
  pure assertions over the package's own public functions with inline Lean byte
  literals — TX1–TX2 and TX4 need no fixture files. TX4's only IO is the check reading
  `/proc/self/environ` (`IO.FS.readBinFile`) to compute its expectation, plus diagnostic
  printing.
- **Relational assertions:** exact `BEq` equality on the returned `List`/`Array`/
  `Except` values (constructor-level rendering for diagnostics only). Where TX4's
  expectation reuses `parseEnviron`/`merge`, that is not circular for the scenario's
  new content: TX1/TX2 pin those functions' semantics independently; TX4's new content
  is the IO glue (real file read, Except threading, `Array` conversion) against the
  actual parent environment.
- **Repository paths:** subject
  `packages/transport-leanin/OmpRpcTransport/LeanIn/Env.lean`; check source
  `tests/transport/TransportCheck.lean`; scenario record
  `tests/transport/transport-contract.md`; runner `tests/transport/run.sh`; package
  files `tests/transport/lakefile.lean`, `tests/transport/lean-toolchain`, generated
  `tests/transport/lake-manifest.json`.
- **Focused command (runs TX1–TX2 and TX4–TX13 in one suite):** `nix develop "path:$PWD" -c
  tests/transport/run.sh` from the worktree root; exits nonzero on any mismatch. It
  builds the root library (`lake --dir ../.. build`), `transport_check`, and `fake_child`,
  resolves `omp`, and runs `transport_check` with the fake-child path and the `omp` path;
  the TX1–TX2 and TX4 scenarios spawn no child.
- **Scope fences:** the `EnvError.unreadable` IO-failure route is typed surface but
  unpinned — unobservable on a healthy Linux process without injecting a reader, and
  the reachable refusal (malformed entries) is pinned by TX2; `readParent` standalone is
  the same `parseEnviron` composition exercised through `childEnv` and is not
  separately pinned. Line-ending handling on the child's stdout is leanin-owned and
  stated in "Read-path contract against leanin's recvUntil semantics (RU1–RU6)" below.
  UTF-8 validation is pinned only via the `malformedEntry` route.

### TX1 — merge semantics

- **Actor:** a check caller invoking `merge` from `transport_check`.
- **Boundary:** the public pure `merge` entry point of `OmpRpcTransport.LeanIn.Env`;
  its returned list is the observable.
- **Given:** inherited `[("A","1"),("B","2"),("C","3")]`, delta
  `[("B","9"),("D","4"),("B","7")]`.
- **When:** `merge inherited delta`.
- **Then:** exactly `[("A","1"),("B","7"),("C","3"),("D","4")]` — `B` updated in place
  (position preserved), last delta pair wins, `D` appended at the end. Additional
  assertions in the same scenario: empty delta returns the inherited list unchanged;
  empty inherited with delta `[("B","9"),("B","7")]` returns exactly `[("B","7")]`.
- **Why:** pins the in-place update, append order, and last-wins semantics the package
  implements.

### TX2 — parseEnviron

- **Actor:** a check caller invoking `parseEnviron` from `transport_check`.
- **Boundary:** the public pure parser of `OmpRpcTransport.LeanIn.Env`; the
  `Except EnvError (List (String × String))` result is the observable.
- **Given / Then (each a byte-literal input):**
  - `"A=1\u0000B=2\u0000"` → `.ok [("A","1"),("B","2")]` — single trailing NUL
    tolerated, file order preserved;
  - `"A=1\u0000B=2"` → `.ok [("A","1"),("B","2")]` — a final nonempty segment without
    a trailing NUL is accepted;
  - `""` → `.ok []` — empty input has no entries;
  - `"A=b=c\u0000"` → `.ok [("A","b=c")]` — split at the first `=`;
  - `"B=2\u0000A=1\u0000"` → `.ok [("B","2"),("A","1")]` — file order, not sorted;
  - `"FOO\u0000"` → `.error (.malformedEntry "FOO")` — no `=` separator;
  - `"A=1\u0000\u0000B=2\u0000"` → `.error (.malformedEntry "")` — an interior empty
    segment is refused (this also covers a double trailing NUL: only ONE trailing
    empty segment is tolerated);
  - `"\u0000"` → `.error (.malformedEntry "")`;
  - bytes `#[65, 61, 255]` (`A=` + a non-UTF-8 byte) → `.error (.malformedEntry _)`
    with a nonempty detail.
- **Why:** pins order preservation, the exact trailing-NUL tolerance, and the typed
  malformed-entry refusal that `childEnv`'s refusal path threads through.

### TX4 — childEnv over the real parent environment

- **Actor:** a check caller invoking `childEnv` from `transport_check` in the real
  process environment.
- **Boundary:** the public `childEnv` entry point of `OmpRpcTransport.LeanIn.Env`; its
  `IO (Except EnvError (Array (String × String)))` result is the observable.
- **Given:** an environment delta `[("OMP_RPC_TXCHECK_XYZ","1")]` (a key absent from
  any normal environment, so the delta appends).
- **When:** the check reads `/proc/self/environ` itself, computes the expected value as
  `(parseEnviron bytes >>= merge · delta).toArray`, and calls `childEnv delta`.
- **Then:** `childEnv delta` is `.ok <expected array>`, exact equality — the delta key
  is appended after the inherited entries and the inherited entries match the real
  parent environment.
- **Why:** pins the IO glue — the real `/proc/self/environ` read, Except threading, and
  `Array` conversion — against the actual parent environment; the pure semantics it
  composes are pinned independently by TX1/TX2. The `unreadable` refusal route is
  fenced (see shared fields).

## Child-hooks decision record (TX5–TX8)

The TX5–TX8 scenarios cover `OmpRpcTransport.LeanIn.Child` (`makeHooks`, `runSession`) over the
`fake_child` executable and its hand-written fixtures. Fields shared by TX5–TX8; each
scenario's own section states its actor, boundary, given, when, and observable outcome.

### Shared fields (TX5–TX8)

- **Reachability: `new surface` for each of TX5–TX8.** Base observation at revision
  `df827a01ed9437ccfac522f63b678a5c6f7e5c48`: no `packages/transport-leanin/`, no
  `tests/transport/` area, and no `OmpRpcTransport.*` or `OmpRpc.Transport.*` module
  exists under any name — the child hooks and top-level runner boundaries are absent.
  Affirmative control for the same search at that revision: it finds the consumed core
  surfaces present — `SessionHooks`, `Session.run`, `Spawn.render`, `RenderedSpawn`,
  `encodeFrame`, `decodeFrame`, `Frame.get_state`. No cut is constructed; each contract
  runs green against the final bytes.
- **Mock/fake shape:** the fake child (`fake_child`, built by `tests/transport`'s own
  package) is the only child any scenario spawns; its scripts are hand-written sanitized
  JSONL under `tests/transport/fixtures/` — no captured transcripts, no network, no
  model. Armed deadlines use the real live clock with budgets (1000–10000 ms) chosen so
  each outcome is deterministic: a timeout scenario races a stream that provably never
  produces data, a success scenario races a frame that is already on its way. The fake
  child's argument contract: the fixture path is the first argument that does not start
  with `-`, skipping the rendered `--mode rpc` flag and its value as a pair; two flags
  select the end-of-file behavior:
  - default: first frame immediate, one scripted frame per stdin line, exit 0 at stdin
    EOF, unused frames ignored, loud errors;
  - `--hold`: as default, but at stdin EOF the child blocks forever — no further stdout
    writes, no exit (it is killed by the transport's terminate);
  - `--drain-eof`: as default, but at stdin EOF the child emits ALL remaining scripted
    frames (each with newline, flushed) and then exits 0.
- **Relational assertions:** `SessionDriverState` event lists compared as exact `BEq`
  values; frames inside events bound by decoding the same fixture line's bytes with
  `decodeFrame` and comparing the decoded `Frame` (binds id, command, and frame — not
  token presence). Spawn-failure details bind by exact `SessionError` constructor plus
  the route-marking detail prefix/substring the subject module itself produces
  (`spawn render refused` / `child spawn failed`) with a nonempty remainder.
- **Repository paths:** subject
  `packages/transport-leanin/OmpRpcTransport/LeanIn/Child.lean`; check source
  `tests/transport/TransportCheck.lean` (extended); scenario record
  `tests/transport/transport-contract.md` (the TX5–TX8 record sections appended); runner
  `tests/transport/run.sh` (extended: builds `fake_child`, passes its built path as
  `transport_check`'s first argument); package file `tests/transport/lakefile.lean`
  (adds `lean_exe fake_child`); fixtures
  `tests/transport/fixtures/fake_lifecycle.jsonl`, `fake_hold.jsonl`, `fake_drain.jsonl`
  (hand-written; the three frame lines below, identical bytes in the first two files,
  ready + negotiate-response + settled prompt_result in the third). Fixture frame bytes
  (sanitized, hand-written, transport area's own copies):
  - ready: `{"type":"ready","protocolVersion":1,"supportedProtocolVersions":[1,2],"maxFrameBytes":1048576,"maxReassembledFrameBytes":67108864,"supportsBashExcludeFromContext":true}`
  - negotiate response: `{"id":"1","type":"response","command":"negotiate_protocol","success":true,"data":{"protocolVersion":2}}`
  - settled prompt result: `{"id":"2","type":"prompt_result","agentInvoked":true,"status":"completed","sessionSettled":true}`
- **Focused command (runs TX1–TX2 and TX4–TX13 in one suite):** `nix develop "path:$PWD" -c
  tests/transport/run.sh` from the worktree root; exits nonzero on any mismatch or named
  setup failure. `transport_check` resolves fixtures relative to `fixtures/` as the
  session-area check does, and takes the fake-child binary path as its first argument and
  the `omp` path as its second.
- **Scope fences:** the exact armed-budget value is not externally observable through
  the public surface (the driver's `Session.handshake`/`send`/`pump`/`teardown`
  machines over `HookInterface`, and `runSession`); the budget binding is pinned by SS19 at the driver
  level (the session area's teardown-drain scenario). The transport's budget-to-deadline
  mapping is pinned by TX7's timeout against a provably silent stream and TX8's armed
  success. Terminate-exactly-once and
  never-terminate-on-spawn-failure are not externally observable through `runSession`
  (the reaping is silent; the discipline is pinned structurally by the cleared child
  handle and by the session area's SS16/SS19 hook-action logs). Partial-accept advance is
  not deterministically forcible through the real pipe adapter — TX5's line-triggered
  child transitively proves whole-frame delivery (a truncated write deadlocks the
  exchange and fails the scenario); the zero-accept and over-report refusal branches of
  the `writeAll` machine are unpinned, and making the stream injectable would be a separate
  scope decision. The `SessionError.writeFailed` mapping through the driver's
  hook-driven primitives is pinned at the `runSession` level by TX11, which drives a
  deterministic mid-session write failure through the public surface; TX8 keeps pinning
  the hook-level error route (the session area's own fence stays the session area's).
  Kill-and-await and its
  already-terminated ESRCH tolerance are owned by LeanIn's scoped spawn bracket, not by
  the transport (see "Scoped spawn bracket subsumption"); the remaining teardown
  surface — a bracket settlement that carries an outer `IO.Error` — is not
  deterministically injectable through the public surface and is pinned by the
  documented module contract in
  `packages/transport-leanin/OmpRpcTransport/LeanIn/Child.lean`'s Close and termination
  section plus review verification of the surfacing branch, not by an executable
  scenario.

### TX5 — full lifecycle against the fake child

- **Actor:** a check caller invoking `runSession` from `transport_check`.
- **Boundary:** the public top-level runner; the returned
  `Except SessionError SessionDriverState` is the observable.
- **Given:** `SpawnOptions` with `program := <fake-child path>` and
  `extraArgs := [<fixtures/fake_lifecycle.jsonl>]`; `SessionRunConfig` with prompt message
  `"hello"` and `shutdownDeadlineMs := 10000`. Fixture frames: ready (v2 capability),
  negotiate response (id `"1"`), settled prompt result (id `"2"`).
- **When:** `runSession config`, where `config.spawn` is `.omp options`.
- **Then:** `.ok finalState` where `finalState.events` is exactly
  `[.completed "1" "negotiate_protocol" <decoded negotiate response>,
  .promptCompleted "2" (.result true .completed none), .settled]`,
  `finalState.parseErrors == []`, `finalState.engine.settled == true` — frames bound by
  decoding the fixture lines.
- **Why:** the transport spawns through LeanIn's subprocess API with the rendered argv
  and merged environment, carries the engine's handshake and prompt over the child's
  stdio, negotiates protocol v2, settles, closes stdin, drains to EOF, and terminates —
  and the line-triggered child transitively proves whole-frame writes: the child
  responds only after reading a complete line, so a truncated write deadlocks the
  exchange and fails the scenario.

### TX6 — spawn refusals typed, no child started

- **Actor:** a check caller invoking `runSession` from `transport_check`.
- **Boundary:** the public top-level runner; the typed error is the observable.
- **Given / Then (two cases in one scenario):**
  - `SpawnOptions` with `extraArgs := ["@blocked"]` → `.error (.spawnFailed detail)`
    with `detail` nonempty and starting with `spawn render refused`;
  - `SpawnOptions` with `program := "/nonexistent/omp-rpc-txcheck-binary"` →
    `.error (.spawnFailed detail)` with `detail` containing `child spawn failed`.
- **Why:** a render refusal and a LeanIn spawn failure each surface as the typed
  `spawnFailed` detail string without starting a child; `runSession` returns promptly
  rather than hanging.

### TX7 — armed drain deadline expires against a silent child

- **Actor:** a check caller invoking `runSession` from `transport_check`.
- **Boundary:** the public top-level runner; the typed error is the observable.
- **Given:** fixture `fake_hold.jsonl` (same three frames); `extraArgs :=
  [<fixture path>, "--hold"]`; `shutdownDeadlineMs := 1000`.
- **When:** `runSession config` where `config.spawn` is `.omp` of those options — the
  lifecycle proceeds to settlement, the transport closes stdin, and the child holds its
  stdout open forever.
- **Then:** `.error .shutdownDeadlineExpired` — the first armed drain read's deadline
  wins against a stream that provably produces no data (deterministic), and the run
  ends typed after the close.
- **Why:** pins the `timedOut` → `shutdownDeadlineExpired` route and that ONE deadline
  covers the whole armed assembly (a per-chunk deadline would restart and could
  assemble forever; the silent stream makes the timeout the only possible outcome).

### TX8 — hooks driven directly: armed success, post-close drain, write refusals

- **Actor:** a check caller driving the `makeHooks` hook record directly from
  `transport_check` — the record is a public entry point, and driving hooks directly is
  the same boundary action the live-handshake check (TX9) uses.
- **Boundary:** the public `HookInterface` entries over the fake child; each hook's
  `Except`/`SessionRead` result is the observable.
- **Given:** options with fixture `fake_drain.jsonl` (ready, negotiate response id
  `"1"`, settled prompt result id `"2"`) and `extraArgs := [<fixture path>,
  "--drain-eof"]`.
- **When / Then (in order):**
  1. `hooks.spawn` → `.ok ()`;
  2. `hooks.readLine none` → `.ok (.line <ready bytes>)` — the immediate frame;
  3. `hooks.write (utf8 "trigger\n")` → `.ok ()` — the child emits the negotiate
     response;
  4. `hooks.readLine (some 5000)` → `.ok (.line <negotiate-response bytes>)` — an
     ARMED read returning a line before its deadline;
  5. `hooks.closeStdin` → `()` — under `--drain-eof` the child emits the remaining
     frame and exits;
  6. `hooks.readLine (some 5000)` → `.ok (.line <prompt-result bytes>)` — a post-close
     drain read assembles a line;
  7. `hooks.readLine (some 5000)` → `.ok .eof`;
  8. `hooks.write (utf8 "late\n")` → `.error detail` with nonempty detail — a write to
     the closed stdin surfaces the hook-level failure route;
  9. `hooks.terminate` → captured result `.ok ()` — completes without error after the
     child's self-exit (the ESRCH-beside-resolved-wait route stays silent); a spurious
     throw fails this assertion rather than escaping the sequence.
  The sequence run is wrapped so a loop-release guard refusal is recorded as TX8's own
  assertion failure rather than an uncaught crash.
  One additional refusal case with a FRESH hooks record in the same scenario:
  `hooks.write` before any spawn → `.error "child is not spawned"` and
  `hooks.readLine none` before any spawn → `.error`.
- **Reachability (added step 9): `red`.** Base observation at `71e0760a`: the pre-fix
  harness shape without the terminate step leaves the loop owning the child at release,
  and the guard refusal `Io: the loop still owns live child process <pid>` fired at
  about 5% per cycle (1/20 then 0/20 in the diagnosis experiments at this revision). The reconstruction for these checks measured a much higher rate at the same base: in the isolated snapshot the no-reap stress fired the guard refusal on 20 of 20 cycles in every one of 9 runs (180/180), and the no-terminate sequence fired on the campaign's 9th run; both rates are quoted, the attribution (caller-side skipped reap) is confirmed by both, and the variance is recorded rather than reconciled. Expected failure: the guard refusal
  observed as TX8's own recorded assertion failure through the sequence try/catch.
  Bounded-repeat protocol: up to 90 runs of the no-terminate sequence (miss probability
  `0.95^90 ≈ 1%`) until the scenario's own recorded assertion fires, with every run's
  outcome and count recorded; no cut is constructed and no timeout is used as a red.
- **Why:** pins armed-read success, the post-close drain assembly, closeStdin's EOF
  delivery (observable as the child's exit ending the stream), the hook-level
  write-failure and not-spawned refusal routes, and silent terminate completion after
  the child's self-exit.

### runSession bracket rewrite (P15)

`runSession` in `OmpRpcTransport.LeanIn.Child` is rewritten on the renamed driver's
primitives: `Session.handshake` → `Session.send` of `SessionRequest.prompt` →
`Session.pump` to prompt settlement → `Session.teardown`. The P15 rewrite preserved
the then-current CPS terminate finalizer; the compiled-finalizer flip replaced that
wrapper with a `finally do` finalizer inside `runSession`'s compiled session program
without changing behavior (see "runSession compiled-finalizer record" below). The
re-expressed TX5, TX7, and TX11
observables are the driver-shaped boundary
`Except SessionError SessionDriverState`, absent at the pre-rewrite revision
`4afd1e0ca860a1fc490210cea9590a05bf575f1b` under any name: the search for
`SessionRunConfig`, `SessionDriverState`, and `Except SessionError SessionDriverState`
returns zero matches; the affirmative control for the same detector finds
`SessionSummary`, `SessionConfig`, and `Session.run` at that revision (70 matches).
At `4afd1e0`, the base transport suite ran green (PASS TX1–TX11, exit 0; the
old-shape contracts held) and the base converse suite ran green (PASS CV1–CV27,
exit 0). On the rewritten tree, the re-expressed contracts run green (PASS TX1–TX11
observed).

## Live-omp decision record (TX9)

The TX9 scenarios cover the live `omp --mode rpc` handshake driven through the public
`HookInterface` entries of `OmpRpcTransport.LeanIn.Child`. Fields shared by TX9; the
scenario's own section states its actor, boundary, given, when, and observable outcome.

### Shared fields (TX9)

- **Reachability: `new surface`.** Base observation at revision
  `df827a01ed9437ccfac522f63b678a5c6f7e5c48`: no `packages/transport-leanin/`, no
  `tests/transport/` area, and no `OmpRpcTransport.*` or `OmpRpc.Transport.*` module
  exists under any name — the child hooks and top-level runner boundaries are absent.
  Affirmative control for the same search at that revision: it finds the consumed core
  surfaces present — `SessionHooks`, `Session.run`, `Spawn.render`, `RenderedSpawn`,
  `encodeFrame`, `decodeFrame`, `Frame.get_state`. No cut is constructed; the contract
  runs green against the final bytes.
- **Mock/fake shape:** the child is the REAL `omp` binary, located by `run.sh` with
  `command -v omp`. Environment contract for `omp`'s absence (the CI case — CI
  performs no model calls and installs no `omp`): `run.sh` prints the distinct line
  `transport: live handshake skipped (omp not found)` and invokes the check in
  skip-live mode (`transport_check <fake_child> --skip-live`), which runs TX1–TX2 and
  TX4–TX8/TX10–TX13 fully on the fake child and omits TX9 only — a CI row whose
  transport area is green with no such line on an `omp`-less machine is a silent
  failure, not a pass, and a green row whose output lacks the fake-child `PASS TX`
  lines means the area did not run. Affirmative control: with `omp` present on PATH,
  no skip line is printed, the flag is not passed, and TX9 runs fully — the skip is
  conditional, never a removal. No network, no model call (bound by the outgoing-write
  assertion below). The drain reads are armed with the real live clock and budget 10000 per read
  (D8); the handshake skip-loop reads are unarmed. An outer `timeout 120` wraps the
  check as a belt-and-braces guard on top of the armed reads. **No fixture files:** the
  live child's frames are never captured into the
  repository (AGENTS.md sanitization rule; the transcript prints decoded constructors
  only, and the probe's identifiers never land in the repo).
- **Relational assertions:** every expected frame binds by decoded `Frame` structure
  through dedicated predicates (`readyAdvertisesV2`, `isNegotiateResponse`,
  `isGetStateResponse`, `isParseFailure`; first match within a bounded skip loop of 16
  frames); spontaneous interleaved frames are recorded by constructor only and never
  content-pinned (D7 version tolerance); the outgoing-write list binds by decoded
  frames, not byte counts. The transcript names the constructed flags and environment
  (AGENTS.md: the check names what it constructs) — rendered argv and the (empty) env
  delta are printed before the handshake.
- **Repository paths:** subject `packages/transport-leanin/OmpRpcTransport/LeanIn/Child.lean`
  (unchanged when TX9 was added — the scenario exercises the same public hook surface); check source
  `tests/transport/TransportCheck.lean` (TX9 added; skip-live mode added: `--skip-live`
  runs TX1–TX2 and TX4–TX13, omits TX9, and keeps the missing-argument exit-2 setup
  failure; the TX1–TX8/TX10–TX13 scenario bodies untouched); scenario record
  `tests/transport/transport-contract.md` (the TX9 record section appended); runner
  `tests/transport/run.sh` (locates `omp`, passes its resolved path as
  `transport_check`'s second argument, wraps the run in `timeout 120`; with `omp`
  absent from `PATH` prints the skip line and passes `--skip-live` instead).
- **Focused command (runs TX1–TX2 and TX4–TX13 in one suite):** `nix develop "path:$PWD" -c
  tests/transport/run.sh` from the worktree root; exits nonzero on any mismatch; with
  `omp` absent from `PATH`, runs the fake-child suite in skip-live mode after printing
  the skip line (TX9 not run); exit 2 on a named setup failure (missing binary-path
  arguments).
- **Scope fences:** the child's exit status is not observable through the public hook
  surface — clean shutdown is observable as `.eof` within the bound after `closeStdin`
  plus no error; spontaneous frame content is unpinned; the get_state snapshot's
  CONTENTS are unpinned (the typed `sessionState` data shape is bound, its fields are
  not); budget generosity is by construction (determinism comes from the child's
  observable behavior — a response already on the wire, or a provably silent stream —
  not from clock tightness); the exact armed-budget value stays fenced per the TX5–TX8
  record.

### TX9 — live omp handshake without a model call

- **Actor:** a check caller driving the `makeHooks` hook record directly against the
  real `omp --mode rpc` child (the same boundary action as TX8, now against the real
  binary).
- **Boundary:** the public `HookInterface` entries over the real child; each hook's
  result and the recorded outgoing-write list are the observable.
- **Given:** `SpawnOptions` with `program := <omp path resolved by run.sh>` and
  `session := .withoutSession` (rendered argv `[omp, --mode, rpc, --no-session]`, empty
  env delta — both named in the transcript); correlation ids `"1"` and `"2"`.
- **When / Then (in order):**
  1. `hooks.spawn` → `.ok ()`;
  2. ready via the bounded skip loop: `Frame.ready` advertising v2
     (`supportedProtocolVersions` contains 2, or `protocolVersion == 2` when the list
     is absent) — bound to what the engine needs, never omp-internal fields;
  3. `hooks.write` (encoded `Frame.negotiate_protocol (some "1") { protocolVersion := 2 }`)
     → `.ok ()`;
  4. negotiate response via the bounded skip loop: `.response` with id `"1"`, command
     `negotiate_protocol`, success true, data `negotiateProtocol 2`;
  5. `hooks.write` (encoded `Frame.get_state (some "2")`) → `.ok ()`;
  6. get_state response via the bounded skip loop: `.response` with id `"2"`, command
     `get_state`, success true, data the typed session-state shape (contents unpinned);
  7. `hooks.write` (the garbage line, not valid JSON) → `.ok ()`;
  8. parse-failure response via the bounded skip loop: `.response` with command
     `parse`, success false, nonempty error — id and data wildcards (the child's typed
     parse-failure recovery point per D7; no `WireError` assertion exists in this
     scenario);
  9. `hooks.closeStdin` → `()`;
  10. armed drain loop (budget 10000 per read, bounded 16): every non-eof line must
      decode (spontaneous frames recorded by constructor), any `timedOut` is a
      mismatch, terminal observable is `.eof` within the bound;
  11. `hooks.terminate` → `()` exactly once, after the drain;
  12. outgoing-write binding: the recorded write list is exactly the three writes —
      decoded `negotiate_protocol` id `"1"` v2, decoded `get_state` id `"2"`, and the
      undecodable garbage line — so no prompt frame was ever sent and no model call
      occurred.
- **Why:** the transport carries a REAL omp handshake end to end — ready, negotiate
  protocol v2, `get_state`, typed parse-failure recovery, stdin-close drain to EOF —
  with independent read and write paths over the child's stdio and clean shutdown, and
  provably no model call.

### TX10 — 100-cycle teardown stress with terminate

- **Actor:** a check caller driving the public `makeHooks` hook record from
  `transport_check` in a bounded stress loop.
- **Boundary:** the public `HookInterface` entries over the fake child; per-hook
  `Except`/`SessionRead` results, the captured `terminate` result, and the completion
  of each driven program are the observable.
- **Given:** fixture `fake_drain.jsonl` and `extraArgs := [<fixture path>,
  "--drain-eof"]`; per cycle a FRESH hooks record; N = 100 consecutive cycles in one
  scenario execution; each cycle is driven as its own LeanIn program with its own
  executor and release, so every loop release is exercised and a failure localizes to
  its own cycle.
- **When:** each cycle drives `hooks.spawn` → `.ok ()`; `hooks.readLine none` →
  `.ok (.line <ready frame>)`; `hooks.write (utf8 "trigger\n")` → `.ok ()`;
  `hooks.readLine (some 5000)` → `.ok (.line <negotiate-response frame>)`;
  `hooks.closeStdin` → `()`; `hooks.readLine (some 5000)` → `.ok (.line <prompt-result
  frame>)`; `hooks.readLine (some 5000)` → `.ok .eof`; `hooks.terminate` → captured
  `.ok ()`.
- **Then:** all 100 cycles complete with those typed results — expected frames bound by
  decoding the fixture lines with `decodeFrame` and actual line bytes decoded with
  `decodeFrame`, compared as decoded `Frame` values; `terminate`'s captured result is
  `.ok ()` (the self-exited child's reap stays silent); the driver catches per-cycle
  `IO` exceptions and records each as a recorded assertion failure, so a loop-release
  guard refusal fires TX10's own assertion rather than crashing the check.
- **Why:** proves repeated teardown cycles over the public hook record never leave a
  live owned child at loop release and that terminate after the child's self-exit
  completes silently. The post-fix no-release-without-reap claim is structural (verified by construction review of every caller path); this stress is empirical support sized to the race, not proof of determinism.
- **Reachability: `red`.** Base observation at `71e0760a`: the pre-fix harness shape
  without the terminate step leaves the loop owning the child at release; the stress
  without reap fired the guard refusal `Io: the loop still owns live child process
  <pid>` 1/20 cycles in one run and 0/20 in another (about 5% per cycle in the diagnosis experiments at this revision),
  and every with-terminate shape was 0/60 or better. The item's own red reconstruction measured a much higher rate at the same base: the no-reap stress fired the guard refusal on 20 of 20 cycles in every one of 9 snapshot runs (180/180 cycles); both rates are quoted, the attribution (caller-side skipped reap) is confirmed by both, and the variance is recorded rather than reconciled. Expected failure: the guard
  refusal observed as TX10's own recorded assertion failure through the per-cycle
  catch.
- **Bounded-repeat protocol:** the executed reconstruction ran the 20-cycle pre-fix
  snapshot shape of this stress (the base harness sequence without the terminate step),
  up to 9 runs at that base, and observed the refusal on 20 of 20 cycles in every one of
  the 9 runs (180/180) — so a single run is expected to fire; the 100-cycle stress is the
  post-fix instrument, not the red-reconstruction shape. If a snapshot run completes
  without a firing, repeat up to the cap and record every count. No cut is constructed
  and no timeout is used as a red; if the cap is exhausted without a firing, the
  diagnosis's base measurements plus the three consecutive post-fix suite passes are the
  recorded evidence.
- **Mock shape:** the existing `fake_child` with its existing `--drain-eof` flag and
  `fake_drain.jsonl`; no new fixture, no clock beyond the armed read budgets, no
  network, no model call.
- **Repository paths:** subject
  `packages/transport-leanin/OmpRpcTransport/LeanIn/Child.lean`; check source
  `tests/transport/TransportCheck.lean`; record `tests/transport/transport-contract.md`;
  runner `tests/transport/run.sh`.
- **Focused command:** `nix develop "path:$PWD" -c tests/transport/run.sh` from the
  worktree root; exits nonzero on any mismatch.

### TX11 — typed mid-session write failure with clean release

- **Actor:** a check caller invoking `runSession` from `transport_check`.
- **Boundary:** the public top-level runner; the returned
  `Except SessionError SessionDriverState`, and clean release observable as the typed error
  being returned rather than the loop-release guard refusal being thrown, are the
  observable.
- **Given:** `SpawnOptions` with `program := <fake-child path>` and
  `extraArgs := [<fixtures/fake_lifecycle.jsonl>, "--close-stdin"]`; `SessionRunConfig` with
  prompt message `"hello"` and `shutdownDeadlineMs := 10000`, built through the
  `sessionConfig` helper (matching TX5). The fake child closes its own stdin read end, then
  emits the ready frame, then blocks forever with no further stdout writes and no exit; the
  close precedes the emit so the failure is deterministic by construction rather than by
  timing.
- **When:** `runSession config`, where `config.spawn` is `.omp options`.
- **Then:** `.error (.writeFailed detail)` with a nonempty `detail` — the negotiate write
  fails deterministically against the closed read end before any further read — and
  clean release: the child is provably alive until the reap runs, so a skipped reap would
  deterministically refuse the release inside `runSession` and surface as a thrown
  exception instead of the typed result; the driver catches `IO` exceptions and records
  any as a failing assertion.
- **Why:** pins the `SessionError.writeFailed` mapping at the `runSession` level together with the reap performed by `runSession`'s compiled `finally do` terminate finalizer on every exit path of the session program, including the driver's typed-error path; the outer error-channel reap branch is fenced — not deterministically injectable through the public surface — and pinned by the documented module contract with review verification.
- **Reachability: `new surface`.** Base observation at `71e0760a`:
  The absent boundary is the deterministic drive route to a mid-session write failure through the public `runSession` surface — the typed-error reap behavior the scenario observes existed at base via `failAfterSpawn` and is simultaneously guarded by this scenario; what the base lacked was any deterministic way to reach that behavior through the public surface, as the fence leg records.
  1. the transport area's own fence at that revision states no deterministic mid-session write
     failure exists through the public surface — `tests/transport/transport-contract.md`
     lines 206–208 at that revision: "The `SessionError.writeFailed` mapping inside
     `Session.run` stays unpinned (the session area fenced it too): TX8 pins the
     hook-level error route, and no deterministic mid-session write failure exists
     through the public surface.";
  2. base `tests/transport/FakeChild.lean` has no `--close-stdin` flag (`grep -n
     'close-stdin\|close_stdin'` returns no matches; its flags are `--hold` and
     `--drain-eof` only, lines 22–25 and 75–76);
  3. affirmative control for the same detector class: TX8's hook-level write-after-close
     step exists at base — `tests/transport/TransportCheck.lean` lines 355–358 run
     `hooks.closeStdin` then `let writeLate ← hooks.write (utf8 "late\n")`, asserted at
     lines 411–417 — so the detector finds an existing write-refusal route at the hook
     level, while no `runSession`-level mid-session write-failure drive exists at base
     (its `runSession` calls are TX5 at line 279, TX6 at lines 300 and 311, TX7 at line
     329).
  The reap-on-typed-error behavior the scenario observes was already offered at base via
  `failAfterSpawn` (`OmpRpc/Session.lean:186-190`), so the scenario is simultaneously a
  regression guard for that behavior; it is not a red and no cut is constructed. The
  contract is accepted on this base observation plus its pinned green final run.
- **Mock shape:** the fake child's `--close-stdin` flag (inputs: fixture path as usual;
  outputs: ready frame then silence; failure modes unchanged and loud) — implemented with
  the `close(0)` C shim in `tests/transport/close_stdin.c`, wired in
  `tests/transport/FakeChild.lean` and `tests/transport/lakefile.lean`. Fixture
  `fake_lifecycle.jsonl` as in TX5; no new fixture, no clock, no network.
- **Repository paths:** subject
  `packages/transport-leanin/OmpRpcTransport/LeanIn/Child.lean` (unchanged by TX11);
  check source `tests/transport/TransportCheck.lean`; record
  `tests/transport/transport-contract.md`; fake child `tests/transport/FakeChild.lean`,
  `tests/transport/close_stdin.c`, `tests/transport/lakefile.lean`; runner
  `tests/transport/run.sh`.
- **Focused command:** `nix develop "path:$PWD" -c tests/transport/run.sh` from the
  worktree root; exits nonzero on any mismatch.

### TX12 — cap-exceeded read surfaces as a typed outcome

- **Actor:** a check caller invoking `runSession` from `transport_check`.
- **Boundary:** the public top-level runner
  `OmpRpcTransport.LeanIn.Child.runSession`; the returned
  `Except SessionError SessionDriverState` is the observable.
- **Given:** `SpawnOptions` with `program := <fake-child path>` and
  `extraArgs := [<fixtures/fake_lifecycle.jsonl>, "--oversize"]`; `SessionRunConfig` with
  prompt message `"hello"` and `shutdownDeadlineMs := 10000`. Fake-child `--oversize`
  behavior: the first stdout output is one 2097152-byte `a` line, newline-terminated,
  flushed; then default behavior (ready frame immediate, one scripted frame per stdin
  line, exit 0 at stdin EOF); loud exit-2 refusals when combined with `--hold`,
  `--drain-eof`, or `--close-stdin` (the refusal routes themselves unpinned, fake-child
  loud-error precedent).
- **When:** `runSession config`, where `config.spawn` is `.omp options`.
- **Then:** `.error (.readFailed detail)` where `detail` contains the subject module's own
  marker `exceeded the read cap` with a nonempty remainder — the constructor bound
  exactly, the detail bound by the subject-produced marker substring (the same binding
  precedent as the spawn details). Additionally, check-side assertions: the precondition
  `readLineCap < 2097152` holds (bound to the wire's default frame limit, which the
  transport cap mirrors, so a future cap raise cannot vacate the scenario silently), and
  the result is not `.shutdownDeadlineExpired`.
- **Why:** pins that a stdout line exceeding the read cap surfaces through `runSession` as
  a typed read failure carrying the cap marker, not as a recoverable parse error that the
  session absorbs before settling.
- **Reachability: `red`.** Base observation at revision `74bdfa7`: the read path has no
  cap anywhere — the hand-rolled line assembly is unbounded (states no size limit;
  `readChunkSize := 4096` is a chunk size, not a line budget). The same drive at base: the 2 MiB line is
  assembled as one line, `decodeFrame` fails under the default frame limit (1048576,
  `OmpRpc/Engine.lean:86` via `OmpRpc/Wire.lean:29`), `handshakeLoop` accumulates the
  recoverable `frameTooLarge` parse error and continues (`OmpRpc/Session.lean:632-635`),
  the session settles, and `runSession` returns `.ok finalState` with nonempty
  `parseErrors` — deterministic and terminating. **Expected failure:** the observed `.ok`
  where the scenario's own `Then` asserts `.error (.readFailed detail)` with the cap
  marker. The scenario is added after the read path it pins, and the base fake child has
  no `--oversize`, so the red is observed against `74bdfa7` in an isolated `git archive`
  copy carrying the test harness (`FakeChild.lean` with `--oversize` and the
  `TransportCheck.lean` TX12 section plus its dispatch entry) while production
  `Child.lean` and the hand-rolled line-assembly module stay at base. No cut is constructed; no timeout is
  used as a red.
- **Mock shape:** the fake child is the only child spawned; hand-written sanitized
  fixtures; the real live clock (budget 10000); no network, no model call. The oversize
  size is fixed at 2097152 and independent of the transport cap.
- **Repository paths:** subject
  `packages/transport-leanin/OmpRpcTransport/LeanIn/Child.lean` (read path only;
  write/terminate/spawn untouched); check source `tests/transport/TransportCheck.lean`
  (TX12 appended after TX11); record `tests/transport/transport-contract.md` (TX12 record
  section appended); fake child `tests/transport/FakeChild.lean` (`--oversize`); fixture:
  none new (`fake_lifecycle.jsonl` reused).
- **Focused command:** `nix develop "path:$PWD" -c bash tests/transport/run.sh` from the
  worktree root; exits nonzero on any mismatch.

### TX13 — EOF-remainder policy pinned at the hook boundary

- **Actor:** a check caller driving the `makeHooks` hook record directly from
  `transport_check` — the same boundary action TX8/TX10 use.
- **Boundary:** the public `HookInterface` entries over the fake child; each hook's
  `Except`/`SessionRead` result is the observable.
- **Given:** options with fixture `fake_tail.jsonl` (byte-identical copy of
  `fake_drain.jsonl`: ready, negotiate response id `"1"`, settled prompt_result id `"2"`)
  and `extraArgs := [<fixture path>, "--tail-no-newline"]`; armed budgets 5000.
  Fake-child `--tail-no-newline` behavior: at stdin EOF, emit every remaining scripted
  frame except the last normally (with newline), emit the last WITHOUT its trailing
  newline, then exit 0; loud exit-2 exclusion refusals against `--hold`, `--drain-eof`,
  and `--close-stdin` (unpinned, loud-error precedent).
- **When / Then (in order, TX8-style):**
  1. `hooks.spawn` → `.ok ()`;
  2. `hooks.readLine none` → `.ok (.line <ready bytes>)`;
  3. `hooks.write (utf8 "trigger\n")` → `.ok ()` — the child emits the negotiate
     response;
  4. `hooks.readLine (some 5000)` → `.ok (.line <negotiate-response bytes>)`;
  5. `hooks.closeStdin` → `()` — at stdin EOF the child emits its last remaining frame
     (the prompt_result) without its trailing newline and exits 0;
  6. `hooks.readLine (some 5000)` → `.ok (.line <prompt-result bytes>)` — the
     unterminated tail delivered as ONE final line at EOF: the policy under test, and the
     only route that can deliver those bytes after closeStdin;
  7. `hooks.readLine (some 5000)` → `.ok .eof`;
  8. `hooks.terminate` → captured `.ok ()`.
  Frames are bound by decoding the fixture lines with `decodeFrame` and comparing decoded
  `Frame` values; step 6's line is additionally byte-compared against the fixture's third
  line. The sequence is wrapped so a loop-release guard refusal records as TX13's own
  assertion failure rather than an uncaught crash (TX8/TX10 precedent).
- **Why:** pins the lenient EOF-remainder policy at the hook boundary — a final frame
  emitted without its trailing newline is delivered as one final line before the next
  read reports eof — so the outcome holds across the read-path swap.
- **Reachability: green-at-base regression guard — NOT a red, NOT a `new surface`.**
  Base observation at `74bdfa7`: the boundary already exists under the old name —
  `assembleLine`'s lenient EOF drain route delivers a nonempty EOF remainder as one
  final line before the next read reports eof (pinned at the pure surface by the retired
  TX3 drain cases). **Expected result at base: the scenario PASSES.** The base pass is recorded as
  guard evidence, explicitly not a red claim and not re-labelled; its value is holding
  green across the swap (an existing outcome migrating boundaries). No cut is
  constructed.
- **Mock shape:** the existing `fake_child` plus the new `--tail-no-newline` flag;
  `fake_tail.jsonl` hand-written; the real live clock (budgets 5000); no network, no
  model call.
- **Repository paths:** subject
  `packages/transport-leanin/OmpRpcTransport/LeanIn/Child.lean` (read path); check source
  `tests/transport/TransportCheck.lean` (TX13 appended after TX12); record
  `tests/transport/transport-contract.md` (TX13 record section appended); fake child
  `tests/transport/FakeChild.lean`; fixture
  `tests/transport/fixtures/fake_tail.jsonl`.
- **Focused command:** `nix develop "path:$PWD" -c bash tests/transport/run.sh` from the
  worktree root; exits nonzero on any mismatch.

## Custom spawn-plan decision record (TX14–TX16)

The TX14–TX16 scenarios cover `OmpRpcTransport.LeanIn.Child` over `.custom` spawn plans:
TX14 drives `runSession` and TX15 drives the `makeHooks` hook record through the scripted
`fake_wrapper` fixture (a stand-in launcher that records the argv and environment it
received, then execs the fake child); TX16 drives a `.custom` missing-program spawn
failure through `runSession`. Fields shared by TX14–TX16; each scenario's own section
states its actor, boundary, given, when, and observable outcome.

### Shared fields (TX14–TX16)

- **Reachability: `new surface` for each of TX14–TX16.** Base observation at revision
  `e7ccd6769a71641817892bd3785c44ddcde18a3b`: `SpawnPlan`, `.custom`, and `FakeWrapper`
  are defined nowhere at base — the only `SpawnPlan` occurrences are ROADMAP.md's own
  item text, `.custom` occurs only in the unrelated wire/message custom-message vocabulary
  and ROADMAP.md, and `FakeWrapper`/`fake_wrapper` occur nowhere — and a check naming them
  does not compile at base (`Unknown identifier 'SpawnPlan'`; absence, not a valid red).
  Detector-validity controls on the same `Except SessionError` and lifecycle assertion
  mechanisms at base: `runSession` over `SpawnOptions` with a nonexistent program returns
  typed `.error (.spawnFailed detail)` carrying `child spawn failed` and the missing
  program, and `runSession` over `SpawnOptions` with the fake child completes the
  lifecycle and settles with the decoded negotiate frame. Equivalent-exposure check: no
  spawn-plan vocabulary exists at base and every spawn entry point takes `SpawnOptions`
  only; the typed spawn-failure family itself exists at base through the `.omp` route
  (TX6's missing-binary assertion pins missing program → typed `spawnFailed`), so TX16's
  new surface is the `.custom` route to that family, not the family itself. No cut is
  constructed; each contract runs green on the final bytes.
- **Mock/fake shape:** the scripted `fake_wrapper` fixture (`tests/transport/FakeWrapper.lean`,
  `tests/transport/wrapper_exec.c`) standing in for a sandbox launcher: its first argument
  is the fake child executable path and every remaining argument passes to the child
  untouched; `OMP_RPC_TXCHECK_RECORD` names a path prefix under which the wrapper records
  the verbatim `/proc/self/cmdline` as `<prefix>.argv` and the verbatim
  `/proc/self/environ` as `<prefix>.env` before replacing itself with the child through the
  exec shim, so the process identity the terminate/reap contract observes is unchanged.
  No model, network, or live wrapper binary; TX14 and TX15 use a temporary directory for
  the record and the existing hand-written fixtures (`fake_lifecycle.jsonl`,
  `fake_drain.jsonl`); TX16 spawns no child.
- **Relational assertions:** exact `BEq`/list equality for the wrapper's recorded argv
  against the planned argv (program position included) and for the decoded session event
  list against the fixture-derived expectation; environment entries compared as the exact
  set of key/value pairs with one entry per key (`envSameEntries`, order-independent) plus
  per-key last-wins lookups. Child-visible environment order is not asserted:
  LeanIn's process env encoding reverses the entry array and dedups repeated keys keeping
  the last value, which is not a POSIX-meaningful observable; the library's merge order
  stays pinned at the pure and `childEnv` levels by TX1 and TX4. TX16 matches the typed
  `.error (.spawnFailed detail)` constructor, a nonempty detail, and both the route marker
  substring `child spawn failed` and the missing program string; an outer `IO` exception
  is recorded as an assertion failure.
- **Repository paths:** subject
  `packages/transport-leanin/OmpRpcTransport/LeanIn/Child.lean`; check source
  `tests/transport/TransportCheck.lean` (TX14–TX16); scenario record
  `tests/transport/transport-contract.md` (this section); fake wrapper
  `tests/transport/FakeWrapper.lean`, `tests/transport/wrapper_exec.c`, package file
  `tests/transport/lakefile.lean`; runner `tests/transport/run.sh`.
- **Focused command (runs TX1–TX2 and TX4–TX16 plus SX1–SX4 in one suite):**
  `nix develop "path:$PWD" -c bash tests/transport/run.sh` from the worktree root; exits
  nonzero on any mismatch or named setup failure.

### TX14 — .custom plan lifecycle over the fake wrapper

- **Actor:** a check caller invoking `runSession` from `transport_check` with a `.custom`
  spawn plan.
- **Boundary:** the public top-level runner with `config.spawn := .custom plannedArgv
  delta`; the returned `Except SessionError SessionDriverState` and the wrapper's recorded
  `/proc/self/cmdline` and `/proc/self/environ` are the observables.
- **Given:** a temporary record prefix; planned argv `[<fake_wrapper>, <fake_child>,
  "--mode", "rpc", <fixtures/fake_lifecycle.jsonl>, "@wrapped-token", "--goal",
  "--resume"]`; delta `[("PATH", "/nonexistent/omp-rpc-tx14-path-first"),
  ("OMP_RPC_TXCHECK_NEW", "first"), ("PATH", "/nonexistent/omp-rpc-tx14-path-final"),
  ("OMP_RPC_TXCHECK_NEW", "second"), ("OMP_RPC_TXCHECK_RECORD", <prefix>)]`;
  `SessionRunConfig` with prompt `"hello"` and `shutdownDeadlineMs := 10000`, built
  through `sessionConfig 10000 (.custom plannedArgv delta)`.
- **When:** `runSession` drives the lifecycle over the plan; the wrapper records its argv
  and environment and execs the fake child, which serves `fake_lifecycle.jsonl` (ready,
  negotiate response id `"1"`, settled prompt_result id `"2"`).
- **Then:** `runSession` returns `.ok finalState` with `events` exactly
  `[.completed "1" "negotiate_protocol" <decoded negotiate response>,
  .promptCompleted "2" (.result true .completed none), .settled]`,
  `parseErrors == []`, and `engine.settled == true`; the wrapper's recorded argv equals
  `plannedArgv` exactly (program position included, verbatim); the observed parent
  environment contains `PATH` (the in-place-replace precondition); the recorded
  environment holds exactly the merged entries of `merge parentEntries delta` (same
  key/value pairs, new keys appended, no duplicate keys), with `PATH` observed as
  `/nonexistent/omp-rpc-tx14-path-final` and `OMP_RPC_TXCHECK_NEW` as `"second"` (last
  wins). Child-visible environment order is not asserted (see shared fields).
- **Why:** pins the `.custom` plan's verbatim argv pass-through with program position
  included, the delta merge over the real parent environment with in-place replacement,
  append-new, and last-wins semantics, and the full session lifecycle over a
  wrapper-shaped argv through `runSession`.

### TX15 — makeHooks .custom plan driven hook-by-hook

- **Actor:** a check caller building the hook record with `makeHooks push plan` from
  `transport_check` and driving the public `HookInterface` entries directly.
- **Boundary:** the public `makeHooks` entry point over `.custom plannedArgv delta` and the
  `HookInterface` entries it returns; the wrapper's recorded argv and environment and
  each hook's `Except`/`SessionRead` result are the observables.
- **Given:** a temporary record prefix; planned argv `[<fake_wrapper>, <fake_child>,
  "--mode", "rpc", <fixtures/fake_drain.jsonl>, "--drain-eof"]`; delta
  `[("OMP_RPC_TXCHECK_MARK", "first"), ("OMP_RPC_TXCHECK_MARK", "final"),
  ("OMP_RPC_TXCHECK_RECORD", <prefix>)]`; fresh hooks built with
  `runWithFreshHooks (.custom plannedArgv delta)` over the existing `hookSequence` (armed
  budgets 5000).
- **When / Then (in order):**
  1. `hooks.spawn` → `.ok ()`;
  2. `hooks.readLine none` → `.ok (.line <ready bytes>)`;
  3. `hooks.write (utf8 "trigger\n")` → `.ok ()`;
  4. `hooks.readLine (some 5000)` → `.ok (.line <negotiate-response bytes>)`;
  5. `hooks.closeStdin` → `()`, under `--drain-eof` the child emits the remaining frame
     and exits;
  6. `hooks.readLine (some 5000)` → `.ok (.line <prompt-result bytes>)`;
  7. `hooks.readLine (some 5000)` → `.ok .eof`;
  8. `hooks.write (utf8 "late\n")` → `.error detail` with nonempty `detail`;
  9. `hooks.terminate` → `.ok ()`;
  the wrapper's recorded argv equals `plannedArgv` exactly (program position included,
  verbatim); `OMP_RPC_TXCHECK_MARK` is observed as `"final"` (last wins) and
  `OMP_RPC_TXCHECK_RECORD` as the temporary record prefix. Frames are bound by decoding
  the fixture lines.
- **Why:** pins the `makeHooks` `.custom` route — verbatim wrapper argv, delta merge with
  last-wins, and the direct-hook lifecycle including armed read, post-close drain,
  late-write refusal, and terminate.

### TX16 — .custom missing program surfaces typed spawnFailed

- **Actor:** a check caller invoking `runSession` from `transport_check` with a `.custom`
  plan whose program is missing.
- **Boundary:** the public top-level runner over `config.spawn := .custom [missing,
  "ignored-argument"] [("OMP_RPC_TXCHECK_NEW", "1")]` where `missing :=
  "/nonexistent/omp-rpc-txcheck-wrapper"`; the returned `Except SessionError
  SessionDriverState` is the observable.
- **Given:** the `.custom` plan whose head token is the nonexistent program path, with a
  second argument token and one delta pair; `SessionRunConfig` with prompt `"hello"` and
  `shutdownDeadlineMs := 10000`, built through `sessionConfig 10000 plan`.
- **When:** `runSession` is invoked; an outer `IO` exception is caught by the check and
  recorded as a failing assertion rather than escaping.
- **Then:** the result is a typed `.error (.spawnFailed detail)` returned as a value —
  never an outer `IO` exception — with `detail` nonempty and containing both the subject
  module's route marker `child spawn failed` and the missing program string
  `/nonexistent/omp-rpc-txcheck-wrapper`.
- **Why:** pins the `.custom` route to the typed `SessionError.spawnFailed` family,
  carrying a diagnostic detail that binds the failure route and the missing program,
  without an outer exception.

## Attach-composition decision record (TX17)

The TX17 scenario covers the composition of the P22 attach machine
(`OmpRpc/Session.lean:1559`, unchanged) with transport hooks built from a `.custom`
spawn plan via `makeHooks`, driven in a LeanIn executor against `fake_child` behind the
scripted `fake_wrapper`. Fields shared by TX17; the scenario's own section states its
actor, boundary, given, when, and observable outcome.

### Shared fields (TX17)

- **Reachability: `new surface`.** Base observation at revision
  `e7ccd6769a71641817892bd3785c44ddcde18a3b`: `grep -rn attach tests/transport` finds
  nothing at base, `fake_attach` occurs nowhere, and the composition's new pieces
  (`SpawnPlan`, `.custom`, `makeHooks` over a plan, `fixtures/fake_attach.jsonl`) do not
  resolve at base — the check source fails to compile at base with
  `Unknown identifier 'SpawnPlan'` at the TX17 plan construction (absence, not a valid
  red). Detector-validity control on the same completion/preservation assertion
  mechanisms in the isolated reconstruction: `Session.attach` driven over scripted hooks
  (the `tests/session` AX idiom: a synchronous `HookInterface` serving ready, negotiate,
  and open_session frames against a rehydrated in-flight-steer state) completes the bind
  and satisfies the same event, parsed-session-id, registry, pending-table, nextId,
  negotiated/stretch, parse-error, and untorn-down assertions. Equivalent-exposure
  check: `Session.attach` exists at base (`OmpRpc/Session.lean:1559`) and is pinned over
  scripted hooks by the `tests/session` AX corpus (`attachM` at
  `tests/session/SessionCheck.lean:901` drives `Session.attach.run` at `:904`, with
  SS44/SS45 asserting the attach path) — the attach outcome family exists, but no
  scenario composes it with transport hooks, and no plan-built hooks exist at base. The
  composition is genuinely absent. No cut is constructed; the contract runs green on the
  final bytes.
- **Mock shape:** the scripted `fake_wrapper` fixture exec'ing `fake_child`, which serves
  the new hand-written `tests/transport/fixtures/fake_attach.jsonl` (three lines: ready
  frame; negotiate response id `"2"`; open_session response id `"3"` reporting
  `sess-attach-1`); no model, network, or live binary. The wrapper records its argv and
  environment under a temporary-directory prefix via `OMP_RPC_TXCHECK_RECORD`.
- **Relational assertions:** exact list equality on `attached.events` against the decoded
  fixture-frame completions (negotiate id `"2"`, open_session id `"3"`); the bind
  completion's parsed payload is read through `Session.completedOpenSession?` and its
  `sessionId` compared to `some "sess-attach-1"` (the attach-verification relation, not a
  token search); exact `BEq` equality on `submissions`, `pendingCommands`,
  `pendingPrompts`, `nextId`, and `parseErrors`; boolean bindings on `negotiated`,
  `stretchOpen`, and `tornDown`; exact list equality on the wrapper's recorded argv
  against the planned argv (program position included) and per-key last-wins lookups on
  the recorded environment. An outer `IO` exception or outer `IO` error is recorded as an
  assertion failure.
- **Repository paths:** subject `OmpRpc/Session.lean` (unchanged) and
  `packages/transport-leanin/OmpRpcTransport/LeanIn/Child.lean`; check source
  `tests/transport/TransportCheck.lean` (TX17; the check drivers are compiled machine-form
  programs — the `EAsync do` helpers and `captureRaiseError` are gone); fixture
  `tests/transport/fixtures/fake_attach.jsonl`; scenario record
  `tests/transport/transport-contract.md`; runner `tests/transport/run.sh` unchanged
  (the `fake_wrapper` path is already passed).
- **Focused command (runs TX1–TX2 and TX4–TX17 plus SX1–SX4 in one suite):**
  `nix develop "path:$PWD" -c bash tests/transport/run.sh` from the worktree root; exits
  nonzero on any mismatch or named setup failure.

### TX17 — attach composition over a .custom plan

- **Actor:** a check caller building the hook record with `makeHooks push (.custom
  plannedArgv delta)` and driving the public `Session.attach` over those hooks in a LeanIn
  executor.
- **Boundary:** the composition of the P22 attach machine (`OmpRpc/Session.lean:1559`,
  unchanged) with the transport's plan-built `HookInterface`; the returned
  `Except SessionError SessionDriverState`, the terminate outcome, and the wrapper's
  recorded `/proc/self/cmdline` and `/proc/self/environ` are the observables.
- **Given:** a temporary record prefix; requested session id `sess-attach-1`; planned
  argv `[<fake_wrapper>, <fake_child>, "--mode", "rpc",
  <fixtures/fake_attach.jsonl>]`; delta `[("OMP_RPC_TXCHECK_RECORD", <prefix>),
  ("OMP_RPC_TXCHECK_TX17", "first"), ("OMP_RPC_TXCHECK_TX17", "final")]`; a rehydrated
  driver state built through `Session.submit` and the `Session.snapshot`/`Session.restore`
  round-trip holding one in-flight steer under id `"1"` — `pendingCommands
  [("1", "steer")]`, `nextId 2`, unnegotiated, `submissions [("1", steer, .awaiting)]`
  (pinned as rehydration preconditions); fresh hooks built with
  `runWithFreshHooks (.custom plannedArgv delta)` and `makeHooks`, whose program drives
  `Session.attach.run` for `sess-attach-1` and then `hooks.terminate`; fixture
  `fake_attach.jsonl` (ready, negotiate response id `"2"`, open_session response id
  `"3"` reporting `sess-attach-1`).
- **When:** `Session.attach` is driven for `sess-attach-1` over the plan-built hooks in
  the LeanIn executor; the wrapper records its argv and environment and execs the fake
  child serving the fixture; the program terminates the child on the way out.
- **Then:** the composition returns without an outer `IO` exception or `IO` error; the
  terminate outcome is `.ok ()`; `Session.attach` returns `.ok attached` with:
  `attached.events` exactly `[.completed "2" "negotiate_protocol" <decoded negotiate
  response>, .completed "3" "open_session" <decoded open_session response>]`; the bind
  completion's parsed `sessionId` is `some "sess-attach-1"`; `attached.submissions`
  exactly `[("1", { command := "steer", status := .awaiting }), ("3", { command :=
  "open_session", status := .finished })]`; `attached.engine.pendingCommands` exactly
  `[("1", "steer")]`; `attached.engine.pendingPrompts` empty; `negotiated && !stretchOpen`;
  `attached.engine.nextId == 4`; `attached.parseErrors == []`; `!attached.tornDown`; the
  wrapper's recorded argv equals `plannedArgv` exactly (program position included); and
  the recorded environment observes `OMP_RPC_TXCHECK_RECORD` as the temporary record
  prefix and `OMP_RPC_TXCHECK_TX17` as `"final"` (last wins).
- **Why:** pins the composition of the unchanged `Session.attach` machine with transport
  hooks built from a `.custom` plan — the rehydrated in-flight steer survives, the bind
  completes against the wrapper-served fake child with the requested session id verified
  from the parsed completion payload, and the child is terminated cleanly.

## Scripted stream decision record (SX1)

The SX1 scenario covers `OmpRpcTransport.LeanIn.Stream.makeStreamHooks` and the
`HookInterface` it returns: a scripted in-memory bidirectional stream with no process,
executor, clock, network, or model. Fields shared by SX1; the scenario's own section
states its actor, boundary, given, when, and observable outcome.

### Shared fields (SX1)

- **Reachability: `new surface`.** Base observation at revision `9754c23` (the committed
  I1 docstring slice): `packages/transport-leanin` contains no stream module and no
  stream-named entry under any name. `git show
  9754c23:packages/transport-leanin/OmpRpcTransport/LeanIn/Stream.lean` fails with
  `fatal: path 'packages/transport-leanin/OmpRpcTransport/LeanIn/Stream.lean' exists on
  disk, but not in '9754c23'` (exit 128); `git ls-tree -r --name-only 9754c23 --
  packages/transport-leanin` lists only `OmpRpcTransport/LeanIn.lean`,
  `OmpRpcTransport/LeanIn/Child.lean`, `OmpRpcTransport/LeanIn/Env.lean`,
  `lake-manifest.json`, `lakefile.lean`, and `lean-toolchain`; `git show
  9754c23:packages/transport-leanin/OmpRpcTransport/LeanIn.lean` imports only `Env` and
  `Child` with no stream re-export. The only public `HookInterface` construction entry
  at that revision is `makeHooks`
  (`packages/transport-leanin/OmpRpcTransport/LeanIn/Child.lean:329`), and the only
  other implementation anywhere is the private test-local `scriptInterface`
  (`tests/session/SessionCheck.lean:815`) — the intended external boundary is genuinely
  absent. Detector-validity control: `git grep -n -E
  'HookInterface|makeStreamHooks|Stream\.lean' 9754c23 -- packages/` finds the live
  public `HookInterface`/`makeHooks` surfaces at `Child.lean:17,24,324,329,399,418,429`
  and `LeanIn.lean:17` while returning no `makeStreamHooks` or `Stream.lean` match, so
  the detector finds existing routes when present. Equivalent-exposure check: `git grep
  -n -E 'makeStreamHooks|StreamState|StreamHooks|scriptInterface|writeLog' 9754c23`
  finds only the private `demo/Repl.lean` `StreamState` and the private test-local
  `scriptInterface` in `tests/session/SessionCheck.lean:815,884,932` — no public
  stream-hook construction entry exists under any name. No cut is constructed; no
  pre-fix red is staged; the contract runs green on the final bytes.
- **Mock shape:** the scripted transcript itself (in-memory `ByteArray`); no child
  process, executor, network service, model, or clock. Three-line transcripts reuse the
  bytes of the existing hand-written fixtures `tests/transport/fixtures/fake_drain.jsonl`
  (ready/negotiate/prompt sequence) and `tests/transport/fixtures/fake_tail.jsonl`
  (unterminated tail, built from its lines without the final newline) through the
  check's existing `readFixtureLines`. The oversize line for the cap assertion is
  constructed inline in the scenario as a deterministic 2097152-byte `ByteArray` of
  `a` bytes with no `\n`; no new fixture file is added.
- **Relational assertions:** exact `BEq` equality on returned `SessionRead`/`Except
  String` values rendered with the check's existing helpers (`readResultStr`,
  `exceptUnitStr`), with line bytes bound to the fixture lines' UTF-8 bytes. Refusals
  bind the refusal detail to its own trigger ("frame source is not spawned" before
  spawn, "frame sink is closed" after close, "frame source is terminated" after
  terminate), not to detail-text presence alone. The cap assertion binds the cap marker
  substring `exceeded the read cap` and the cap value from `defaultMaxFrameBytes`, plus
  the no-split property: a following read also refuses rather than delivering a partial
  line, and the transcript suffix stays unconsumed. The EOF-tail assertion binds the
  delivered line's bytes to the fixture's third line. Recorded `StreamState` assertions
  bind the ordered `events` log to spawn/closeStdin/terminate and `writeLog` to accepted
  writes only.
- **Repository paths:** subject
  `packages/transport-leanin/OmpRpcTransport/LeanIn/Stream.lean`; check source
  `tests/transport/TransportCheck.lean` (new scenario function and report id SX1 wired
  into the existing main; TX1–TX13 untouched); scenario record
  `tests/transport/transport-contract.md` (this section); runner
  `tests/transport/run.sh` unchanged (SX1 runs in the same `transport_check` binary
  through its existing main); fixtures reused unchanged
  `tests/transport/fixtures/fake_drain.jsonl` and
  `tests/transport/fixtures/fake_tail.jsonl`.
- **Focused command (runs TX1–TX13 plus SX1 in one suite):** `nix develop "path:$PWD" -c
  bash tests/transport/run.sh` from the worktree root; builds the library,
  `transport_check`, and `fake_child`, runs TX1–TX13 and SX1, and exits nonzero on any
  mismatch.

### SX1 — scripted stream hooks: lifecycle, typed refusals, cap, EOF tail

- **Actor:** a check caller invoking the public `makeStreamHooks` and driving the
  returned `HookInterface` entries directly (`spawn`, `write`, `readLine`,
  `closeStdin`, `terminate`).
- **Boundary:** the public stream-hook construction entry
  `OmpRpcTransport.LeanIn.Stream.makeStreamHooks` (exported through
  `OmpRpcTransport.LeanIn`) and the `HookInterface` it returns — a scripted
  bidirectional stream, no process, no executor, no clock.
- **Given:** for the main sequence, the `fake_drain.jsonl` three-line transcript
  (ready, negotiate response, prompt_result) newline-terminated and read with
  `readFixtureLines`; fresh-hooks transcripts for the pre-spawn refusal check
  (`"pending\n"`), the CR check (`"first\r\nsecond\rthird\nfourth\r"`), the cap check
  (inline 2097152-byte `a` line with no newline), and the EOF-tail check
  (`fake_tail.jsonl` lines joined by `\n` with no trailing newline).
- **When / Then (each a fresh hooks record, entries driven directly):**
  - Main `fake_drain.jsonl` sequence: `spawn` → `.ok ()`; `readLine none` →
    `.ok (.line <ready line bytes>)`; `write (utf8 "trigger\n")` → `.ok ()`;
    armed `readLine (some 5000)` → `.ok (.line <negotiate line bytes>)`;
    `closeStdin` → `ok ()`; `readLine (some 5000)` →
    `.ok (.line <prompt_result line bytes>)`; next `readLine (some 5000)` →
    `.ok .eof`; `write (utf8 "late\n")` → `.error "frame sink is closed"`;
    `terminate` → `ok ()`; a subsequent `spawn` →
    `.error "frame source is terminated"`. Recorded state: `events ==
    [spawn, closeStdin, terminate]`, `writeLog == [utf8 "trigger\n"]` (accepted write
    only), `closed == true`, `terminated == true`, `spawned == false`.
  - Fresh pre-spawn hooks: `write` → `.error "frame source is not spawned"` and
    `readLine none` → `.error "frame source is not spawned"`; recorded state keeps
    `writeLog == []`, `events == []`, `spawned == false`, and the transcript pending
    bytes unconsumed.
  - Fresh CR hooks: `spawn` → `.ok ()`; reads yield `"first"` (`\r\n` stripped),
    `"second\rthird"` (bare `\r` preserved mid-line), and `"fourth\r"` (trailing bare
    `\r` preserved at end of stream), then `.ok .eof`; `terminate` → `ok ()`.
  - Fresh oversize hooks: cap precondition `defaultMaxFrameBytes < 2097152`;
    `spawn` → `.ok ()`; `readLine none` refuses with a detail containing the cap
    marker `exceeded the read cap` and the cap value from `defaultMaxFrameBytes`, and a
    following armed `readLine (some 5000)` also refuses (no split line delivered);
    recorded state keeps `eofReached == false` and the pending suffix unconsumed.
  - Fresh `fake_tail.jsonl` transcript (unterminated third line): `spawn` → `.ok ()`;
    `readLine none` → ready line; `write (utf8 "trigger\n")` → `.ok ()`; armed
    `readLine (some 5000)` → negotiate line; `closeStdin` → `ok ()`; post-close
    armed `readLine (some 5000)` delivers the unterminated tail as one final line
    whose bytes equal the fixture's third line; next `readLine (some 5000)` →
    `.ok .eof`; `terminate` → `ok ()`.
- **Why:** pins the scripted stream hooks' documented hook-entry contract — lifecycle
  logs, per-trigger typed refusals, write recording, line consumption with CRLF
  stripping and suffix retention, the mandatory read cap without split or retry, and
  the lenient EOF-remainder delivery — without a process or clock.

## Stream corpus decision record (SX2–SX4)

The SX2–SX4 scenarios cover the same fake-child scenario corpus as TX5, TX11, and
TX12, driven over the package's stream `HookInterface` (`makeStreamHooks`) through a
test-local lifecycle machine over the public session machines (`Session.handshake`,
`Session.send`, `Session.pump`, `Session.teardown`, with SX3 driving
`Session.handshake`/`Session.send` step-by-step) — no process spawned, no executor,
clock, network, or model. Fields shared by SX2–SX4; each scenario's own section states
its actor, boundary, given, when, and observable outcome.

### Shared fields (SX2–SX4)

- **Reachability: `new surface` for each of SX2–SX4.** Base observation at revision
  `86bd7e5ee8dc26f9742e3a366cd91b89ddf5f566` (the committed I2 slice): the check suite
  contains no route driving the fake-child scenario corpus over the stream hooks.
  `git show 86bd7e5:tests/transport/TransportCheck.lean | grep -c
  "runSX2\|runSX3\|runSX4"` prints `0` (exit 1); the current file prints `6` (exit 0).
  `git show 86bd7e5:tests/transport/TransportCheck.lean | grep -n -E
  'driveSession|Session\.handshake|Session\.send|runStreamSession'` returns no
  matches (exit 1); at that revision the only `makeStreamHooks` callers are SX1's
  direct-callback checks (lines 1082, 1122, 1140, 1168, 1188). Detector-validity
  control: the same corpus-route search at `86bd7e5` finds the child corpus route
  present and wired into `run` — `runTX5` (line 280, dispatched line 1236), `runTX11`
  (line 536, dispatched line 1241), `runTX12` (line 564, dispatched line 1242),
  `runTX13` (line 634, dispatched line 1243), and `runSX1` (line 1075, dispatched line
  1244) — so the detector finds existing routes when present. Equivalent-exposure
  check: `git grep -n -E 'makeStreamHooks|StreamHooks|scriptInterface|driveSession'
  86bd7e5 -- tests/ packages/` finds `tests/session/SessionCheck.lean`'s private
  `scriptInterface` (line 815; used at lines 884 and 932) driving the session machines
  over a private check-side scripted interface with session-area fixtures (fixture read
  at line 16) — different subject and fixtures, not the package's stream implementation
  and not the transport's fake-child corpus. No cut is constructed; no pre-fix red is
  staged; each contract runs green on the final bytes.
- **Mock shape:** the scripted transcripts only — fixture bytes reused through the
  check's existing `readFixtureLines` (`fake_lifecycle.jsonl`: ready, negotiate
  response id `"1"`, settled prompt_result id `"2"`, joined with `\n` and
  newline-terminated), and the SX4 oversize line constructed inline as a deterministic
  2097152-byte `ByteArray` of `a` (`97`) bytes with no newline. No child process,
  executor, network, model, or clock.
- **Relational assertions:** exact `BEq` equality on returned event lists (`eventsStr`),
  `writeLog`/byte lists (`byteListStr`), event logs (`streamEventsStr`), and recorded-state
  lists, rendered with the check's existing helpers. SX2's machine outcome is matched
  constructor-level (`.ok (.ok finalState)`) and its event list compared with exact
  equality against the decoded-fixture expectation. SX3 and SX4 pattern-match the typed
  error constructors (`writeFailed`, `readFailed` versus `shutdownDeadlineExpired`) and
  assert the selected detail properties — a nonempty `writeFailed` detail; the `exceeded
  the read cap` marker with a nonempty remainder — plus the recorded-state equalities
  (`writeLog` before/after, `events`, `closed`/`spawned`, unconsumed suffix size).
  `resultStr` and `readResultStr` appear only in fallback diagnostics, never as equality
  assertions. SX2's expected negotiate `Frame` is bound by decoding the fixture's second
  line with `decodeFrame
  defaultMaxFrameBytes`; SX3's expected `writeLog` binding is the exact encoded
  `negotiate_protocol` frame line built from the production encoder (`encodeFrame
  (.negotiate_protocol (some "1") { protocolVersion := 2 }) ++ "\n"`), asserted both
  before and after the refused send; SX4 binds the cap marker substring `exceeded the
  read cap` with a nonempty remainder, the non-`shutdownDeadlineExpired`
  discrimination, the cap precondition `defaultMaxFrameBytes < 2097152` with transcript
  size `2097152`, and the unconsumed suffix (`!eofReached && pending.size ==
  oversizeTranscript.size`).
- **Repository paths:** subject
  `packages/transport-leanin/OmpRpcTransport/LeanIn/Stream.lean` (committed at
  `86bd7e5`); check source `tests/transport/TransportCheck.lean` (SX2–SX4 scenario
  functions and report ids wired into the existing main; TX1–TX13 and SX1 untouched);
  scenario record `tests/transport/transport-contract.md` (this section); runner
  `tests/transport/run.sh` unchanged (SX2–SX4 run in the same `transport_check`
  binary); fixture reused unchanged
  `tests/transport/fixtures/fake_lifecycle.jsonl`.
- **Focused commands (runs TX1–TX13 plus SX1–SX4 in one suite):** `nix develop
  "path:$PWD" -c bash tests/transport/run.sh` from the worktree root; builds the
  library, `transport_check`, and `fake_child`, runs TX1–TX13 and SX1–SX4, and exits
  nonzero on any mismatch. The capability gate is `nix develop "path:$PWD" -c
  tests/gate/run.sh` from the worktree root.

### SX2 — full lifecycle over a scripted stream transcript

- **Actor:** a check caller invoking `runStreamSession` (driving the test-local
  lifecycle machine over the public Session machines) from `transport_check` over the
  public stream hooks.
- **Boundary:** the test-local lifecycle machine over the public
  `HookInterface` returned by `OmpRpcTransport.LeanIn.Stream.makeStreamHooks` (exported
  through `OmpRpcTransport.LeanIn`), driving the public Session machines
  `Session.handshake`, `Session.send`, `Session.pump`, and `Session.teardown` in
  `driveSession`'s step order — a scripted in-memory stream, no process spawned;
  the machine outcome resolved through its completion (`Except IO.Error (Except
  SessionError SessionDriverState)`) is the observable.
- **Given:** `fake_lifecycle.jsonl` three-line transcript (ready, negotiate response id
  `"1"`, settled prompt_result id `"2"`) joined with `\n` and newline-terminated;
  `sessionConfig 10000` (prompt message `"hello"`, `shutdownDeadlineMs := 10000`); the
  expected negotiate `Frame` decoded from the fixture's second line with
  `decodeFrame defaultMaxFrameBytes`.
- **When:** `streamLifecycle.run stream.hooks config completion`, driven synchronously
  through `runMachineIO` (`runStreamSession`).
- **Then:** `.ok (.ok finalState)` where `finalState.events` is exactly
  `[.completed "1" "negotiate_protocol" <decoded negotiate response>,
  .promptCompleted "2" (.result true .completed none), .settled]`,
  `finalState.parseErrors == []`, and `finalState.engine.settled == true`.
- **Why:** TX5-equivalent over the stream hooks — pins that the scripted stream
  `HookInterface` carries the engine's full handshake, prompt, and settlement lifecycle
  through the lifecycle machine over the public Session machines without a child process.

### SX3 — typed write failure on send after explicit close

- **Actor:** a check caller driving `Session.handshake` then `Session.send`
  step-by-step over the stream hooks returned by `makeStreamHooks`, invoking the
  public `closeStdin` entry through the check's hook-invocation helper.
- **Boundary:** the public stream `HookInterface` from `makeStreamHooks` driven through
  the session machines `Session.handshake.run` and `Session.send.run`; the machine
  outcome, the `closeStdin` entry's `Except IO.Error Unit` result, and the recorded `StreamHooks`
  state (`writeLog`, `events`, `closed`, `spawned`) are the observables.
- **Given:** the newline-terminated `fake_lifecycle.jsonl` three-line transcript; the
  expected handshake write
  `encodeFrame (.negotiate_protocol (some "1") { protocolVersion := 2 }) ++ "\n"`
  derived from the production encoder; prompt message `"hello"`.
- **When / Then (in order):**
  1. `Session.handshake.run stream.hooks` resolves `.ok handshakeState`;
  2. explicit `closeStdin` → `.ok ()`;
  3. recorded state immediately after close: `writeLog` is exactly `[negotiateWrite]`
     — the handshake's negotiate write and nothing else;
  4. `Session.send.run stream.hooks handshakeState (.prompt (promptParams "hello"))` →
     `.error (.writeFailed detail)` with nonempty `detail`;
  5. recorded state after the refused send: `writeLog` is still exactly
     `[negotiateWrite]` (no prompt write accepted), `events ==
     [StreamEvent.spawn, StreamEvent.closeStdin]`, and `closed && spawned`.
- **Why:** TX11-equivalent over the stream hooks — pins that an explicit stdin close
  turns a subsequent prompt send into the typed `writeFailed` carrying a nonempty
  detail, records no accepted prompt write, and leaves the lifecycle log holding
  exactly spawn then closeStdin.

### SX4 — oversize stream line surfaces as typed readFailed

- **Actor:** a check caller invoking `runStreamSession` (driving the test-local
  lifecycle machine over the public Session machines) from `transport_check` over the
  public stream hooks.
- **Boundary:** the test-local lifecycle machine over `makeStreamHooks`'s
  `HookInterface` over an inline oversize transcript, driving the public Session
  machines `Session.handshake`, `Session.send`, `Session.pump`, and `Session.teardown`
  in `driveSession`'s step order; the machine outcome and the recorded `StreamState`
  are the observables.
- **Given:** inline transcript `ByteArray.mk (Array.replicate 2097152 (97 :
  UInt8))` — 2097152 `a` bytes with no newline; cap precondition
  `defaultMaxFrameBytes < oversizeTranscript.size && oversizeTranscript.size ==
  2097152`; `sessionConfig 10000`.
- **When:** `streamLifecycle.run stream.hooks config completion`, driven synchronously
  through `runMachineIO` (`runStreamSession`).
- **Then:** `.ok (.error (.readFailed detail))` where `detail` carries the cap marker
  `exceeded the read cap` with a nonempty remainder after the marker; the result is not
  `.error .shutdownDeadlineExpired`; recorded state has `eofReached == false` and
  `pending.size == 2097152` — the full oversize suffix stays unconsumed.
- **Why:** TX12-equivalent over the stream hooks — pins that a stream line exceeding
  the read cap surfaces through the public `Session.pump` machine as typed `readFailed` with the cap
  marker rather than `shutdownDeadlineExpired` or a recoverable parse error, and leaves
  the suffix intact.

## Scoped spawn bracket subsumption

The child lifecycle is owned by leanin's scoped spawn bracket
(`LeanIn.Net.Process.withSpawn`), not by caller-side reaping.

- **Subsumed by the bracket:** the caller-side `reapChild` kill → wait → clear sequence
  (`Process.kill` with signal 9, `Process.wait`, and clearing the child handle) and its
  typed surfacing rules — a `wait` failure surfaced as a typed error; a `kill` failure
  surfaced only beside a wait failure, carrying its detail beside the wait detail; and a
  kill refusal beside a resolved wait (the already-reaped ESRCH) kept silent. The bracket
  kills with signal 9 and awaits the reap on every exit path of its body (normal return,
  body channel error, task cancellation), tolerates the already-terminated ESRCH refusal
  beside a terminated child, and delivers a launch failure as the typed `SpawnError`
  value.
- **Remains caller-owned:** render and environment assembly (`Spawn.render`, `childEnv`)
  and their typed refusal details; the launch-failure race between child delivery and
  bracket settlement with its detail mapping (`processSpawnErrorDetail`), including
  releasing the parked losing delivery branch; the finish signal that lets the bracket
  body complete and the await of the bracket's settlement before `terminate` returns;
  teardown-failure surfacing on the outer channel (propagated through the session
  program's `finally do` finalizer ahead of the original `IO.Error`); and the
  `Option Conn` invariant and
  handling — no fd slots are passed to `withSpawn`, so the delivered stdin, stdout, and
  stderr ends are always `some` managed pipes, and a `none` inherited-descriptor end is
  refused by `write` and `readLine` with a typed detail and ignored by `closeStdin`.

Bracket-task lifetime. The bracket runs as a detached spawned computation: LeanIn's Async.spawn gives it an independent cancellation token, and cancelling a parent never stops a spawned child — the detached carrier is inherent to the pinned hook surface, which interleaves the bracket across two separate hook calls (spawn, terminate). runSession declares terminate as the top-level `finally do` finalizer of its compiled async session program, whose counted-cleanup entry runs the finalizer on every exit path — normal completion, typed error, outer IO.Error, and task cancellation — before the completion settles: the finish semaphore is released and the bracket settlement awaited, so LeanIn's bracket performs the kill-and-await; the finalizer only signals it and repeats idempotently on the paths that already terminated. Cancellation's finalizer-before-settlement ordering rests on the upstream compiled-finalizer contract (the trace scenarios pin the deterministic exit paths); no cancellation trace is recorded here. The remaining shapes outside the guarantee are the ones LeanIn itself documents as outside it for a directly-run bracket too: Runtime.Scope.cancelNow and a VM abort dispatch no finalizer anywhere, and a raw IO-lift step-throw in the session program is outside the EAsync discipline — there the executor's loop-release guard refusing release while a live owned child remains is the loud backstop. Direct hook drivers keep the documented caller obligation: terminate runs after every post-spawn exit.

## Read-path contract against leanin's recvUntil semantics (RU1–RU6)

This section states the transport's stdout read path in terms of leanin's documented
`LeanIn.Net.BufReader.recvUntil` semantics (`tests/bufreader-recvuntil-contract.md`
RU1–RU6 in the leanin repository). The subject is `OmpRpcTransport.LeanIn.Child`:
`readLineOnce` calls the plain `LeanIn.Net.BufReader.readLine reader readLineCap` over the
child's stdout, with `readLineCap := defaultMaxFrameBytes` (1048576,
`OmpRpc/Wire.lean:29`), and the reader owns suffix retention (RU3).

(a) **Budget-to-cap mapping.** The hook's armed budget (`readLine (some ms)`) remains a
whole-read deadline: one `LeanIn.Runtime.timeoutRaw` race wraps the readLineOnce machine's
single `BufReader.readLine r readLineCap` call, exactly as the prior read path wrapped its
line assembly, so a deadline covers the whole read rather than restarting per refill (TX7 pins
one deadline against a provably silent stream; TX8 pins an armed read returning a line
before its deadline). `recvUntil`'s mandatory `maxLen` cap is fed `readLineCap`, the
transport's per-line byte budget mirroring the wire's `defaultMaxFrameBytes` (1048576).
A delimiter that straddles fill boundaries is found across as many fills as needed
(RU1), and bytes delivered past the delimiter stay in the reader's retained suffix for
the next read (RU3). A line at or under the cap but over the negotiated `maxFrameBytes`
still decodes as a recoverable driver-owned parse error; only a line that reaches the cap
without a newline is capped at this boundary.

(b) **Cap-exceeded typed outcome.** A read that reaches `readLineCap` without a delimiter
returns `.capped`, which surfaces as the hook's typed error `stdout line exceeded the read
cap of N bytes` (carried through the driver as `SessionError.readFailed`). There is no
retry at this boundary. Per RU2's restore-on-cap semantics, every scanned byte is
restored ahead of the retained suffix, so a retry would deterministically re-cap; the hook
errors instead of retrying by construction. TX12 pins the `.readFailed` outcome with the
`exceeded the read cap` marker through `runSession`.

(c) **EOF policy.** End of stream follows drain-remainder-then-eof: a `BufReader.readLine`
result of `.eof bytes` with nonempty `bytes` delivers one final line with those bytes
as-is (RU4's end-of-stream no-strip rule) and records `eofReached`; the next read reports
`.eof`. A `.eof bytes` with empty bytes reports `.eof` with `eofReached` recorded. TX13
pins the nonempty case at the hook boundary: a final frame emitted without its trailing
newline arrives as one final line before the next read reports eof.

(d) **CR change against the retired hand-rolled policy.** The previous read path treated
CR as ordinary line content and never stripped it (the retired TX3 pinned input
`a\r\nb\n` as yielding `["a\r","b"]`). Under leanin's `recvUntil` line reading (RU4), at
most one `\r` immediately before the line-terminating `\n` is stripped, and every bare
`\r` is preserved both mid-line and at end of stream. The transport accepts this change:
wire frames are JSON, where a CR immediately before LF can only be inter-token whitespace,
never frame content, while bare `\r` inside a frame is preserved. TX3 retired with the
module it pinned; its id gap keeps surviving TX ids stable.

RU5 (the cancelable `recvUntil?` stop race) and RU6 (the carrier record's `recvUntil?`
field route) govern arms this read path does not use: the transport holds a concrete
`BufReader` over the child's stdout connection and calls plain `readLine` under one outer
deadline, so no stop cell or field dispatch enters the read path.
Scope fence: the retired hand-rolled path refused an empty stdout chunk before end of
stream with the detail `stdout read returned an empty chunk before end of stream`; that
route no longer exists — the buffered reader owns chunk reads and treats its carrier's
end of stream as `.eof` — and no TX pins the removed route.

## runSession compiled-finalizer record

The session program in `OmpRpcTransport.LeanIn.Child` is a compiled `async def` machine
whose first top-level item is the single `finally do` terminate finalizer. The finalizer
awaits `ops.terminate` through `LeanIn.Async.awaitOp push` and throws on an `IO.Error`
reap failure, so a teardown failure wins over the body result and is rethrown at the `IO`
boundary; a successful termination preserves the body result. The earlier CPS finalizer
wrapper has been deleted; the `makeHooks` entries (`openChild`, `hookWrite`,
`hookReadLine`, `hookCloseStdin`, `terminateChild`) are compiled `async def` entries on
the machine-typed `HookInterface` (see "Machine-typed hook interface and hook trace
record" below), and `openChild`'s delivery-versus-bracket race is a compiled `async def`
machine using the first-wins `RawCell` wrapper pair (see "openChild
delivery-versus-bracket race record" below).

The pre-flip CPS `runSession` trace record
`tests/transport/records/run-session-cps.trace` was captured against base revision
`3fd25fa4c1cc2dfd5125f35ad6132bd0b4a90fb6` before the flip and replays byte-exact against
the compiled machine form through `tests/transport/run.sh` using leanin's `tracePair`
harness: the declared arm columns are equal (per-scenario `arms=1`, `total` `arms=6`),
the record pairs with zero `trace-diverge` lines, exit 0, and empty stderr. The six
deterministic scenarios cover normal lifecycle settlement, typed write failure, typed
read-cap failure, shutdown deadline expiry, spawn render refusal, and spawn failure with
clean loop release.

`tests/transport/records/finalizer-shape.trace` pairs leanin's
`tracePair shape --shape finalizer` compiled and CPS sides byte-exact with `arms=4`.
The `tests/transport/run.sh` census carries a same-detector affirmative control: it
scans `packages/transport-leanin` and `tests/transport` (excluding `.lake`, `records/`,
and the runner itself, which carries the affirmative-control literal), reports zero
remaining references to the deleted CPS finalizer wrapper, and finds the compiled
`finally do` in `packages/transport-leanin/OmpRpcTransport/LeanIn/Child.lean`.

The public `runSession` signature, typed `SessionError` outcomes, and termination
surfacing (a finalizer `IO.Error` failure wins over the body result and is rethrown at
the `IO` boundary) are unchanged. The outer error-channel reap-failure branch remains
fenced: it is not deterministically injectable through the public surface and is pinned
by the module contract in `OmpRpcTransport.LeanIn.Child` together with review
verification. Task-cancellation finalizer ordering rests on the upstream
compiled-finalizer contract and is not pinned by a cancellation trace here.

Focused command: `nix develop "path:$PWD" -c tests/transport/run.sh` from the worktree
root.

## openChild delivery-versus-bracket race record

`openChild` in `packages/transport-leanin/OmpRpcTransport/LeanIn/Child.lean` races child
delivery against bracket settlement as a compiled `async def` machine using leanin's
first-wins `RawCell` wrapper idiom: the `waitDelivery` and `waitBracket` wrapper machines
each await one side (`Semaphore.acquire delivery` and `LeanIn.Task.Async.await
bracketTask`) and funnel its result into one common `DeliveryRace` type (`.delivered` or
`.settled`), racing one shared `LeanIn.Runtime.RawCell` created with an ascribed
`RawCell.new` binding and joined with an ascribed `RawCell.await` binding. The launch
detail mapping (`processSpawnErrorDetail` for `.spawnFailed`/`.refused`, `"child spawn
bracket settled before delivery"`, and `s!"child spawn bracket failed before delivery:
{ioErr}"`), the single delivery release on bracket settle so the parked delivery branch
completes, and the ESRCH-tolerant settlement owned by `withSpawn` and
`terminateChild`/`runSession` are unchanged.

The pre-flip CPS trace record `tests/transport/records/openchild-race-base-cps.trace` was
captured against base revision `18772ee9a189f7ac2947d955759571a2beda7852` before
`openChild` changed and replays byte-exact against the machine form through
`tests/transport/run.sh` using leanin's `tracePair pair` harness with `LD_LIBRARY_PATH`
scoped to the leanin build library: the verdict is
`trace-pair|verdict=match|scenario=p32-openchild-race-base-cps|base=18772ee9a189f7ac2947d955759571a2beda7852`,
exit 0, zero `trace-diverge` lines, all declared arm columns equal, and empty stderr. The
same record paired against the base CPS driver as the self-control reports the same match.
The seven deterministic scenarios in the record cover `delivery-lifecycle`,
`delivery-drain-eof`, `spawn-failure`, `custom-spawn-failure`, `render-refusal`,
`empty-argv`, and `terminate-before-spawn` over the built `fake_child` and its
hand-written fixtures; the record header carries `exit=0` and `bytes-err=0`, uses relative
arguments only, and carries no machine paths, pids, timings, or raw operating-system error
text.

Decision: the race is shipped in the compiled machine form. The machine form elaborates
under the current `async def` grammar and classifier; the base CPS record replays
byte-exact against it; and the focused transport suite (`nix develop "path:$PWD" -c
tests/transport/run.sh`, exit 0) and the full gate (`nix develop "path:$PWD" -c
tests/gate/run.sh`, exit 0 on the machine-form tree) are green with no semantic difference
from the CPS race observed. `TransportCheck.lean` is unchanged; TX6, TX14–TX17, and the
spawn-failure mappings remain green, and the base-record pair check in
`tests/transport/run.sh` pins the machine form against the base CPS record.

Two race branches are fenced — not deterministically injectable through the public
surface — and pinned by the module contract together with review verification: the
`.ok (.ok ())` "child spawn bracket settled before delivery" branch requires `terminate`
to release the finish semaphore before the delivery branch observes the permit
concurrently with bracket resolution, and the outer `.error ioErr` bracket-failure branch
likewise cannot be forced through the public boundary. Both mappings and the
release-on-settle behavior are preserved and source-inspected in the machine form; no cut
is constructed.

## Machine-typed hook interface and hook trace record

`HookInterface` in `OmpRpc/Session.lean` is the machine-typed entry record on the
consumer awaitable route. Its fields are the `push : LeanIn.Task.Item → BaseIO Unit`
route plus the five `LeanIn.Task.EAsync IO.Error` entries `spawn`
(`Except String Unit`), `write` (`ByteArray → Except String Unit`), `readLine`
(`Option Nat → Except String SessionRead`), `closeStdin` (`Unit`), and `terminate`
(`Unit`). Each entry's value payload carries the typed result or typed refusal, and its
failure channel carries a raw `IO.Error`. A compiled `async def` entry builds a fresh
machine state and completion on every await, so re-awaiting a zero-argument entry value
is a fresh invocation and idempotence remains owned by `ChildState`/`StreamState`. The
private `HookOp` GADT and `Awaitable HookInterface (HookOp α) α` instance dispatch each
constructor to its entry through `LeanIn.Async.Machine.awaitOp ops.push`, resuming the
machine with the `.ok` value and mapping the outer `Except IO.Error` `.error ioErr` to the
machine failure channel; no `Session` machine body, state record, event type, or public
`SessionError` value changes. The `push` route is the executor route (`Child` supplies
the executor's shared push); synchronous implementations whose entries complete inline
from `LeanIn.Task.Async.ofIO` supply a non-scheduling route (`fun _ => pure ()`).

`makeHooks (push : LeanIn.Task.Item → BaseIO Unit) (plan : SpawnPlan) : IO HookInterface`
keeps its signature and populates `push` plus five compiled `async def` entries:
`openChild` (`spawn`), `hookWrite` (`write`), `hookReadLine` (`readLine`),
`hookCloseStdin` (`closeStdin`), and `terminateChild` (`terminate`). `terminateChild`
is a compiled `async def` that clears the child handle, releases the finish semaphore,
and awaits the spawned bracket task's settlement, returning silently on `.ok (.ok ())`
and `.ok (.error _)` and throwing on `.error ioErr`; leanin#225's ordinary-completion
failure sink settles a bracket teardown failure as the bracket task's outer `.error`,
which surfaces a teardown failure through the entry's `IO.Error` failure channel.
`withSpawn` owns kill/reap and the ESRCH tolerance, and terminate remains idempotent
and a no-op before spawn. Every hook behavior is preserved: `.omp` rendering through
`OmpRpc.Spawn.render` and `.custom` verbatim argv/env; render, empty-argv, `childEnv`,
and LeanIn spawn-failure detail strings and prefixes; managed-end refusal details;
whole-buffer `writeAll` with zero-accept/over-report/fuel/write-error details;
`readLine`'s mandatory `defaultMaxFrameBytes` cap, suffix retention, newline and `\r\n`
stripping, bare `\r` preservation, lenient EOF remainder, armed whole-read budget
(`timedOut`), and typed failure details; `closeStdin`'s close and inherited-descriptor
no-op; and `terminate`'s idempotence, silent normal/launch-failure/already-reaped
settlement, and no-op before spawn. The deleted shims `ioAct`, `hookEAsync`,
`runHookAction`, and `captureError` are absent from the transport package and demos;
`makeStreamHooks` and the session check's scripted interface build synchronous
`LeanIn.Task.EAsync.ofAsync (LeanIn.Task.Async.ofIO ...)` entries with a non-scheduling
`push` route, preserving the stream and scripted behaviors without an executor.

The form-stable `tests/transport/HookTraceDriver.lean` (`lean_exe hook_trace`) drives
ten deterministic scenarios through the stable public boundaries `makeStreamHooks` plus
`Session.handshake`/`Session.send`/`Session.pump`/`Session.teardown`, and
`makeHooks`/`runSession` over `fake_child`, and is built unchanged against both the
pre-flip CPS form and the machine form. The record
`tests/transport/records/hooks-preflip-cps.trace` was captured before the production flip
at base revision `421e4c7ef6e3c239a9bd5c4096ba37aef3767394` with the header
`trace-record|scenario=p34-hooks-preflip-cps|base=421e4c7ef6e3c239a9bd5c4096ba37aef3767394|exit=0|bytes-out=2128|bytes-err=0`
and relative arguments `.lake/build/bin/hook_trace` and `.lake/build/bin/fake_child`; it
covers `stream-handshake`, `stream-lifecycle`, `stream-unspawned-teardown`,
`child-lifecycle`, `child-drain-eof`, `child-write-failed`, `child-read-failed`,
`child-deadline`, `child-render-refusal`, and `child-spawn-failure`. Its declared arm
columns are `streamHandshake`, `streamLifecycle`, `streamUnspawnedTeardown`,
`childLifecycle`, `childDrainEof`, `childWriteFailed`, `childReadFailed`, `childDeadline`,
`childRenderRefusal`, `childSpawnFailure`, and `total` (each per-scenario column value 1,
`total` value 10). From `tests/transport`, the record was captured once with leanin's
`tracePair record`:

```sh
../../.lake/packages/leanin/.lake/build/bin/tracePair record \
  --scenario p34-hooks-preflip-cps \
  --base 421e4c7ef6e3c239a9bd5c4096ba37aef3767394 \
  --out records/hooks-preflip-cps.trace \
  --column 'streamHandshake=trace-summary|scenario=stream-handshake:arms' \
  --column 'streamLifecycle=trace-summary|scenario=stream-lifecycle:arms' \
  --column 'streamUnspawnedTeardown=trace-summary|scenario=stream-unspawned-teardown:arms' \
  --column 'childLifecycle=trace-summary|scenario=child-lifecycle:arms' \
  --column 'childDrainEof=trace-summary|scenario=child-drain-eof:arms' \
  --column 'childWriteFailed=trace-summary|scenario=child-write-failed:arms' \
  --column 'childReadFailed=trace-summary|scenario=child-read-failed:arms' \
  --column 'childDeadline=trace-summary|scenario=child-deadline:arms' \
  --column 'childRenderRefusal=trace-summary|scenario=child-render-refusal:arms' \
  --column 'childSpawnFailure=trace-summary|scenario=child-spawn-failure:arms' \
  --column 'total=trace-summary|scenario=total:arms' \
  -- .lake/build/bin/hook_trace .lake/build/bin/fake_child
```

`tests/transport/run.sh` pairs the record through `run_pair_check "hooks pre-flip CPS
record" records/hooks-preflip-cps.trace "trace-pair|verdict=match|scenario=p34-hooks-preflip-cps|base=421e4c7ef6e3c239a9bd5c4096ba37aef3767394" .lake/build/bin/hook_trace .lake/build/bin/fake_child`,
which checks one `trace-pair|verdict=` line, zero `trace-diverge|` lines, empty stderr,
and exact equality with the expected verdict line
`trace-pair|verdict=match|scenario=p34-hooks-preflip-cps|base=421e4c7ef6e3c239a9bd5c4096ba37aef3767394`;
the match definition is exit 0, that one line, zero divergence lines, every declared arm
column equal, and empty stderr. The existing P31/P32 records
(`run-session-cps.trace`, `finalizer-shape.trace`, `openchild-race-base-cps.trace`) and
their pairings are unchanged.

The `tests/transport/run.sh` census after the existing CPS-finalizer census is
affirmative-controlled. Its deleted-shim detector pattern
`hookEAsync|runHookAction|ioAct|captureError` (word-bounded `grep -E`) matches all four
tokens in a same-detector control file (count 4/4) and scans `packages/transport-leanin`
and `demo` (excluding `.lake`) expecting grep status 1 (zero matches); the transport
check drivers are compiled machine-form programs with zero `EAsync do` drivers. The `HookInterface`
structural check extracts the `structure HookInterface where` block from
`OmpRpc/Session.lean` and asserts zero matches for the CPS continuation pattern
`IO\.Error → IO Unit` and zero old field names
`spawnFn|writeFn|readLineFn|closeStdinFn|terminateFn`; the same detectors are
affirmative-controlled on the synthetic old-style field line
`spawnFn : (Except String Unit → IO Unit) → (IO.Error → IO Unit) → IO Unit`, which
matches both, while positive checks require five `LeanIn.Task.EAsync` field lines and
the `push : LeanIn.Task.Item → BaseIO Unit` route line. At base
`421e4c7ef6e3c239a9bd5c4096ba37aef3767394` the shim census matched `Child.lean`
(`ioAct`, `hookEAsync`, `runHookAction`), `demo/Repl.lean` (`ioAct`, `captureError`,
`hookEAsync`), and `demo/SessionDemo.lean` (`captureError`, `hookEAsync`), and the
structural detectors were red on the CPS continuation fields and old field names.

Preserved behaviors cover the full hook and runner contract: spawn, write, readLine
(cap, CRLF/EOF remainder, armed whole-read budget), closeStdin, and terminate semantics;
`runSession`'s `.ok` `SessionDriverState` and typed `SessionError` outcomes
(`spawnFailed`, `writeFailed`, `readFailed`, `shutdownDeadlineExpired`) with the compiled
`finally do` terminate finalizer's rethrow precedence; the live TX9 handshake and the
100-cycle TX10 teardown stress with unchanged scenario assertions; and the TX5–TX8,
TX11–TX17, and SX1–SX4 scenario assertions. The outer-teardown-error fence is unchanged
from P31/P32: a bracket settlement carrying an outer `IO.Error` is not deterministically
injectable through the public surface, and its surfacing branch is pinned by the module
contract in `OmpRpcTransport.LeanIn.Child`'s Close and termination section together with
source inspection of the surfacing branch rather than by an executable scenario; the outer launch-failure
`.error ioErr` race branch remains fenced the same way. The transport adopts leanin#225
(ordinary-completion failure sink for a bracket teardown failure) and leanin#226 (the
`args → Task.EAsync ε R` consumer awaitable route shape) at leanin v0.22.1, the base
revision `421e4c7ef6e3c239a9bd5c4096ba37aef3767394`.
