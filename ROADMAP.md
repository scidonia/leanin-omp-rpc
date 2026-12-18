# ROADMAP — 0.1.0

0.1.0 delivers the omp session RPC protocol as a Lean library in two halves: a pure model
under `OmpRpc/` — the frame values, the JSONL wire codec, the v2 chunk reassembler, the
correlation engine, the session lifecycle driver, and the spawn-options model — and a
concrete implementation under `packages/transport-leanin/` that carries the model's
actions over child stdio (spawning `omp --mode rpc`) or a scripted bidirectional stream
with LeanIn.

## Protocol decisions

- **Protocol v2 only.** The client sends `negotiate_protocol` for version 2 the moment the
  `ready` frame advertises it in `supportedProtocolVersions`, and refuses to start against
  a server that advertises only `1`, with an error naming the versions the server offers.
  The v1 lossy degradation paths — oversized responses answered as failures, elided event
  fields — are not modelled. The `ready` frame is parsed as data, so a v1 fallback stays
  an additive change rather than a rebuilt one.
- **Typed in tiers.** Tier 1 (P1) covers the `ready`, `response` and lifecycle frames plus
  the prompting, state, session and protocol commands, fully typed. Tier 2 (P6) covers
  conversation content: content blocks, `message_update` deltas, and the `get_messages`
  payloads. An unknown-frame constructor carrying raw JSON remains for forward
  compatibility; frames outside the two tiers arrive as a typed envelope first and widen
  when a consumer asks.
- **Checks never call a model or a network service.** The model is exercised against
  scripted JSONL sequences and fake children; the transport's live check spawns a real
  `omp` and stops at handshake, state, parse recovery and shutdown with no model call. An
  end-to-end prompt against a live model is a reported smoke run, never the gate.

## The 0.2.0 direction: async long-lived session substrate

P11 enters this roadmap while 0.1.0 finishes. The library provides the **wide async driving
primitives for a long-lived omp session** — the full tier-1 command surface (prompts, steers,
follow-ups, aborts, bash, subagent operations) submitted at any time over one child process
with an arbitrary session lifetime, id-correlated with exactly-once completion and
out-of-order safe, with non-blocking submission and observation so callers decide threading
and queuing. The protocol's hard interactions are pinned as contracts: settlement stretches
stay open across steering activity, teardown waits for the final settle, per-command typed
failures leave the session reusable, and abort/cancel semantics hold.

**The library stops at the substrate.** It ships no connector, no workflow, and no driving
policy: no HTTP or NATS server, no "when to prompt" logic, no automatic reconnect scheduling.
Another project depends on this library, wires its own transport, and builds the driving logic that
makes sense for it — including the long-running-server scenarios (an HTTP or NATS server
maintaining an omp session for agent work, instructed over its connector) that motivated the
direction. The engine already carries the correlation and settlement substrate; the 0.2.0
driver is the long-lived session (`OmpRpc.Session`, P11/P15) rather than the retired
one-prompt-per-child lifecycle. P22 ships the caller-driven primitive a reconnecting
application builds on: `Session.attach` binds a rehydrated driver state to a fresh child,
and `Session.snapshot`/`restore` round-trip that state; the reconnect *policy* (when to
reattach, retries, session migration) stays out of scope. Deferred to later work, in this
or a successor roadmap: automatic reconnect policy for a server that outlives a child
process, and streaming outcome delivery beyond the 0.2.0 delta surfacing (P20).

The demo item P12 rides the same roadmap: after the driver lands, a small program asks the
two canonical questions on one child and prints the answers — the library's MVP proof. Its
live run exposed one genuine defect in the just-landed substrate — omp's deferred
`session_settled` twin can close a brand-new stretch across a re-arming submit — and the
user authorized the repair item P13 on the P11 surface; P12's live-run and README evidence
resume once P13 lands, so the demo never advertises a driver that reports a false settle.
After P13, the conductor bumps the leanin pin to v0.17.0 (its acceptance delta; the scoped
spawn from leanin#171 shipped there, with our used surface unchanged) and P14 adopts the
scoped bracket, deleting the caller-side reaping scaffolding the bracket subsumes.

**The 0.2.0 line: rename, integration, machine form, REPL.** Nothing consumes the library
yet, so the naming is settled now: the long-lived driver is the library's session, and the
one-shot prompt-per-child lifecycle is dropped — its only caller (the transport's bracket
program) is rewritten on the renamed driver, and the one-shot's own check area retires with
its surface (P15). The transport then moves to leanin v0.18.0, where `BufReader.readLine`
replaces the hand-rolled line assembly and `LineBuffer` is deleted (P16). The driver
compiles to `async def` machines with a typed raise channel — the leanin#183
parameterization the methodology spike was blocked on — with `race2` evaluated against the
awaiting-gate mechanism (P17). Finally, a REPL demo reads questions from the program's own
stdio over one live session — self-stdio (#182) is the primitive it leans on — ending on an
empty line or EOF (P18). The methodology spike's findings (scratch replay 46/46 in machine
form, raise-form match collapse, `IO.Error`-channel blocker now resolved) are recorded in
the run state and retro corpus.

**Streaming (P20).** The wire is already streaming-shaped — `message_start`/`text_delta`/
`message_end` with the engine's reassembler accumulating fragments — but the driver only
surfaces an event at the end frame, so consumers print per-message. P20 surfaces delta
events at pump time and makes the REPL stream answers fragment-by-fragment, reconciling to
the end frame's full text; the divergence case rides the existing mismatch machinery.

## Items

| Id | Item | Depends on |
| --- | --- | --- |
| P1 | Tier-1 protocol values and wire codec | — |
| P2 | v2 chunk reassembly | P1 |
| P3 | Spawn options model | P1 |
| P4 | Session engine | P1, P2 |
| P5 | Session lifecycle driver | P4 |
| P6 | Conversation message content | P5 |
| P7 | LeanIn transport package | P3, P5, P6 |
| P8 | 0.1.0 documentation | P7 |
| P9 | Transport child reaping | P7 |
| P10 | Mismatch observation fidelity | P9 |
| P15–P19 | 0.2.0 line (rename, leanin 0.18.0, machine form, REPL, CI) | serial, see prose |
| P20 | Streaming delta surfacing and streaming REPL | P18 |
| P21 | Typed completion accessors over command responses | P20 |
| P22 | Session attach and resume | P21 |
| P23 | Typed envelope observer for tier-3 events | P21 |
| P24 | Driver wait combinators | P22 |
| P25 | Transport shim contract (bidirectional stream) | P24 |
| P26 | Pluggable spawn plans (sandbox wrappers) | P25 |
| P27 | leanin 0.20.0 pin bump | P26 |
| P28 | Trace-harness spike (machine-form census) | P27 |
| P29 | Machine-form cutover for transport and demos | P28 |
| P33 | leanin 0.22.1 pin bump | P32 |
| P34 | Machine-typed hook interface and bracket-settlement flip | P33 |
| P35 | Transport check harness in machine form | P34 |
| P36 | Byte-stream intake machine | P34 |
| P37 | Shared carrier-loop executable scaffold | P34 |

The 0.3.0 line is two waves. Wave one is P21 alone: the typed completion layer was the
highest-value gap — every non-prompt command's response arrived as a raw `Frame` inside
`SessionEvent.completed`, with the application's first ten lines parsing it by hand. P21
gives every non-prompt tier-1 command's completion typed accessors over that event:
`completedData?` returns the decoded `ResponseData`, each per-family accessor binds the
submitted command name, the response frame's own command name, and the declared payload
family, and `completedAck?` covers the no-data acknowledgement commands, with the raw
frame retained. A success response whose decoded data does not bind to its declared
payload family surfaces as a typed `completionRefused` event naming the command and the
refusal detail. Wave two is P22 and P23 together (disjoint after P21's typed response
vocabulary exists: attach/resume touches the driver state lifecycle, the envelope
observer touches the uncorrelated-frame path), with P24's wait combinators riding the
driver surface P22 extends — the predicate-await shape falls out of the same surface.

P25 is the shim-enabling wave, and it is mostly a *contract*, not code: the driver
already runs over the injected `HookInterface` (spawn/write/readLine/closeStdin/
terminate, typed as a GADT with an `Awaitable` instance), and the only stdio coupling in
the repository lives in the transport's `makeHooks`. The item promotes that observation
into the library's own contract: the hook operations documented as the transport
abstraction (spawn a frame source, write bytes, read a capped line, close the write side,
tear down), the child-spawn-specific vocabulary in the driver's public docs made
transport-neutral, and a second HookInterface implementation over a scripted bidirectional
stream — no process at all — driven by the same fake-child scenarios through the same
gate. A NATS-style shim is then a small application-side implementation of five callbacks,
and the readLine cap/EOF semantics that P16 pinned become the contract any stream shim
must satisfy. A concrete NATS implementation is deliberately out of scope: this library
offers the abstraction; the shim is the consumer's.

P26 makes the *spawn side* pluggable to match P25's transport abstraction. Today a
sandbox wrapper can only be reached by pointing `SpawnOptions.program` at a binary that
understands omp's flags; a wrapper with genuinely different calling semantics (a sandbox
launcher with its own flag vocabulary, a container exec, a remote-exec over a wire) has
no path. The item splits the seam at `RenderedSpawn`: `SessionRunConfig` gains a
`spawn : SpawnPlan` field with `.omp options` (today's behavior, the default) and
`.custom argv env` (pre-rendered, passed through verbatim — the library never
interprets it, argv includes the program, no separate program field); `openChild` takes
the plan instead of rendering internally. The RPC-mode flag refusals stay available as a
utility a wrapper author may call, not an automatic gate on `.custom`. Composition
rules: `.custom` composes with P25's stream shim (a remote sandbox wrapper is just
another frame source) and with P22's attach path; the attach spawn takes the plan too.

The 0.3.1 line adopts leanin 0.20.0's machine line. P27 is the pin bump — verified
compatibility first: every surface this repository consumes exists unchanged at 0.20.0
(the D33 renames landed in 0.19.0 and are already applied), the additions are additive
(ParkedLane.attach, the drain combinator, general handler cancellation), and the one
deletion is `Pinned.race2`, which we never adopted. P28 is a spike, not delivery code:
leanin's trace-pairing harness (`tracePair` + `LeanIn.Test.TracePairing`) records a
child program's trace and replays it byte-exact with arm-count columns, so the spike
censuses the remaining CPS plumbing in the transport package and demos and decides,
on the spike's findings, which forms P29 rewrites to compiled machines with typed
raises. The blockers that shaped earlier decisions are all resolved upstream: the
raise channel parameterizes (`VMOf ε`, `IntoRaise`/`OutOfRaise` — the driver's
`SessionError` instances already exist), `async def` visibility modifiers compile,
completion callbacks compose inside machines, and `race2` is retired in favor of
`Runtime.select`. P29 is the cutover: machine-form hooks where the census says they
pay, the demos moved onto the adopted self-stdio contract, the P17 visibility
workaround deleted. What P29 owns comes from the spike; what it does not own is
asked for first.

The 0.3.2 line flips the keep-list that leanin 0.21.0 unblocked. P30 is the pin
bump — verified compatibility first: every surface this repository consumes exists
unchanged at 0.21.0 (`SelfStdio` untouched; `Process.withSpawn` behavior-identical,
its `reap` now the compiled `reapMachine` dispatched through `Async.finallyWith`;
`timerRaw`/`selectRaw` relocated to `Runtime/VM.lean` but present; the loop-release
guard unchanged), the additions are additive and out of our path (native
lane-handoff cores, pinned-connection fixes, the benchmark map), and the one item
that matters is leanin#205's compiled `finally`: a top-level `finally do` item in an
`async def` compiles to a kept machine family with the precedence our reaping rule
requires — finalizer failure wins over both the body value and a body typed failure.
P31 is the flip this unblocks: `runSession` becomes machine form declaring
`finally do terminate`, the CPS `Async.«finally»` shell is deleted, and the evidence
is leanin's trace-pairing harness — a record of the current CPS form replayed
byte-exact against the machine form, whose harness grew finalizer-shape pairing
alongside the flip. The repository issue tracking this flip (sc-omp-rpc-lean#4,
linking leanin#205) is updated at P31's landing. P32 attempts the second flip:
`openChild`'s delivery-versus-bracket race rewritten as a machine with the
documented first-wins `RawCell` idiom; the planner decides keep-versus-flip on the
tracePair evidence rather than assuming — the launch-failure and ESRCH detail
mappings are subtle, and the keep decision is respectable if the CPS form pairs
cleaner. What remains after both is the `makeHooks` seam itself: hooks are CPS
`EAsync` values by interface contract, so that flip is a typing decision, recorded
as the 0.3.3 candidate rather than smuggled into this line.

The 0.3.3 line adopts leanin 0.22.0–0.22.1, where both seam asks landed: #225's
machine-awaitable bracket settlement and #226's machine-typed callback-interface
guidance. P33 is the pin bump — verified compatibility first: every surface this
repository consumes exists unchanged at 0.22.1 (`spawn`/`withSpawn` gain optional
stdio fd parameters defaulting to `none`; `PinnedConn.recvAsync`, the direct-machine
fast path, the guarded raw-IO throw and the `serveShared` route fix are additive),
and every package manifest is verified by materialized git HEAD against the tag
rather than by declaration. P34 is the seam flip: `HookInterface`'s callbacks
become machine-typed entries on the consumer awaitable route (the #226 shape —
implementor callbacks are compiled `async def` entries, consumers await through
the existing `HookOp`/`Awaitable` route), `terminateChild` becomes a compiled
`async def` awaiting the spawned bracket task's settlement (#225), the per-callback
CPS shims are deleted, and the pre-flip form is recorded with tracePair and
replayed byte-exact against the machine form; sc-omp-rpc-lean#4 is updated at
landing. P35 lifts the transport check harness out of the CPS/EAsync form the
census still counts there. P36 collapses the read path's layering into one
byte-to-event machine — line framing under the 1 MiB cap and EOF remainder, chunk
reassembly, frame decode and engine intake over raw child-stdout bytes, pinned by
split-boundary independence against a record of the current line-shaped behaviour.
P37 gives the two demos (and future executables) one shared carrier-loop/executor
scaffold instead of each hand-rolling `withCarrierLoop` setup and error printing
(P34 already deleted the demos' `captureError` shim). P35, P36 and P37 are
independent after P34; the only overlap is
P36's `Child.lean` edit beside P37's new scaffold module in the same package,
merged at acceptance.

Most of the 0.1.0 chain is deliberately serial: each core module imports the one before it
(`Value` → `Chunk` → `Engine` → `Session`), so the import graph rather than the feature
list sets the order. The first free pair is P2 and P3 — the spawn-options model reaches
no further than the values it builds arguments from.

## Gate and delivery

- The gate is `nix develop "path:$PWD" -c tests/gate/run.sh`: it builds the library, then
  runs every `tests/*/run.sh` it finds, exiting nonzero on the first failure. P1 creates
  it. Each check area is self-contained — its own `run.sh`, and its own Lake package
  where it needs one — so adding a check never edits the root `lakefile.lean` or the
  gate itself.
- Items merge into `dag/0-1-0` from their own branches; the whole result leaves as one
  draft pull request against `main`. Continuous integration is advisory: the repository
  has none yet, and the local gate is the evidence.

```json
{
  "version": 2,
  "amendments": [
    {
      "revision": 2,
      "source": "#proposal",
      "reason": "P3 residual note, P4 plan note R1 facade ruling, and the P4/P5 wiki findings: the root facade re-export and the package docstring complete with the last core-module item, so P6 owns OmpRpc.lean and lakefile.lean alongside the message surface",
      "changes": [
        {
          "item": "P6",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "OmpRpc/Message.lean",
            "OmpRpc/Value.lean",
            "OmpRpc/Wire.lean",
            "OmpRpc/Engine.lean",
            "OmpRpc/Session.lean",
            "tests/message"
          ],
          "to": [
            "OmpRpc/Message.lean",
            "OmpRpc/Value.lean",
            "OmpRpc/Wire.lean",
            "OmpRpc/Engine.lean",
            "OmpRpc/Session.lean",
            "OmpRpc.lean",
            "lakefile.lean",
            "tests/message"
          ],
          "basis": "boundary"
        }
      ]
    },
    {
      "revision": 3,
      "source": "#proposal",
      "reason": "P6 escalation: re-typing tier-2 conversation content ripples into three landed areas' fixtures, one check file, and three contract records whose quotations must stay truthful; conductor grants these as P6 shared surfaces with minimal record rewording and no assertion changes",
      "changes": [
        {
          "item": "P6",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "OmpRpc/Message.lean",
            "OmpRpc/Value.lean",
            "OmpRpc/Wire.lean",
            "OmpRpc/Engine.lean",
            "OmpRpc/Session.lean",
            "OmpRpc.lean",
            "lakefile.lean",
            "tests/message"
          ],
          "to": [
            "OmpRpc/Message.lean",
            "OmpRpc/Value.lean",
            "OmpRpc/Wire.lean",
            "OmpRpc/Engine.lean",
            "OmpRpc/Session.lean",
            "OmpRpc.lean",
            "lakefile.lean",
            "tests/message",
            "tests/wire/fixtures/unknown_frame.jsonl",
            "tests/wire/WireCheck.lean",
            "tests/wire/wire-contract.md",
            "tests/engine/fixtures/turn_end.jsonl",
            "tests/engine/engine-contract.md",
            "tests/session/fixtures/turn_end.jsonl",
            "tests/session/session-contract.md"
          ],
          "basis": "shared-surface"
        }
      ]
    },
    {
      "revision": 4,
      "source": "#proposal",
      "reason": "P6 ask-first: the EngineOutcome.messageDelivered constructor breaks two harnesses' exhaustive outcomeStr matches; conductor verified the blast radius is exactly those two files and grants one renderer arm each, compile-only, no assertion changes",
      "changes": [
        {
          "item": "P6",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "OmpRpc/Message.lean",
            "OmpRpc/Value.lean",
            "OmpRpc/Wire.lean",
            "OmpRpc/Engine.lean",
            "OmpRpc/Session.lean",
            "OmpRpc.lean",
            "lakefile.lean",
            "tests/message",
            "tests/wire/fixtures/unknown_frame.jsonl",
            "tests/wire/WireCheck.lean",
            "tests/wire/wire-contract.md",
            "tests/engine/fixtures/turn_end.jsonl",
            "tests/engine/engine-contract.md",
            "tests/session/fixtures/turn_end.jsonl",
            "tests/session/session-contract.md"
          ],
          "to": [
            "OmpRpc/Message.lean",
            "OmpRpc/Value.lean",
            "OmpRpc/Wire.lean",
            "OmpRpc/Engine.lean",
            "OmpRpc/Session.lean",
            "OmpRpc.lean",
            "lakefile.lean",
            "tests/message",
            "tests/wire/fixtures/unknown_frame.jsonl",
            "tests/wire/WireCheck.lean",
            "tests/wire/wire-contract.md",
            "tests/engine/fixtures/turn_end.jsonl",
            "tests/engine/engine-contract.md",
            "tests/engine/EngineCheck.lean",
            "tests/session/fixtures/turn_end.jsonl",
            "tests/session/session-contract.md",
            "tests/session/SessionCheck.lean"
          ],
          "basis": "shared-surface"
        }
      ]
    },
    {
      "revision": 5,
      "source": "#steering",
      "reason": "the checks pin what actually ran: the mid-session write failure is deterministic through the public runner, the terminate surfacing rules live in the module contract with the injectability fence stated in the record, and the rates are measured (about 5 percent per cycle pre-fix, 180/180 no-reap reconstruction, 700 post-fix stress cycles) — evidence rows updated to the pinned reality per the determinism-standard steering",
      "changes": [
        {
          "item": "P9",
          "field": "evidence",
          "kind": "criterion",
          "from": [
            "tests/transport/run.sh: a teardown stress repetition — consecutive spawn, exercise and terminate cycles — completes with no loop-release guard exception",
            "tests/transport/run.sh: an injected hook-sequence failure still reaps its child before the loop releases",
            "tests/transport/run.sh: kill and wait failures surface as typed errors instead of being discarded",
            "the full gate green on consecutive runs after the fix, where the pre-fix race was observed at roughly one run in five"
          ],
          "to": [
            "tests/transport/run.sh: a teardown stress repetition — consecutive spawn, exercise and terminate cycles — completes with no loop-release guard exception",
            "tests/transport/run.sh: a deterministic mid-session write failure driven through the public runner returns the typed write failure after reaping the child, with the loop releasing cleanly",
            "the transport's terminate contract in packages/transport-leanin/OmpRpcTransport/LeanIn/Child.lean: wait failures surface as typed errors, kill failures surface beside an unresolved wait, and a kill refusal beside a resolved wait stays silent; tests/transport/run.sh pins terminate after a self-exited child completing without error",
            "the full gate green on consecutive runs after the fix; the pre-fix loop-release guard refusal measured at about 5% per cycle and 180/180 across the 9-run no-reap reconstruction, and the post-fix instrument is the 100-cycle TX10 stress, green across 700 recorded cycles"
          ]
        }
      ]
    },
    {
      "revision": 6,
      "source": "#steering",
      "reason": "P12's manifest probe exposed that both conductor pin bumps gated against stale manifests (manifests pin v0.14.0 ee5be574; lake build materializes the manifest rev); the pin was reverted to v0.14.0 on the collector (177ae80536) and the bump+Option-Conn-fix+adoption moves into P14 as one coherent slice, which must also regenerate the two leanin-pinning manifests",
      "changes": [
        {
          "item": "P14",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "packages/transport-leanin",
            "tests/transport"
          ],
          "to": [
            "packages/transport-leanin",
            "tests/transport",
            "packages/transport-leanin/lake-manifest.json",
            "tests/transport/lake-manifest.json"
          ],
          "basis": "shared-surface"
        }
      ]
    },
    {
      "revision": 7,
      "source": "#steering",
      "reason": "P19's binding constraint (fake-child scenarios still run on CI) requires a skip-live mode in TransportCheck.lean itself; run.sh alone can only skip the whole invocation",
      "changes": [
        {
          "item": "P19",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            ".github/workflows",
            "tests/transport/run.sh"
          ],
          "to": [
            ".github/workflows",
            "tests/transport/run.sh",
            "tests/transport/TransportCheck.lean"
          ],
          "basis": "shared-surface"
        }
      ]
    },
    {
      "revision": 8,
      "source": "#steering",
      "reason": "P20's new SessionEvent/EngineOutcome constructor breaks the exhaustive eventStr renderer in TransportCheck and three outcome expectations in MessageCheck; same P6-revision-4 shape, expectations stay binding on both operands",
      "changes": [
        {
          "item": "P20",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "OmpRpc/Engine.lean",
            "OmpRpc/Session.lean",
            "tests/engine",
            "tests/session",
            "demo/Repl.lean",
            "demo/repl_check"
          ],
          "to": [
            "OmpRpc/Engine.lean",
            "OmpRpc/Session.lean",
            "tests/engine",
            "tests/session",
            "demo/Repl.lean",
            "demo/repl_check",
            "tests/transport/TransportCheck.lean",
            "tests/message/MessageCheck.lean"
          ],
          "basis": "shared-surface"
        }
      ]
    },
    {
      "revision": 9,
      "source": "#proposal",
      "reason": "P22 rehydration evidence needs public snapshot/rebuild accessors over the private accumulator; conductor granted two additive public defs, privacy kept - declaring the path mid-flight",
      "changes": [
        {
          "item": "P22",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "OmpRpc/Session.lean",
            "OmpRpc/Engine.lean",
            "tests/session",
            "tests/engine"
          ],
          "to": [
            "OmpRpc/Session.lean",
            "OmpRpc/Engine.lean",
            "OmpRpc/Message.lean",
            "tests/session",
            "tests/engine"
          ],
          "basis": "shared-surface"
        }
      ]
    },
    {
      "revision": 10,
      "source": "#steering",
      "reason": "P26's clean-cutover makeHooks reshape (SpawnOptions -> SpawnPlan) breaks the two demo call sites; one-time mechanical migration granted (wrap in .omp), same treatment as P17's demo migration",
      "changes": [
        {
          "item": "P26",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "OmpRpc/Spawn.lean",
            "OmpRpc/Session.lean",
            "packages/transport-leanin",
            "tests/spawn",
            "tests/session",
            "tests/transport"
          ],
          "to": [
            "packages/transport-leanin",
            "OmpRpc/Spawn.lean",
            "OmpRpc/Session.lean",
            "tests/spawn",
            "tests/transport",
            "demo/Repl.lean",
            "demo/SessionDemo.lean"
          ],
          "basis": "boundary"
        }
      ]
    },
    {
      "revision": 11,
      "source": "#steering",
      "reason": "P27 scope: three direct leanin requires (root, transport, tests/session); two-manifest owned set was insufficient to pin v0.20.0",
      "changes": [
        {
          "item": "P27",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "packages/transport-leanin/lake-manifest.json",
            "demo/lake-manifest.json"
          ],
          "to": [
            "lakefile.lean",
            "lake-manifest.json",
            "packages/transport-leanin/lakefile.lean",
            "packages/transport-leanin/lake-manifest.json",
            "tests/session/lakefile.lean",
            "tests/session/lake-manifest.json",
            "demo/lake-manifest.json"
          ],
          "basis": "boundary"
        }
      ]
    },
    {
      "revision": 12,
      "source": "#steering",
      "reason": "P27 deviations: Runtime.withTimeout moved to Runtime.Time.withTimeout at 0.20.0 (transport compile fix, Child.lean:306), and the six inherited tests/* manifests materialized v0.18.0 (Lake does not auto-rewrite) — pin surface is 14 files",
      "changes": [
        {
          "item": "P27",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "lakefile.lean",
            "lake-manifest.json",
            "packages/transport-leanin/lakefile.lean",
            "packages/transport-leanin/lake-manifest.json",
            "tests/session/lakefile.lean",
            "tests/session/lake-manifest.json",
            "demo/lake-manifest.json"
          ],
          "to": [
            "lakefile.lean",
            "lake-manifest.json",
            "packages/transport-leanin/lakefile.lean",
            "packages/transport-leanin/lake-manifest.json",
            "packages/transport-leanin/OmpRpcTransport/LeanIn/Child.lean",
            "tests/session/lakefile.lean",
            "tests/session/lake-manifest.json",
            "demo/lake-manifest.json",
            "tests/chunk/lake-manifest.json",
            "tests/engine/lake-manifest.json",
            "tests/message/lake-manifest.json",
            "tests/spawn/lake-manifest.json",
            "tests/wire/lake-manifest.json",
            "tests/transport/lake-manifest.json"
          ],
          "basis": "boundary"
        }
      ]
    },
    {
      "revision": 13,
      "source": "#steering",
      "reason": "P28 spike: tracePair replay of a TX8-shaped exchange matches byte-exact with equal arm counts; census recommends demo SelfStdio adoption, transport writeAll/readLineOnce machine rewrites with timeoutRaw, and deleting the P17 visibility workaround (15 helpers private); keep-list covers CPS boundaries (openChild bracket, makeHooks shells, runSession finalizer). Owned set from the spike's request",
      "changes": [
        {
          "item": "P29",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "packages/transport-leanin"
          ],
          "to": [
            "packages/transport-leanin",
            "demo/Repl.lean",
            "demo/SessionDemo.lean",
            "OmpRpc/Session.lean",
            "tests/transport"
          ],
          "basis": "boundary"
        }
      ]
    },
    {
      "revision": 14,
      "source": "#proposal",
      "reason": "P34's HookInterface type change compiles through the two remaining constructors outside its set: the stream shim makeStreamHooks and the session check scriptInterface; both are retyped minimally with unchanged behavior",
      "changes": [
        {
          "item": "P34",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "OmpRpc/Session.lean",
            "packages/transport-leanin/OmpRpcTransport/LeanIn/Child.lean",
            "demo/Repl.lean",
            "demo/SessionDemo.lean",
            "tests/transport"
          ],
          "to": [
            "OmpRpc/Session.lean",
            "packages/transport-leanin/OmpRpcTransport/LeanIn/Child.lean",
            "packages/transport-leanin/OmpRpcTransport/LeanIn/Stream.lean",
            "demo/Repl.lean",
            "demo/SessionDemo.lean",
            "tests/transport",
            "tests/session/SessionCheck.lean"
          ],
          "basis": "shared-surface"
        }
      ]
    },
    {
      "revision": 15,
      "source": "#proposal",
      "reason": "P37 adds the public Runner.runExecutable module; the transport root module's import list/module inventory and the transport contract's surface inventory go stale in the same change and are reconciled in-item",
      "changes": [
        {
          "item": "P37",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "packages/transport-leanin/OmpRpcTransport/LeanIn/Runner.lean",
            "demo/Repl.lean",
            "demo/SessionDemo.lean"
          ],
          "to": [
            "packages/transport-leanin/OmpRpcTransport/LeanIn/Runner.lean",
            "packages/transport-leanin/OmpRpcTransport/LeanIn.lean",
            "demo/Repl.lean",
            "demo/SessionDemo.lean",
            "tests/transport/transport-contract.md"
          ],
          "basis": "shared-surface"
        }
      ]
    },
    {
      "revision": 16,
      "source": "#proposal",
      "reason": "P36 read hook yields byte chunks; Stream.lean's makeStreamHooks is the second HookInterface constructor and must migrate to compile",
      "changes": [
        {
          "item": "P36",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "OmpRpc",
            "packages/transport-leanin/OmpRpcTransport/LeanIn/Child.lean",
            "tests/transport",
            "tests/session",
            "tests/chunk",
            "tests/engine",
            "tests/message"
          ],
          "to": [
            "OmpRpc",
            "packages/transport-leanin/OmpRpcTransport/LeanIn/Child.lean",
            "packages/transport-leanin/OmpRpcTransport/LeanIn/Stream.lean",
            "tests/transport",
            "tests/session",
            "tests/chunk",
            "tests/engine",
            "tests/message"
          ],
          "basis": "shared-surface"
        }
      ]
    },
    {
      "revision": 17,
      "source": "#proposal",
      "reason": "P36 read path now yields raw chunks with Session framing; the LeanIn.lean module prose naming BufReader.readLine framing must be corrected",
      "changes": [
        {
          "item": "P36",
          "field": "ownedPaths",
          "kind": "ownership",
          "from": [
            "OmpRpc",
            "packages/transport-leanin/OmpRpcTransport/LeanIn/Child.lean",
            "packages/transport-leanin/OmpRpcTransport/LeanIn/Stream.lean",
            "tests/transport",
            "tests/session",
            "tests/chunk",
            "tests/engine",
            "tests/message"
          ],
          "to": [
            "OmpRpc",
            "packages/transport-leanin/OmpRpcTransport/LeanIn/Child.lean",
            "packages/transport-leanin/OmpRpcTransport/LeanIn/Stream.lean",
            "packages/transport-leanin/OmpRpcTransport/LeanIn.lean",
            "tests/transport",
            "tests/session",
            "tests/chunk",
            "tests/engine",
            "tests/message"
          ],
          "basis": "shared-surface"
        }
      ]
    }
  ],
  "collector": "dag/0-1-0",
  "base": "origin/main",
  "merge": "merge",
  "delivery": "branch",
  "ci": "advisory",
  "gate": "nix develop \"path:$PWD\" -c tests/gate/run.sh",
  "interfaces": [],
  "settlements": [],
  "items": [
    {
      "id": "P1",
      "title": "Tier-1 protocol values and wire codec",
      "outcome": "Every tier-1 frame — ready, response, prompting/state/session/protocol commands, and the agent lifecycle events — encodes to and decodes from one JSONL line through checked entry points, with a typed refusal for malformed JSON, non-UTF-8 input, and frames over the advertised limit; the repository gate builds the library and runs every recorded check, exiting nonzero on a failure.",
      "dependsOn": [],
      "ownedPaths": [
        "OmpRpc/",
        "lakefile.lean",
        "tests/gate/",
        "tests/wire/"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "branch": "wi/p1-wire",
      "evidence": [
        "tests/wire/run.sh: round-trip of every tier-1 frame through the public codec entry points",
        "tests/wire/run.sh: typed refusals for malformed JSONL, non-UTF-8 bytes, and frames over the advertised limit",
        "tests/gate/run.sh exits nonzero when any check fails"
      ],
      "commit": "feat: add tier-1 protocol values and wire codec"
    },
    {
      "id": "P2",
      "title": "v2 chunk reassembly",
      "outcome": "An oversized stdout object announced by a negotiated v2 server reassembles from its rpc_chunk sequence in index order, and a sequence with a wrong chunkId, index, count or byteLength, an interleaved or interrupted sequence, or one crossing the advertised reassembly cap is refused with a typed error.",
      "dependsOn": [
        "P1"
      ],
      "ownedPaths": [
        "OmpRpc/Chunk.lean",
        "tests/chunk/"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "branch": "wi/p2-chunk",
      "evidence": [
        "tests/chunk/run.sh: valid reassembly concatenates decoded bytes in index order",
        "tests/chunk/run.sh: rejection of wrong chunkId/index/count/byteLength, interleaved and interrupted sequences, and cap violations"
      ],
      "commit": "feat: add v2 chunk reassembly"
    },
    {
      "id": "P3",
      "title": "Spawn options model",
      "outcome": "A spawn-options value renders to the exact omp argv and environment for RPC mode — mode, session selection, config isolation, model and workspace flags, environment passthrough — and refuses an @file argument and other flags RPC mode rejects, as a pure function with no I/O.",
      "dependsOn": [
        "P1"
      ],
      "ownedPaths": [
        "OmpRpc/Spawn.lean",
        "tests/spawn/"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "branch": "wi/p3-spawn",
      "evidence": [
        "tests/spawn/run.sh: golden argv and environment for each option combination",
        "tests/spawn/run.sh: refusal of @file and RPC-mode-illegal flags"
      ],
      "commit": "feat: add spawn options model"
    },
    {
      "id": "P4",
      "title": "Session engine",
      "outcome": "The engine drives a command stream to typed outcomes: responses matched to their id regardless of emission order, each accepted prompt completed exactly once through its response or prompt_result, the yield-versus-settled transitions reduced from the event sequence, protocol negotiation decided from the ready frame's advertised versions, and capability-gated fields withheld when the server does not advertise them.",
      "dependsOn": [
        "P1",
        "P2"
      ],
      "ownedPaths": [
        "OmpRpc/Engine.lean",
        "tests/engine/"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "branch": "wi/p4-engine",
      "evidence": [
        "tests/engine/run.sh: out-of-order response correlation by id",
        "tests/engine/run.sh: exactly-once prompt completion across response and prompt_result",
        "tests/engine/run.sh: negotiation refused against a ready frame advertising only version 1"
      ],
      "commit": "feat: add session engine"
    },
    {
      "id": "P5",
      "title": "Session lifecycle driver",
      "outcome": "A session over injected hooks walks ready, negotiation, prompt, result, settled, drain and shutdown in order, surfacing spawn failure, recoverable parse errors, and the output-delivery deadline as typed failures, with no IO in the model itself.",
      "dependsOn": [
        "P4"
      ],
      "ownedPaths": [
        "OmpRpc/Session.lean",
        "tests/session/"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "branch": "wi/p5-session",
      "evidence": [
        "tests/session/run.sh: the full lifecycle against scripted hooks",
        "tests/session/run.sh: typed failures for spawn failure, parse error, and the shutdown delivery deadline"
      ],
      "commit": "feat: add session lifecycle driver"
    },
    {
      "id": "P6",
      "title": "Conversation message content",
      "outcome": "Conversation content — text, thinking and tool-call blocks, message_update deltas across fragmenting frames, and the get_messages payloads — decodes to typed values and reassembles to the delivered message, adopted by the engine and the driver with no JSON payload left on the tier-2 surface.",
      "dependsOn": [
        "P5"
      ],
      "ownedPaths": [
        "OmpRpc/Message.lean",
        "OmpRpc/Value.lean",
        "OmpRpc/Wire.lean",
        "OmpRpc/Engine.lean",
        "OmpRpc/Session.lean",
        "OmpRpc.lean",
        "lakefile.lean",
        "tests/message",
        "tests/wire/fixtures/unknown_frame.jsonl",
        "tests/wire/WireCheck.lean",
        "tests/wire/wire-contract.md",
        "tests/engine/fixtures/turn_end.jsonl",
        "tests/engine/engine-contract.md",
        "tests/engine/EngineCheck.lean",
        "tests/session/fixtures/turn_end.jsonl",
        "tests/session/session-contract.md",
        "tests/session/SessionCheck.lean"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "branch": "wi/p6-messages",
      "evidence": [
        "tests/message/run.sh: content-block decode and delta reassembly across fragmented message_update frames",
        "tests/message/run.sh: get_messages payloads decode to typed messages"
      ],
      "commit": "feat: type conversation message content"
    },
    {
      "id": "P7",
      "title": "LeanIn transport package",
      "outcome": "A packages/transport-leanin client spawns omp --mode rpc through LeanIn's subprocess API, carries the engine's actions over the child's stdio with independent read and write loops, negotiates protocol v2, and shuts down cleanly against both a fake child and a real omp handshake that makes no model call.",
      "dependsOn": [
        "P3",
        "P5",
        "P6"
      ],
      "ownedPaths": [
        "packages/transport-leanin/",
        "tests/transport/"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "branch": "wi/p7-transport",
      "evidence": [
        "tests/transport/run.sh: spawn, handshake, and clean shutdown against a fake child emitting scripted frames",
        "tests/transport/run.sh: recorded live omp handshake — ready, negotiate, get_state, parse recovery, stdin-close drain — with no model call"
      ],
      "commit": "feat: add LeanIn transport package"
    },
    {
      "id": "P8",
      "title": "0.1.0 documentation",
      "outcome": "The README and AGENTS.md describe the shipped 0.1.0 surface — modules, packages, build, and every recorded check command — each claim verified against a clean checkout of the final tree.",
      "dependsOn": [
        "P7"
      ],
      "ownedPaths": [
        "README.md",
        "AGENTS.md"
      ],
      "profile": "Focused",
      "workflow": "build-first",
      "branch": "wi/p8-docs",
      "evidence": [
        "README.md and AGENTS.md verified claim by claim against the final tree from a clean checkout",
        "every AGENTS.md-recorded check command runs green from the gate"
      ],
      "commit": "docs: record the 0.1.0 surface and checks"
    },
    {
      "id": "P10",
      "title": "Mismatch observation fidelity",
      "outcome": "The engine's messageMismatch observation reflects what omp actually emits: the comparison between the reassembled message and the message_end frame's delivered message excludes the metadata fields omp stamps only at completion (completedAt, and any sibling field audited to be end-only), so a reassembly faithful to the streamed deltas no longer reports a mismatch on every completed stream, while a genuine divergence between the stream and the end frame still fires.",
      "dependsOn": [
        "P9"
      ],
      "ownedPaths": [
        "OmpRpc/Engine.lean",
        "OmpRpc/Message.lean",
        "tests/engine/",
        "tests/message/"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "branch": "wi/p10-mismatch",
      "evidence": [
        "tests/engine/run.sh: a captured-shape scenario — deltas faithful to the stream, the end frame carrying an end-only completedAt — produces messageDelivered without a messageMismatch outcome, where the same shape at the pre-item revision produces the mismatch (deterministic red, no race involved)",
        "tests/engine/run.sh: a genuine divergence control — the end frame's content differing from the assembled stream — still fires messageMismatch",
        "the field audit that classifies completedAt as end-only is stated in the record with the observed basis (message_start and text_delta/text_end partials never carry it), not asserted",
        "the full gate green after the fix"
      ],
      "commit": "fix: compare reassembly against what omp streams, not what it stamps"
    },
    {
      "id": "P11",
      "title": "Async long-lived session driver",
      "outcome": "The library provides the wide async driving primitives for a long-lived omp session: the full tier-1 command surface (prompts, steers, follow-ups, aborts, bash, subagent operations) submitted at any time over one child process with an arbitrary session lifetime, each command id-correlated with exactly-once completion and out-of-order safe, with non-blocking submission and observation; settlement stretches stay open across steering activity, teardown waits for the final settle, per-command typed failures leave the session reusable, and abort/cancel semantics hold. The library ships no connector, no workflow, and no driving policy — consumers build those on this substrate.",
      "dependsOn": [
        "P10"
      ],
      "ownedPaths": [
        "OmpRpc/Converse.lean",
        "OmpRpc.lean",
        "tests/converse/"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "branch": "wi/p11-converse",
      "evidence": [
        "tests/converse/run.sh: deterministic interleaving scenarios — a steer submitted while a prompt is in flight keeps the settlement stretch open and reaches the model; a follow-up submitted before settle completes exactly once after the in-flight prompt; an abort mid-cycle leaves the session reusable for the next command",
        "tests/converse/run.sh: bash submitted and cancelled mid-flight completes or cancels exactly once without corrupting the session",
        "tests/converse/run.sh: a command failure of each typed class leaves the session reusable — the next command completes exactly once",
        "tests/converse/run.sh: teardown after the final settle only — a teardown attempt before the final settle is a typed refusal",
        "the full gate green, including every previously pinned area (the driver is layered over the engine, session and message surfaces)"
      ],
      "commit": "feat: add the async long-lived session driver"
    },
    {
      "id": "P12",
      "title": "Two-questions demo",
      "outcome": "A runnable demo program under demo/ spawns one omp child with the default model and, on that single long-lived session through the P11 driver, asks what the capital of France is and what a cow says in sequence, printing each answer as it arrives — the minimal demonstration that the library drives a real multi-prompt omp session end to end. The program is not a gate member: checks never call a model (AGENTS.md), so its evidence is a clean build in the flake plus a reported live run with a sanitized transcript.",
      "dependsOn": [
        "P11",
        "P13"
      ],
      "ownedPaths": [
        "demo/",
        "README.md"
      ],
      "profile": "Focused",
      "workflow": "build-first",
      "branch": "wi/p12-demo",
      "evidence": [
        "the demo package builds in the flake (nix develop -c lake build covers the demo target)",
        "a reported live run: one child, two prompts in sequence, both answers printed, clean drain and exit; transcript sanitized per AGENTS.md before any reference lands",
        "README gains a short example section pointing at the demo and its run command"
      ],
      "commit": "feat: add the two-questions demo"
    },
    {
      "id": "P13",
      "title": "Cross-submit settlement repair",
      "outcome": "The Converse driver's settlement bookkeeping is immune to omp's deferred session_settled twin across submits: after a settled session is re-armed by a new prompt submission, the deferred twin (observed live on omp v19.6.1 — it arrives after the submit and can precede the new prompt's ack) does not settle the brand-new stretch; the new stretch settles only on its own prompt's terminal outcome, and a caller is never told a prompt settled that omp has not started. The cross-submit ordering is pinned by a new CV scenario red at the pre-fix state; all existing CV scenarios and the full gate hold.",
      "dependsOn": [
        "P11"
      ],
      "ownedPaths": [
        "OmpRpc/Converse.lean",
        "OmpRpc/Engine.lean",
        "tests/converse/"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "branch": "wi/p13-settle-repair",
      "evidence": [
        "tests/converse/run.sh: a cross-submit scenario — settled observed, then a re-arming submit, then the deferred session_settled twin arriving (before the new prompt's ack) — does not close the new stretch, where the same ordering at the pre-fix revision reports the false settle (deterministic red, built from the wire capture the P12 demo escalation preserved)",
        "tests/converse/run.sh: the new stretch still settles on its own prompt's terminal outcome, and teardown before that settle remains the typed refusal",
        "no regression: CV1–CV26 and the full gate green after the fix"
      ],
      "commit": "fix: keep the deferred settlement twin from closing a re-armed stretch"
    },
    {
      "id": "P14",
      "title": "Scoped spawn adoption",
      "outcome": "The transport's child lifecycle uses leanin v0.17.0's scoped spawn bracket (`Process.withSpawn`/`withSpawnPinned`, contracts SS1–SS4), so kill-and-await on every exit path is guaranteed by leanin rather than hand-verified by the caller: the P9-era caller-side reap scaffolding the bracket subsumes (terminate bookkeeping and typed kill/wait plumbing whose only job was that guarantee) is removed, while the Session hook surface and every TX contract hold unchanged. The conductor bumps the pin to v0.17.0 as its acceptance delta first (our used surface — spawn, kill, wait, stdin, stdout — is unchanged between v0.15.0 and v0.17.0; everything else in the release is additive), and this item adopts the bracket on the bumped pin.",
      "dependsOn": [
        "P13"
      ],
      "ownedPaths": [
        "packages/transport-leanin",
        "tests/transport",
        "packages/transport-leanin/lake-manifest.json",
        "tests/transport/lake-manifest.json"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "branch": "wi/p14-scoped-spawn",
      "evidence": [
        "tests/transport/run.sh: TX1–TX11 green on the adopted bracket, including the live TX9 handshake and the TX10 teardown-stress semantics (no release without a completed reap — now guaranteed by the bracket, still asserted by the check)",
        "the transport contract record states which caller-side reaping scaffolding the bracket subsumes and what remains caller-owned",
        "the full gate green after the adoption"
      ],
      "commit": "refactor: adopt the scoped spawn bracket for transport children"
    },
    {
      "id": "P15",
      "title": "Session rename, one-shot retirement",
      "outcome": "The long-lived driver is the library's session: `OmpRpc/Converse.lean` is renamed `OmpRpc/Session.lean` with every Converse-prefixed name moved to Session-prefixed names (module, facade, `ConverseState`, `ConverseEvent`, `ConverseError`, hooks type, call sites, demo, README), and the one-shot prompt-per-child lifecycle surface is removed — the transport's `runSession` bracket program is rewritten on the renamed driver's startup/teardown primitives, the old `tests/session/` area (one-shot SE1–SE5) retires with its surface, and `tests/converse/` becomes the session area with its scenario ids renumbered to the area prefix.",
      "dependsOn": [
        "P11",
        "P14"
      ],
      "ownedPaths": [
        "OmpRpc/",
        "OmpRpc.lean",
        "packages/transport-leanin/",
        "tests/converse/",
        "tests/session/",
        "demo/"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "branch": "wi/p15-session-rename",
      "evidence": [
        "clean cutover: no Converse-prefixed names and no one-shot surface remain (grep-census zero on both)",
        "the renamed session area's full check suite green with renumbered ids, cross-references in other contract records updated",
        "transport TX contracts green against the rewritten bracket program",
        "README and facade documentation naming `OmpRpc.Session` only"
      ],
      "commit": "refactor: name the long-lived driver Session and retire the one-shot lifecycle"
    },
    {
      "id": "P16",
      "title": "leanin 0.18.0 integration",
      "outcome": "The transport builds on leanin v0.18.0: the child's stdout JSONL is read through `BufReader.readLine` (delimiter-delimited read with mandatory cap and suffix retention), the hand-rolled `LineBuffer` module is deleted, and every TX contract holds with the read budget mapped to the cap as a stated, typed outcome.",
      "dependsOn": [
        "P15"
      ],
      "ownedPaths": [
        "packages/transport-leanin/",
        "tests/transport/"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "branch": "wi/p16-leanin-018",
      "evidence": [
        "tests/transport/run.sh green with LineBuffer deleted (grep-census zero)",
        "the transport contract record states the budget-to-cap mapping and the EOF policy against recvUntil's documented semantics (RU1–RU6)",
        "the full gate green on the bumped pin with regenerated manifests"
      ],
      "commit": "refactor: read JSONL with leanin BufReader on the 0.18.0 pin"
    },
    {
      "id": "P17",
      "title": "Session driver in machine form",
      "outcome": "The session driver compiles to `async def` machines with a typed raise channel (leanin#183's `raises E` parameterization): the ok/error matching at the driver's CPS boundaries collapses into raise/catch, typed refusals survive as the machine's raise type, and every session contract replays green in machine form. `race2` with exactly-once loser settlement is evaluated against the awaiting-gate mechanism and adopted only if the contract surface simplifies without loss.",
      "dependsOn": [
        "P16"
      ],
      "ownedPaths": [
        "OmpRpc/",
        "tests/session/"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "branch": "wi/p17-machine-form",
      "evidence": [
        "every renumbered session contract green against the machine-form driver",
        "a stated match-count census for the driver layer before and after, per the methodology spike's instrument",
        "the awaiting-gate decision (adopt race2 or keep the mechanism) recorded with its rationale either way",
        "the full gate green"
      ],
      "commit": "refactor: compile the session driver to machine form"
    },
    {
      "id": "P18",
      "title": "stdio REPL demo",
      "outcome": "`demo/Repl.lean` reads questions from the program's own stdio — leanin #182's self-stdio carriers — and answers each through one live omp session on the renamed driver, ending on an empty line or EOF with settle-guarded teardown. A check drives it over pipes with a scripted fake omp child (no model call); a live run against real omp is a reported smoke with a sanitized transcript.",
      "dependsOn": [
        "P17"
      ],
      "ownedPaths": [
        "demo/"
      ],
      "profile": "Focused",
      "workflow": "build-first",
      "branch": "wi/p18-repl-demo",
      "evidence": [
        "a clean flake build of the demo",
        "a pipe-driven check against a scripted fake child: question in, answer line out, empty line ends with clean teardown",
        "a reported live run with a sanitized transcript",
        "a README example section with the run command"
      ],
      "commit": "feat: add the stdio REPL demo"
    },
    {
      "id": "P19",
      "title": "CI gate workflow",
      "outcome": "A GitHub Actions workflow runs the repository gate on push and on pull requests: `tests/gate/run.sh` over every model-free check area, with the transport area's live-omp handshake (TX9) skipping gracefully when no `omp` binary is present, and the skip recorded honestly rather than silently green. CI performs no model calls and requires no omp installation.",
      "dependsOn": [
        "P16"
      ],
      "ownedPaths": [
        ".github/workflows",
        "tests/transport/run.sh",
        "tests/transport/TransportCheck.lean"
      ],
      "profile": "Focused",
      "workflow": "build-first",
      "branch": "wi/p19-ci-gate",
      "evidence": [
        "an observed workflow run on the pull request: gate green with the transport live check skipped for absence of omp, and the skip stated in the run output",
        "the transport contract record states the skip condition as part of the check's environment contract, not a silent pass",
        "the workflow file contains no secret-bearing steps and runs only the flake gate"
      ],
      "commit": "ci: run the repository gate on push and pull requests"
    },
    {
      "id": "P20",
      "title": "Streaming delta surfacing and streaming REPL",
      "outcome": "The session driver surfaces assistant message deltas as they arrive — `text_delta`/`thinking_delta` fragments already carried by the wire and reassembled by the engine become `SessionEvent` values the caller observes at pump time — and the stdio REPL streams each answer's text fragment-by-fragment as it is delivered, reconciling to the full message text at the end frame. The delta transcript over a fake child is pinned; the live streaming run is reported, not gated.",
      "dependsOn": [
        "P18"
      ],
      "ownedPaths": [
        "OmpRpc/Engine.lean",
        "OmpRpc/Session.lean",
        "tests/engine",
        "tests/session",
        "demo/Repl.lean",
        "demo/repl_check",
        "tests/transport/TransportCheck.lean",
        "tests/message/MessageCheck.lean"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "branch": "wi/p20-streaming",
      "evidence": [
        "a fake-child scenario emitting text_delta frames whose red at the item's base is the absence of any delta event at pump time, pinned green after surfacing",
        "the reconciliation contract: a streamed transcript that ends exactly at the end frame's full text, with a divergence case exercised against the mismatch machinery",
        "repl_check scenarios extended for streamed fragments; a reported live streaming run with a sanitized transcript"
      ],
      "commit": "feat: stream assistant message deltas through the session driver"
    },
    {
      "id": "P21",
      "title": "Typed completion accessors over command responses",
      "outcome": "Every non-prompt command's completion surfaces as a typed value instead of a raw frame: `SessionEvent.completed` gains typed accessors binding each tier-1 command's response frame to its existing payload type (get_state to `SessionState`, get_subagents to its payload, follow_up/steer/bash/abort acks to their typed shapes), with the raw frame retained alongside for forward compatibility; unparseable responses surface as a typed failure naming the command and the parse refusal. The mapping is pinned per command by fake-child scenarios; a response frame that does not decode is a red at the item's base.",
      "dependsOn": [
        "P20"
      ],
      "ownedPaths": [
        "OmpRpc/Session.lean",
        "tests/session"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "branch": "wi/p21-completions",
      "evidence": [
        "per-command fake-child scenarios binding each accessor to its payload type (both operands asserted, not sign checks)",
        "a decode-refusal scenario red at base: a malformed response frame for a typed command currently completes as a raw frame, then surfaces as a typed failure",
        "the full gate green with every existing session scenario holding"
      ],
      "commit": "feat: bind command completions to typed response payloads"
    },
    {
      "id": "P22",
      "title": "Session attach and resume",
      "outcome": "The library offers attach-to-existing-session: a driver entry point that takes an omp session id and a rehydrated driver state (pending commands, settlement stretches, message assemblies serializable from the shipped state types), binds it to a freshly spawned child bound to that session id, and resumes event flow without re-submitting in-flight work. Teardown-after-attach obeys the same final-settle guard as a fresh session. The attach path is pinned against a fake child serving a mid-flight transcript; a resume onto a child that has never seen the session id is a typed failure.",
      "dependsOn": [
        "P21"
      ],
      "consumes": [],
      "ownedPaths": [
        "OmpRpc/Session.lean",
        "OmpRpc/Engine.lean",
        "OmpRpc/Message.lean",
        "tests/session",
        "tests/engine"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "branch": "wi/p22-attach",
      "evidence": [
        "a fake-child scenario serving a mid-session transcript whose red at base is the absence of any attach entry point (new surface, base-absence probe)",
        "typed refusal for attach onto a child without the session id, red at base",
        "teardown-after-attach obeys the final-settle guard: a pinned scenario reusing the existing CV/SS settlement semantics",
        "state rehydration round-trips through serialization and back"
      ],
      "commit": "feat: attach to an existing omp session with rehydrated driver state"
    },
    {
      "id": "P23",
      "title": "Typed envelope observer for tier-3 events",
      "outcome": "Frames outside the two typed tiers — the vocabulary observed in live captures: model_changed, thinking_level_changed, retry_fallback_applied/succeeded, auto_retry_start/end, extension_ui_request — surface through a typed envelope constructor naming the event kind with its raw JSON payload, so an application can react to them by pattern match without parsing raw JSON; genuinely unknown kinds keep the existing envelope. The observer is additive: no existing event changes, all tier-1/2 decoding unchanged.",
      "dependsOn": [
        "P21"
      ],
      "ownedPaths": [
        "OmpRpc/Engine.lean",
        "OmpRpc/Session.lean",
        "tests/engine",
        "tests/session"
      ],
      "overlap": "advisory",
      "overlapNote": "both P22 and P23 extend Engine/Session inductives; the conductor merges concurrent edits at acceptance and re-gates",
      "profile": "Standard",
      "workflow": "build-first",
      "branch": "wi/p23-envelope",
      "evidence": [
        "fake-child scenarios per observed kind binding the envelope constructor to its kind tag and payload",
        "an unknown-kind scenario proving the existing envelope still catches what the observer does not name",
        "additive-only: every existing engine and session scenario green unmodified except compile-only renderer arms"
      ],
      "commit": "feat: name tier-3 protocol events in a typed envelope observer"
    },
    {
      "id": "P24",
      "title": "Driver wait combinators",
      "outcome": "The driver offers predicate-await combinators over the event queue — await the next event matching a predicate, await a specific correlation id's completion, await a prompt's settlement — each with the existing exactly-once and stale-completion semantics, non-blocking submission unchanged. The combinators ride the driver surface P22 extends; a scenario proves an awaiting caller observes exactly the events the queue carried, in order, with no duplication.",
      "dependsOn": [
        "P22"
      ],
      "ownedPaths": [
        "OmpRpc/Session.lean",
        "tests/session"
      ],
      "profile": "Focused",
      "workflow": "build-first",
      "branch": "wi/p24-waits",
      "evidence": [
        "predicate-await scenarios over a scripted queue: order preserved, exactly-once per event, no duplication",
        "an await on a never-matching predicate combined with teardown surfaces the typed refusal rather than hanging"
      ],
      "commit": "feat: add predicate-await combinators over the session event queue"
    },
    {
      "id": "P25",
      "title": "Transport shim contract (bidirectional stream)",
      "outcome": "The session driver's transport abstraction is the library's own documented contract: the HookInterface operations (spawn a frame source, write bytes, read a capped line, close the write side, tear down) are stated transport-neutrally in the driver's public documentation with the readLine cap/EOF semantics any implementation must satisfy, the child-spawn vocabulary in driver docs is rewritten to transport-neutral wording, and a second HookInterface implementation over a scripted bidirectional stream (no child process) runs the existing fake-child scenarios green through the same gate. A concrete NATS (or other) shim remains application-side: this item proves the abstraction by example, not by shipping a broker client.",
      "dependsOn": [
        "P24"
      ],
      "ownedPaths": [
        "OmpRpc/Session.lean",
        "packages/transport-leanin",
        "tests/session",
        "tests/transport"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "branch": "wi/p25-shim",
      "evidence": [
        "the stream HookInterface implementation drives the existing fake-child scenario corpus green (same scenarios, no process spawned)",
        "census: no child-spawn vocabulary in the driver's public docstrings; the transport-neutral contract stated where the hooks are documented",
        "the readLine cap/EOF contract from P16 stated as the shim contract and pinned by a stream scenario exercising cap refusal and EOF mid-transcript"
      ],
      "commit": "docs: state the transport shim contract over HookInterface"
    },
    {
      "id": "P26",
      "title": "Pluggable spawn plans (sandbox wrappers)",
      "outcome": "A caller spawns omp through a wrapper with arbitrary calling semantics: `SessionRunConfig` carries `spawn : SpawnPlan` — `.omp options` renders as today (the default, byte-identical behavior) and `.custom argv env` passes a pre-rendered command verbatim (argv includes the program; the library never interprets it; no separate program field) — and `openChild` takes the plan instead of rendering internally. The RPC-mode flag-refusal checks remain available as a utility a wrapper author may apply. The `.omp` path is pinned byte-identical to today by the existing spawn golden tests; the `.custom` path is pinned by fake-child scenarios with a wrapper-shaped argv (a scripted fake wrapper standing in for a sandbox launcher), including env-merge behavior and the wrapper's own spawn-failure surfacing as the typed `SessionError.hookFailed`-family failure.",
      "dependsOn": [
        "P25"
      ],
      "ownedPaths": [
        "packages/transport-leanin",
        "OmpRpc/Spawn.lean",
        "OmpRpc/Session.lean",
        "tests/spawn",
        "tests/transport",
        "demo/Repl.lean",
        "demo/SessionDemo.lean"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "branch": "wi/p26-spawnplans",
      "evidence": [
        "spawn golden tests green unmodified on the .omp path (byte-identical render)",
        "fake-child scenarios driving a .custom plan through a scripted wrapper argv, pinning env merge and typed spawn-failure surfacing",
        "an attach (P22) scenario taking a .custom plan, pinning the composition",
        "the RPC-mode refusal utility pinned: applied to a .custom argv containing an @file argument, it refuses"
      ],
      "commit": "feat: add pluggable spawn plans for sandbox wrappers"
    },
    {
      "id": "P27",
      "title": "leanin 0.20.0 pin bump",
      "outcome": "Both lake-manifest.json files materialize leanin v0.20.0 (fresh fetch, rev stated in the report), the full gate runs green on the bumped pin including the live TX9 handshake, and both demo targets build. Verified before the bump: the consumed surface (Io.recvRaw, Io.recvTimeoutAfterSubmitWithCompletion, Io.withdrawTicket, Runtime.deadlineCell, Process.withSpawn/Pinned, Runtime.select) exists unchanged at the tag; Pinned.race2 is deleted but never adopted by this repository.",
      "dependsOn": [
        "P26"
      ],
      "ownedPaths": [
        "lakefile.lean",
        "lake-manifest.json",
        "packages/transport-leanin/lakefile.lean",
        "packages/transport-leanin/lake-manifest.json",
        "packages/transport-leanin/OmpRpcTransport/LeanIn/Child.lean",
        "tests/session/lakefile.lean",
        "tests/session/lake-manifest.json",
        "demo/lake-manifest.json",
        "tests/chunk/lake-manifest.json",
        "tests/engine/lake-manifest.json",
        "tests/message/lake-manifest.json",
        "tests/spawn/lake-manifest.json",
        "tests/wire/lake-manifest.json",
        "tests/transport/lake-manifest.json"
      ],
      "profile": "Focused",
      "workflow": "build-first",
      "branch": "wi/p27-leanin-020",
      "evidence": [
        "both manifests name the v0.20.0 rev with inputRev v0.20.0 and the materialized .lake/packages/leanin HEAD equals it",
        "tests/gate/run.sh green on the bumped pin including TX9 and the transport stress",
        "demo builds and both demo binaries run"
      ],
      "commit": "chore: bump leanin to v0.20.0"
    },
    {
      "id": "P28",
      "title": "Trace-harness spike (machine-form census)",
      "outcome": "A scratch-only investigation: leanin's tracePair harness records one of our transport TX scenarios and replays it byte-exact against a machine-form rewrite, and a census of the transport package and demos names every remaining CPS plumbing form (hand-rolled mirrors, EAsync plumbing, hook CPS callbacks) with a recommendation of which P29 rewrites and which stay. No delivery code, no repository surface changed.",
      "dependsOn": [
        "P27"
      ],
      "ownedPaths": [
        "ROADMAP.md"
      ],
      "profile": "Focused",
      "workflow": "build-first",
      "branch": "wi/p28-trace-spike",
      "evidence": [
        "tracePair records and replays one TX scenario with zero divergence",
        "the census names each CPS form with its module and line anchors",
        "the recommendation lists rewrites with their pay justification and non-rewrites with their reason"
      ],
      "commit": "spike: census CPS forms against the trace harness"
    },
    {
      "id": "P29",
      "title": "Machine-form cutover for transport and demos",
      "outcome": "The forms the spike says pay are compiled to async def machines with typed raises: the transport package's hook plumbing and the demos' hand-rolled mirrors become machine entries or adopted self-stdio contracts, the P17 visibility workaround is deleted, and the full gate plus both demo live runs stay green. Owned paths come from P28's spike; anything outside them is asked for first.",
      "dependsOn": [
        "P28"
      ],
      "ownedPaths": [
        "packages/transport-leanin",
        "demo/Repl.lean",
        "demo/SessionDemo.lean",
        "OmpRpc/Session.lean",
        "tests/transport"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "branch": "wi/p29-machine-cutover",
      "evidence": [
        "the spike's recommended rewrites are compiled machines with byte-identical trace replay",
        "the P17 helper-visibility workaround no longer exists in the source",
        "the full gate green and both demo live runs green on the cutover tree"
      ],
      "commit": "refactor: compile transport and demos to machine form"
    },
    {
      "id": "P30",
      "title": "leanin 0.21.0 pin bump",
      "outcome": "Every leanin package checkout in the repository materializes v0.21.0, verified by git HEAD against the tag rather than manifest declaration, with the full gate including the live handshake and the 100-cycle teardown stress green and both demo live runs green on the bumped pin.",
      "dependsOn": [
        "P29"
      ],
      "ownedPaths": [
        "packages/transport-leanin/lake-manifest.json",
        "packages/transport-leanin/lakefile.lean",
        "demo/lake-manifest.json",
        "lakefile.lean",
        "lake-manifest.json",
        "tests/transport/lake-manifest.json",
        "tests/transport/lakefile.lean",
        "tests/message/lake-manifest.json",
        "tests/message/lakefile.lean",
        "tests/session/lake-manifest.json",
        "tests/session/lakefile.lean",
        "tests/engine/lake-manifest.json",
        "tests/engine/lakefile.lean",
        "tests/chunk/lake-manifest.json",
        "tests/chunk/lakefile.lean",
        "tests/wire/lake-manifest.json",
        "tests/wire/lakefile.lean",
        "tests/spawn/lake-manifest.json",
        "tests/spawn/lakefile.lean"
      ],
      "profile": "Focused",
      "workflow": "build-first",
      "branch": "wi/p30-leanin021",
      "evidence": [
        "every package checkout's materialized .lake/packages/leanin HEAD equals the v0.21.0 tag commit, verified by git",
        "the full gate green including the live TX9 handshake and the 100-cycle TX10 stress on the bumped pin",
        "both demo live runs green on the bumped pin"
      ],
      "commit": "build: bump leanin to v0.21.0"
    },
    {
      "id": "P31",
      "title": "Compiled-finalizer flip for runSession",
      "outcome": "runSession is a machine-form async def declaring a top-level `finally do` terminate, the CPS Async.«finally» shell is deleted, the transport suite and full gate stay green, and the flip is pinned by a tracePair record of the pre-flip CPS form replayed byte-exact against the machine form with finalizer-shape pairing.",
      "dependsOn": [
        "P30"
      ],
      "ownedPaths": [
        "packages/transport-leanin/OmpRpcTransport/LeanIn/Child.lean",
        "tests/transport"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "branch": "wi/p31-finally-flip",
      "evidence": [
        "tracePair: a record of the pre-flip CPS runSession form replays byte-exact against the machine form, arms equal, zero divergence, finalizer-shape pairing included",
        "tests/transport/run.sh green with the CPS shell deleted and no Async.«finally» reference remaining",
        "sc-omp-rpc-lean#4 updated at landing citing leanin#205 as landed, with the keep-list re-census recorded"
      ],
      "commit": "refactor: declare runSession termination as a compiled finally"
    },
    {
      "id": "P32",
      "title": "openChild race as a machine",
      "outcome": "openChild's delivery-versus-bracket race is rewritten as a machine with the documented first-wins RawCell idiom, or the CPS form is kept with a recorded tracePair-based reason — decided by the planner on the evidence, with the transport suite and full gate green either way.",
      "dependsOn": [
        "P31"
      ],
      "ownedPaths": [
        "packages/transport-leanin/OmpRpcTransport/LeanIn/Child.lean",
        "tests/transport"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "branch": "wi/p32-openchild-race",
      "evidence": [
        "the planner's keep-versus-flip decision recorded with the tracePair pairing evidence both ways",
        "tests/transport/run.sh green: launch-failure detail mapping and ESRCH-tolerant settlement pinned unchanged either way",
        "the full gate green on the decided form"
      ],
      "commit": "refactor: race child delivery as a machine entry"
    },
    {
      "id": "P33",
      "title": "leanin 0.22.1 pin bump",
      "outcome": "Every leanin package checkout in the repository materializes v0.22.1, verified by git HEAD against the tag commit rather than manifest declaration, with the full gate including the live handshake and the 100-cycle teardown stress green, both demo live runs green on the bumped pin, and the README pin line stating v0.22.1.",
      "dependsOn": [
        "P32"
      ],
      "ownedPaths": [
        "packages/transport-leanin/lake-manifest.json",
        "packages/transport-leanin/lakefile.lean",
        "demo/lake-manifest.json",
        "lakefile.lean",
        "lake-manifest.json",
        "README.md",
        "tests/transport/lake-manifest.json",
        "tests/transport/lakefile.lean",
        "tests/message/lake-manifest.json",
        "tests/message/lakefile.lean",
        "tests/session/lake-manifest.json",
        "tests/session/lakefile.lean",
        "tests/engine/lake-manifest.json",
        "tests/engine/lakefile.lean",
        "tests/chunk/lake-manifest.json",
        "tests/chunk/lakefile.lean",
        "tests/wire/lake-manifest.json",
        "tests/wire/lakefile.lean",
        "tests/spawn/lake-manifest.json",
        "tests/spawn/lakefile.lean"
      ],
      "profile": "Focused",
      "workflow": "build-first",
      "branch": "wi/p33-leanin0221",
      "evidence": [
        "every package checkout's materialized .lake/packages/leanin HEAD equals the v0.22.1 tag commit, verified by git",
        "the full gate green including the live TX9 handshake and the 100-cycle TX10 stress on the bumped pin",
        "both demo live runs green on the bumped pin"
      ],
      "commit": "build: bump leanin to v0.22.1"
    },
    {
      "id": "P34",
      "title": "Machine-typed hook interface and bracket-settlement flip",
      "outcome": "HookInterface's fields are typed on the consumer awaitable route per leanin#226's endorsed guidance with no CPS two-continuation callbacks remaining; makeHooks implements each hook as a compiled async def entry; terminateChild becomes a compiled async def awaiting the spawned bracket task's settlement (leanin#225); hookEAsync, runHookAction, ioAct and captureError are deleted from the transport and demos; the transport suite and full gate stay green, the flip is pinned by a tracePair record of the pre-flip form replayed byte-exact against the machine form, both demos live-run green, and sc-omp-rpc-lean#4 is updated at landing.",
      "dependsOn": [
        "P33"
      ],
      "ownedPaths": [
        "OmpRpc/Session.lean",
        "packages/transport-leanin/OmpRpcTransport/LeanIn/Child.lean",
        "packages/transport-leanin/OmpRpcTransport/LeanIn/Stream.lean",
        "demo/Repl.lean",
        "demo/SessionDemo.lean",
        "tests/transport",
        "tests/session/SessionCheck.lean"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "branch": "wi/p34-hook-machines",
      "evidence": [
        "tracePair: a record of the pre-flip CPS hook and terminate form replays byte-exact against the machine form, arms equal, zero divergence",
        "census zero: hookEAsync, runHookAction, ioAct and captureError absent from the transport and demos; HookInterface has no CPS continuation fields",
        "the transport suite green (live TX9 handshake and 100-cycle TX10 stress included), the full gate green, and both demos live-run green",
        "sc-omp-rpc-lean#4 updated at landing citing leanin#225 and leanin#226 as landed with the seam re-census"
      ],
      "commit": "refactor: compile the hook interface to machine entries"
    },
    {
      "id": "P35",
      "title": "Transport check harness in machine form",
      "outcome": "TransportCheck.lean and RaceTraceDriver.lean drive the fake-child scenarios through compiled async def entries instead of CPS EAsync/hookEAsync drivers, the transport suite (TX1-TX17, SX1-SX4 and the record/replay checks) stays green with every pinned assertion unchanged in substance, and the harness census is zero.",
      "dependsOn": [
        "P34"
      ],
      "ownedPaths": [
        "tests/transport/TransportCheck.lean",
        "tests/transport/RaceTraceDriver.lean"
      ],
      "profile": "Focused",
      "workflow": "build-first",
      "branch": "wi/p35-harness-machines",
      "evidence": [
        "tests/transport/run.sh green with every scenario id passing",
        "census zero of hookEAsync, runHookAction, ioAct and EAsync do drivers in the two files",
        "the full gate green"
      ],
      "commit": "test: compile the transport harness to machine form"
    },
    {
      "id": "P36",
      "title": "Byte-stream intake machine",
      "outcome": "Line framing under the 1 MiB cap and EOF remainder, v2 chunk reassembly, frame decode and engine intake run as one stateful machine over raw child-stdout bytes: the transport's read hook yields byte chunks, the driver's pump consumes them incrementally, and the same events and typed failures (parse recovery, chunk reassembly, cap refusal) are produced with byte-split-boundary independence pinned against a record of the current line-shaped behaviour.",
      "dependsOn": [
        "P34"
      ],
      "ownedPaths": [
        "OmpRpc",
        "packages/transport-leanin/OmpRpcTransport/LeanIn/Child.lean",
        "packages/transport-leanin/OmpRpcTransport/LeanIn/Stream.lean",
        "packages/transport-leanin/OmpRpcTransport/LeanIn.lean",
        "tests/transport",
        "tests/session",
        "tests/chunk",
        "tests/engine",
        "tests/message"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "branch": "wi/p36-stream-machine",
      "evidence": [
        "split-boundary evidence: the same frame stream delivered in arbitrary byte chunk splits produces identical events and settle/teardown behaviour, pinned by a byte-exact replay",
        "the 1 MiB line cap, EOF remainder, chunk reassembly and parse-recovery semantics pinned unchanged by the existing suites",
        "the full gate green on the converted pipeline"
      ],
      "commit": "refactor: consume the child byte stream in one machine"
    },
    {
      "id": "P37",
      "title": "Shared carrier-loop executable scaffold",
      "outcome": "One shared executable scaffold in the transport package owns the LeanIn carrier-loop and executor setup, program execution and typed-error reporting, and both demos' main functions become thin calls to it with their duplicated captureError and withCarrierLoop/runOn boilerplate deleted; the demo package builds, the repl contract check and gate stay green, and both demos live-run green.",
      "dependsOn": [
        "P34"
      ],
      "ownedPaths": [
        "packages/transport-leanin/OmpRpcTransport/LeanIn/Runner.lean",
        "packages/transport-leanin/OmpRpcTransport/LeanIn.lean",
        "demo/Repl.lean",
        "demo/SessionDemo.lean",
        "tests/transport/transport-contract.md"
      ],
      "profile": "Focused",
      "workflow": "build-first",
      "branch": "wi/p37-exe-scaffold",
      "evidence": [
        "both demo mains call the shared scaffold and no captureError or withCarrierLoop duplication remains in demo/",
        "demo/repl_check/run.sh green and the full gate green",
        "both demos live-run green"
      ],
      "commit": "refactor: share the carrier-loop executable scaffold"
    },
    {
      "id": "P9",
      "title": "Transport child reaping",
      "outcome": "Every child the transport spawns is killed and awaited on every path — success and error — with kill and wait failures surfaced as typed errors rather than discarded, so releasing the loop never finds a live owned child and the gate passes deterministically across repeated runs.",
      "dependsOn": [
        "P7"
      ],
      "ownedPaths": [
        "packages/transport-leanin/",
        "tests/transport/"
      ],
      "profile": "Standard",
      "workflow": "build-first",
      "branch": "wi/p9-reaping",
      "evidence": [
        "tests/transport/run.sh: a teardown stress repetition — consecutive spawn, exercise and terminate cycles — completes with no loop-release guard exception",
        "tests/transport/run.sh: a deterministic mid-session write failure driven through the public runner returns the typed write failure after reaping the child, with the loop releasing cleanly",
        "the transport's terminate contract in packages/transport-leanin/OmpRpcTransport/LeanIn/Child.lean: wait failures surface as typed errors, kill failures surface beside an unresolved wait, and a kill refusal beside a resolved wait stays silent; tests/transport/run.sh pins terminate after a self-exited child completing without error",
        "the full gate green on consecutive runs after the fix; the pre-fix loop-release guard refusal measured at about 5% per cycle and 180/180 across the 9-run no-reap reconstruction, and the post-fix instrument is the 100-cycle TX10 stress, green across 700 recorded cycles"
      ],
      "commit": "fix: reap transport children on every path"
    }
  ]
}
```
