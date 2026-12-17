# Repository test decisions

## Toolchain

- Run every command that needs the toolchain through the flake, never an activated shell:
  `nix develop "path:$PWD" -c lake build` and
  `nix develop "path:$PWD" -c bash <check command>`. The shell provides the official Lean
  release that `lean-toolchain` names (4.35.0), a C compiler, and `libuv`'s headers,
  library and pkg-config metadata for the LeanIn transport package. Where the flake cannot
  be built, run the same commands with the toolchain `lean-toolchain` names and say which
  of the two ran.
- `nix develop "path:$PWD" -c lake build` builds the `OmpRpc` library, the default target:
  the root module `OmpRpc` plus every module under `OmpRpc/` that the `globs` in
  `lakefile.lean` pick up — `OmpRpc.Value`, `OmpRpc.Message`, `OmpRpc.Wire`,
  `OmpRpc.Chunk`, `OmpRpc.Spawn`, `OmpRpc.Engine`, and `OmpRpc.Session`, all re-exported
  by the root module. Everything under `tests/` and every package under `packages/` is
  outside that target; an executable or check outside the target is built by name.
- `lake build` is compilation evidence: the package loads and its Lean modules elaborate.
  It is not evidence that a frame decodes, a command correlates, or a child process is
  spawned as claimed.
- `nix flake check` checks the flake's outputs and the treefmt formatting on a clean tree.
  It builds no library and proves no behavior.

## Behavior

- Behavior evidence is executed checks under `tests/<area>/`, each recorded in this file
  with the area it covers and the command that runs it. A check drives a public entry
  point, names the actor and the boundary, and exits nonzero on a mismatch. A build, an
  import, or a type check cannot stand in for that evidence.
- Check areas, one line each with the command that runs it (through the flake, per the
  Toolchain section; each area's behavior detail lives in its
  `tests/<area>/<area>-contract.md`):
  - `wire`, the JSONL frame codec: `nix develop "path:$PWD" -c bash tests/wire/run.sh`
  - `chunk`, v2 chunk reassembly: `nix develop "path:$PWD" -c bash tests/chunk/run.sh`
  - `spawn`, the spawn-options renderer and spawn plans: `nix develop "path:$PWD" -c bash tests/spawn/run.sh`
  - `engine`, the pure session engine: `nix develop "path:$PWD" -c bash tests/engine/run.sh`
  - `session`, the session lifecycle driver: `nix develop "path:$PWD" -c bash tests/session/run.sh`
  - `message`, the tier-2 message codec: `nix develop "path:$PWD" -c bash tests/message/run.sh`
  - `transport`, the LeanIn transport incl. the live `omp` handshake:
    `nix develop "path:$PWD" -c bash tests/transport/run.sh`
  - the gate, which builds the library and runs every area above:
    `nix develop "path:$PWD" -c tests/gate/run.sh`
- Checks never call a language model or a network service. The protocol engine is
  exercised against scripted JSONL frame sequences and a fake child process that emits
  them. A live `omp --mode rpc` handshake check — ready frame, protocol negotiation,
  state, recoverable parse failure, clean shutdown, with no model call — runs as its own
  recorded check. An end-to-end prompt against a live model is a reported smoke run, never
  a contract gate.
- The concrete spawn package is checked against the real `omp` binary available on the
  machine: the check names the flags and environment it constructs and asserts the child's
  observable behavior.

## Fixtures

- Frame fixtures under `tests/` are hand-written JSONL, not captured transcripts. A
  capture that must reach a fixture is sanitised first: hostnames, resource identifiers,
  principal names, tokens, and every identifier they carry never land in this repository.
