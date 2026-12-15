# LeanIn transport behavior checks

The behavior checks under `tests/transport/` drive the public pure surfaces of
`packages/transport-leanin`: `OmpRpcTransport.LeanIn.Env` (environment merge,
`/proc/self/environ` parsing, and child-environment assembly) and
`OmpRpcTransport.LeanIn.LineBuffer` (JSONL line assembly over chunk reads). They are
deterministic, call no network, model, clock, or child process, and use inline Lean byte
literals — no fixture files exist yet. `tests/transport/run.sh` builds the library and
check executable and exits nonzero on any mismatch.

## Decision record

Fields shared by scenarios TX1–TX4; each scenario's own section states its actor,
boundary, given, when, and observable outcome.

- **Reachability: `new surface` for each of TX1–TX4.** Base observation at revision
  `df827a01ed9437ccfac522f63b678a5c6f7e5c48`: `packages/transport-leanin/` and
  `tests/transport/` do not exist, and no module named `OmpRpcTransport.*` or
  `OmpRpc.Transport.*` exists under any name — the environment-merge, parent-environ
  parse, line-assembly, and child-env boundaries are absent. Affirmative control for
  the same search at that revision: it finds the consumed core surfaces present —
  `SessionHooks`, `Session.run`, `Spawn.render`, `RenderedSpawn`, `encodeFrame`,
  `decodeFrame`, `Frame.get_state`. No cut is constructed; each contract runs green
  against the final bytes.
- **Mock shape:** no child process, network, model, or clock. Scenarios TX1–TX3 are
  pure assertions over the package's own public functions with inline Lean byte
  literals — S2 needs no fixture files (no `tests/transport/fixtures/` yet). TX4's only
  IO is the check reading `/proc/self/environ` (`IO.FS.readBinFile`) to compute its
  expectation, plus diagnostic printing.
- **Relational assertions:** exact `BEq` equality on the returned `List`/`Array`/
  `Except` values (constructor-level rendering for diagnostics only). Where TX4's
  expectation reuses `parseEnviron`/`merge`, that is not circular for the scenario's
  new content: TX1/TX2 pin those functions' semantics independently; TX4's new content
  is the IO glue (real file read, Except threading, `Array` conversion) against the
  actual parent environment.
- **Repository paths:** subject
  `packages/transport-leanin/OmpRpcTransport/LeanIn/Env.lean` and
  `packages/transport-leanin/OmpRpcTransport/LeanIn/LineBuffer.lean`; check source
  `tests/transport/TransportCheck.lean`; scenario record
  `tests/transport/transport-contract.md`; runner `tests/transport/run.sh`; package
  files `tests/transport/lakefile.lean`, `tests/transport/lean-toolchain`, generated
  `tests/transport/lake-manifest.json`.
- **Focused command (runs TX1–TX4 in one suite):** `nix develop "path:$PWD" -c
  tests/transport/run.sh` from the worktree root; exits nonzero on any mismatch. It
  builds the root library (`lake --dir ../.. build`), builds `transport_check`, and
  runs it; there is no fake child yet.
- **Scope fences:** the `EnvError.unreadable` IO-failure route is typed surface but
  unpinned — unobservable on a healthy Linux process without injecting a reader, and
  the reachable refusal (malformed entries) is pinned by TX2; `readParent` standalone is
  the same `parseEnviron` composition exercised through `childEnv` and is not
  separately pinned. No CRLF normalization exists; CR-as-content is pinned by the TX3
  case. UTF-8 validation is pinned only via the `malformedEntry` route.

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

### TX3 — feed/drain line assembly

- **Actor:** a check caller invoking `LineBuffer.empty`, `feed`, and `drain` from
  `transport_check`.
- **Boundary:** the public pure line-assembly surface of
  `OmpRpcTransport.LeanIn.LineBuffer`; the `(LineBuffer × List ByteArray)` results and
  `drain`'s list are the observable.
- **Given / Then (each a byte-literal chunk sequence):**
  - fragmented: `empty.feed "line"` → no lines, remainder `"line"`; then
    `.feed "\n"` on that buffer → lines `["line"]`, remainder empty;
  - coalesced: `empty.feed "a\nbb\nccc\n"` → lines `["a","bb","ccc"]`, remainder empty;
  - split mid-line: `empty.feed "a\nb"` → lines `["a"]`, remainder `"b"`; then
    `.feed "c\nd\n"` → lines `["bc","d"]`, remainder empty — fragmented and coalesced
    assemble identically;
  - remainder retained: `empty.feed "x"` then `.feed "y"` → no lines, remainder `"xy"`;
  - empty chunk: `buffer.feed ""` → unchanged buffer, no lines;
  - empty lines are lines: `empty.feed "a\n\nb\n"` → `["a","","b"]`;
  - CR is content: `empty.feed "a\r\nb\n"` → `["a\r","b"]` — no CR stripping;
  - drain: a buffer with remainder `"abc"` → `["abc"]`; a buffer with empty remainder →
    `[]`.
- **Why:** pins chunk-boundary independence, remainder retention, `\n`-only framing,
  and the lenient EOF remainder policy.

### TX4 — childEnv over the real parent environment

- **Actor:** a check caller invoking `childEnv` from `transport_check` in the real
  process environment.
- **Boundary:** the public `childEnv` entry point of `OmpRpcTransport.LeanIn.Env`; its
  `IO (Except EnvError (Array (String × String)))` result is the observable.
- **Given:** a `RenderedSpawn` constructed directly with
  `argv := ["omp","--mode","rpc"]` and `env := [("OMP_RPC_TXCHECK_XYZ","1")]` (a
  key absent from any normal environment, so the delta appends).
- **When:** the check reads `/proc/self/environ` itself, computes the expected value as
  `(parseEnviron bytes >>= merge · delta).toArray`, and calls `childEnv rendered`.
- **Then:** `childEnv rendered` is `.ok <expected array>`, exact equality — the delta
  key is appended after the inherited entries and the inherited entries match the real
  parent environment.
- **Why:** pins the IO glue — the real `/proc/self/environ` read, Except threading, and
  `Array` conversion — against the actual parent environment; the pure semantics it
  composes are pinned independently by TX1/TX2. The `unreadable` refusal route is
  fenced (see shared fields).
