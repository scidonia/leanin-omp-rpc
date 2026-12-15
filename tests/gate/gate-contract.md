# Repository gate

`tests/gate/run.sh` is the repository gate. From the repository root inside the flake
development shell, it runs:

```sh
nix develop "path:$PWD" -c tests/gate/run.sh
```

It first runs `lake build`, then runs every `tests/*/run.sh` in sorted area order while
skipping `tests/gate/` itself, and exits zero only when the build and every area succeed.

After the build and every check area pass, the gate runs its embedded scenario harness
for the behaviors below. The harness copies the tree into a throwaway directory outside
the repository, runs the gate on the unchanged copy as an affirmative control, then
injects a failing `tests/zzfail/run.sh` into a second copy and checks the gate refuses
it. The harness invokes those copies with `OMP_RPC_GATE_SELF_CHECK=0`, which runs only
the build and check areas so the copies do not recurse into the harness.

### G1 — Failing check area stops the gate and names the area

- **Actor:** A developer running the repository gate on a tree where one check area fails.
- **Boundary:** The exit status and output of `tests/gate/run.sh`.
- **Given:** A throwaway copy of the repository outside the repository, with an injected
  `tests/zzfail/run.sh` that prints `zzfail: injected failure marker` and exits 1.
- **When:** The gate runs in that copy (`OMP_RPC_GATE_SELF_CHECK=0 tests/gate/run.sh`).
- **Then:** The gate exits nonzero and its output names the failing area `zzfail` (and
  carries the injected marker showing the area was reached).
- **Why:** A broken check area fails the gate visibly, with the area named.

### G2 — Unchanged tree passes the gate

- **Actor:** A developer running the repository gate on the unchanged tree.
- **Boundary:** The exit status and output of `tests/gate/run.sh`.
- **Given:** The unchanged repository (or its throwaway copy used as G1's affirmative
  control).
- **When:** The gate runs on the unchanged copy (`OMP_RPC_GATE_SELF_CHECK=0`, as the
  embedded harness's affirmative control) or the normal invocation runs on the
  repository.
- **Then:** `lake build` succeeds, every recorded check area (`tests/wire/run.sh`,
  `tests/chunk/run.sh`, `tests/spawn/run.sh`, `tests/engine/run.sh`,
  `tests/session/run.sh`, `tests/message/run.sh`, `tests/transport/run.sh`) — where
  `tests/session/` is the long-lived session driver's area, renamed from
  `tests/converse/` when the driver became the library's session and the one-shot
  lifecycle area was retired — runs and
  passes, and the gate exits zero.
- **Why:** A passing tree builds the library and leaves every check area green.
