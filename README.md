# sc-omp-rpc-lean

A Lean 4 library for driving omp sessions over `omp --mode rpc`: a pure model of the
protocol — the frame values, the wire codecs, and the session engine — and a concrete
implementation that carries the protocol over child stdio — spawning `omp` as a
subprocess or through a custom spawn plan (a sandbox wrapper, say) — or over a scripted
bidirectional stream, all through [LeanIn](https://github.com/scidonia/leanin).

The core package models the protocol as a pure state machine. Its protocol model
(`OmpRpc.Value`, `OmpRpc.Message`, `OmpRpc.Wire`, `OmpRpc.Chunk`, `OmpRpc.Spawn`,
`OmpRpc.Engine`) and `OmpRpc.Session`'s pure core are runtime-free: they invoke no `IO`
action and open no process. The session driver layer of `OmpRpc.Session` compiles to
LeanIn's compiled-machine form (`async def`/`raises`) over an injected hook interface, so
the core depends on LeanIn's compiled-machine layer; the process, pipes, and clock stay
under `packages/`. Commands, responses and events reach the model as JSON values and
leave it as a typed refusal or a state transition. Correlation by `id`, protocol
negotiation, oversized-frame reassembly, and the yield-versus-settled session lifecycle
are decisions the model makes, not behaviors a caller assembles.

The concrete implementation ships separately under `packages/`. It spawns `omp` with the
flags and environment a session needs, and carries the engine's emitted actions over the
child's stdin and stdout. Choosing it changes who owns the process, the pipes and the
clock, not what the library sends or accepts.

## Status

The 0.3.0 surface is complete. The root package ships the `OmpRpc` library: the root
module `OmpRpc` re-exports `OmpRpc.Value` (tier-1 protocol values), `OmpRpc.Message`
(tier-2 conversation content), `OmpRpc.Wire` (the JSONL frame codec), `OmpRpc.Chunk`
(v2 chunk reassembly), `OmpRpc.Spawn` (the spawn-options model, spawn plans, and the RPC-mode refusal
utility), `OmpRpc.Engine` (the
pure session engine), and `OmpRpc.Session` (the async long-lived session driver, with
predicate-await combinators — `awaitEvent`, `awaitCompletion`, `awaitPromptSettlement` —
over its event queue). The concrete
transport ships separately under `packages/transport-leanin` as `OmpRpcTransport.LeanIn`,
pinning [LeanIn](https://github.com/scidonia/leanin) at `v0.18.0`.

## Build

```sh
nix develop "path:$PWD" -c lake build
```

## Checks

Behavior is checked by seven areas under `tests/` — `wire`, `chunk`, `spawn`, `engine`,
`session`, `message`, `transport` — each self-contained, with its own `run.sh` and a
behavior contract at `tests/<area>/<area>-contract.md` that names the actor and the
boundary every check drives. The `spawn` area pins spawn plans (`SpawnPlan`, the
`refuseRpcFlags` utility) beside the renderer; the `transport` area checks the concrete
package against a fake child, against a scripted in-memory stream (SX1–SX4), and against
a scripted sandbox wrapper over `.custom` spawn plans (TX14–TX17), and includes a live
`omp --mode rpc` handshake with no model call. The gate
builds the library and runs every area in one command, exiting nonzero on the first
failure:

```sh
nix develop "path:$PWD" -c tests/gate/run.sh
```

## Example

`demo/SessionDemo.lean` drives one live multi-prompt session end to end through the
library and the LeanIn transport: one child, one long-lived session, prompts in sequence,
each answer printed as it arrives, then a clean drain and a typed exit. The optional
argument is the model pattern, passed to omp as its `--model` value; without it, omp's
configured default answers. Running it drives a real model, so it is not part of the
checks; only its build is. The transport carries the child's stdio by default; a
`SpawnPlan` (`.custom argv env`) can point the same session at a sandbox wrapper or any
program that speaks the rpc over its stdio.

```sh
cd demo
nix develop "path:$PWD/.." -c lake build
nix develop "path:$PWD/.." -c ./.lake/build/bin/session_demo
```

The run prints the questions and their answers and exits 0; the third only works because
the session carried the first two:

```text
Q1: What is the capital of France? Answer in one short sentence.
A1: The capital of France is Paris.
Q2: What sound does a cow make? Answer in one short sentence.
A2: A cow moos.
Q3: What do the previous two questions have in common? Answer in one short sentence.
A3: Both are simple factual questions unrelated to the repository.
```

`demo/Repl.lean` reads questions from the program's own stdio — LeanIn's self-stdio
carriers over its real stdin and stdout — and answers each through one live session,
streaming the model's deltas so the answer appears as it is generated, then printing the
reconciled line (`A<n>: ...`) from the end frame. An empty line or end of input ends
the loop; the child then tears down with a settle guard and the process exits 0. Like
`session_demo`, the optional argument is the model pattern, passed to omp as its `--model`
value; without it, omp's configured default answers. Interactive use on a terminal and
pipe-driven use both work.

```sh
cd demo
nix develop "path:$PWD/.." -c lake build
nix develop "path:$PWD/.." -c ./.lake/build/bin/repl
```

The REPL does not echo questions. With three questions typed on stdin, one per line, and
an empty line to end, its stdout is the three answer lines the live session returned:

```text
A1: The capital of France is Paris.
A2: A cow makes a mooing sound.
A3: Both are one-sentence factual answers, each naming a single well-known thing.
```

The demo's build is checked, and `demo/repl_check/run.sh` drives the REPL over pipes
against a scripted fake child with no model call (`nix develop "path:$PWD" -c bash
demo/repl_check/run.sh` from the repository root).

## License

Apache License 2.0. Copyright 2026 Scidonia Limited. See [LICENSE](LICENSE) and
[NOTICE](NOTICE).
