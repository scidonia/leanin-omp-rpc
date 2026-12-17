# Spawn plan checks

The behavior checks under `tests/spawn/` drive the public entry points of `OmpRpc.Spawn`:
`render` and the RPC-mode refusal utility `refuseRpcFlags`. They are deterministic, read
no files, and call no network, model, clock, or external process; every input is a
constructed `SpawnOptions` value or a token list. `tests/spawn/run.sh` builds the library
and both check executables (`spawn_check` and `spawn_plan_check`) and exits nonzero on any
mismatch.

### G1 — Full-option golden

- **Actor:** A host preparing an `omp --mode rpc` spawn with every option category set.
- **Boundary:** `render` turns a `SpawnOptions` value into the complete argument vector and
  environment overlay of `RenderedSpawn`.
- **Given:** A `SpawnOptions` with a lowercase-UUID `withId` session
  `3f2504e0-4f89-11d3-9a0c-0305e82c3301`, `fork := some "abc123"`,
  `sessionDir := some "/sessions"`, `profile := some "work"`,
  `configFiles := ["a.yaml", "b.yaml"]`, `model := some "anthropic/claude"`,
  `provider := some "anthropic"`, `smolModel := some "m-smol"`,
  `slowModel := some "m-slow"`, `planModel := some "m-plan"`, `preset := some "code"`,
  `workingDir := some "/w"`, `additionalDirs := ["/d1", "/d2"]`,
  `env := [("PI_CONFIG_FILES", "a.yaml:b.yaml"), ("PI_NO_PTY", "1")]`, and
  `extraArgs := ["--print", "--no-ui"]`.
- **When:** The value is rendered.
- **Then:** `argv` equals exactly `["omp", "--mode", "rpc", "--session-id",
  "3f2504e0-4f89-11d3-9a0c-0305e82c3301", "--fork", "abc123", "--session-dir",
  "/sessions", "--profile", "work", "--config", "a.yaml", "--config", "b.yaml",
  "--model", "anthropic/claude", "--provider", "anthropic", "--smol", "m-smol",
  "--slow", "m-slow", "--plan", "m-plan", "--preset", "code", "--cwd", "/w",
  "--add-dir", "/d1", "--add-dir", "/d2", "--print", "--no-ui"]`, and `env` equals
  exactly `[("PI_CONFIG_FILES", "a.yaml:b.yaml"), ("PI_NO_PTY", "1")]` in caller order.
- **Why:** Every modeled category renders to the exact `omp --mode rpc` argument vector
  and environment overlay in the documented order.

### G2 — Minimal default golden

- **Actor:** A host spawning `omp --mode rpc` with default options.
- **Boundary:** `render` on a `SpawnOptions` whose fields all hold their defaults.
- **Given:** `SpawnOptions` with `program := "omp"` and every other field default.
- **When:** The value is rendered.
- **Then:** `argv` equals exactly `["omp", "--mode", "rpc"]` and `env` equals `[]`.
- **Why:** Defaults produce a valid RPC spawn with no optional flags and no environment
  overlay.

### G3 — Session-selection census and program override

- **Actor:** A host choosing how the spawned `omp --mode rpc` process selects a session,
  and optionally a resolved program path.
- **Boundary:** `render` on each `SessionSelection` constructor and on a non-default
  `program`.
- **Given:** Six `SpawnOptions` values: `.new`, `.withId
  "3f2504e0-4f89-11d3-9a0c-0305e82c3301"`, `.resume "abc123"`, `.continueLast`,
  `.withoutSession`, and a default value with `program := "/opt/omp/bin/omp"`.
- **When:** Each value is rendered.
- **Then:** `.new` renders `["omp", "--mode", "rpc"]`; `.withId` renders `["omp", "--mode",
  "rpc", "--session-id", "3f2504e0-4f89-11d3-9a0c-0305e82c3301"]`; `.resume` renders
  `["omp", "--mode", "rpc", "--resume", "abc123"]`; `.continueLast` renders `["omp",
  "--mode", "rpc", "--continue"]`; `.withoutSession` renders `["omp", "--mode", "rpc",
  "--no-session"]`; the program override renders `["/opt/omp/bin/omp", "--mode", "rpc"]`.
  Every case has `env` equal to `[]`.
- **Why:** Each session selection has one unambiguous flag, and the program field is the
  first element of the argument vector.

### G4 — Default profile is absent

- **Actor:** A host passing `profile := some "default"` to an `omp --mode rpc` spawn.
- **Boundary:** `render` with the profile set to the string `"default"`.
- **Given:** `SpawnOptions` with `profile := some "default"`.
- **When:** The value is rendered.
- **Then:** The result is a successful render with `argv` equal to exactly `["omp",
  "--mode", "rpc"]` and `env` equal to `[]`; no `--profile` flag appears.
- **Why:** `omp` treats the profile name `default` as absent, so the renderer emits no
  profile flag for it.

### R1 — At-file argument refused

- **Actor:** A host whose extra arguments include an `@`-prefixed file token.
- **Boundary:** `render` on `SpawnOptions.extraArgs`.
- **Given:** `extraArgs := ["@notes.md"]`; for the control, `extraArgs := ["notes.md"]`.
- **When:** Both values are rendered.
- **Then:** The `@notes.md` value is refused with `SpawnError.atFileArgument "@notes.md"`;
  the plain `notes.md` control renders `argv` equal to `["omp", "--mode", "rpc",
  "notes.md"]` and `env` equal to `[]`.
- **Why:** `@file` arguments are rejected in RPC mode, while an ordinary positional token
  is passed through.

### R2 — Rejected flags refused

- **Actor:** A host whose extra arguments carry a flag that RPC mode rejects.
- **Boundary:** `render` on `SpawnOptions.extraArgs`.
- **Given:** One value per family — `["--goal"]`, `["--restore"]`,
  `["--output-schema"]`, `["--output-schema-mode"]`, `["--from-claude"]`,
  `["--export"]`, `["--alias"]` — and the control `["--no-ui"]`.
- **When:** Each value is rendered.
- **Then:** Each flag is refused with `SpawnError.rejectedFlag` carrying that exact token;
  the `--no-ui` control renders `argv` equal to `["omp", "--mode", "rpc", "--no-ui"]` and
  `env` equal to `[]`.
- **Why:** Flags that short-circuit or are illegal in RPC mode are refused as a closed set,
  while an accepted flag passes through.

### R3 — Bare resume refused

- **Actor:** A host passing a bare `--resume` token in extra arguments.
- **Boundary:** `render` on `SpawnOptions.extraArgs` with `--resume` as the last token or
  followed by another flag.
- **Given:** `extraArgs := ["--resume"]`, `extraArgs := ["--resume", "--continue"]`, and
  the control `session := .resume "abc123"`.
- **When:** Each value is rendered.
- **Then:** Both `extraArgs` values are refused with `SpawnError.bareResume`; the typed
  resume control renders `argv` equal to `["omp", "--mode", "rpc", "--resume", "abc123"]`
  and `env` equal to `[]`.
- **Why:** A bare `--resume` opens the interactive picker, incompatible with stdio RPC,
  while a typed resume target renders the flag with its value.

### R4 — Duplicated modelled flag refused

- **Actor:** A host passing a flag in extra arguments that the renderer also emits.
- **Boundary:** `render` on `SpawnOptions.extraArgs`.
- **Given:** `extraArgs := ["--resume", "abc"]`, `extraArgs := ["--cwd", "/x"]`,
  `extraArgs := ["-c"]`, and the control `extraArgs := ["--print"]`.
- **When:** Each value is rendered.
- **Then:** The three cases are refused with `SpawnError.duplicateFlag` carrying
  `"--resume"`, `"--cwd"`, and `"-c"` respectively; the `--print` control renders `argv`
  equal to `["omp", "--mode", "rpc", "--print"]` and `env` equal to `[]`.
- **Why:** Repeating a renderer-owned flag or its alias would make the argument vector
  ambiguous, while a non-modelled flag `omp` accepts passes through.

### R5 — Fork with no-session refused

- **Actor:** A host asking `omp --mode rpc` to fork an existing session while disabling
  session persistence.
- **Boundary:** `render` on `SpawnOptions.fork` together with
  `SessionSelection.withoutSession`.
- **Given:** `fork := some "abc123"` with `session := .withoutSession`; for the control,
  the same fork with `session := .new`.
- **When:** Both values are rendered.
- **Then:** The `.withoutSession` value is refused with `SpawnError.forkWithNoSession`; the
  `.new` control renders `argv` equal to `["omp", "--mode", "rpc", "--fork", "abc123"]`
  and `env` equal to `[]`.
- **Why:** `--fork` is meaningless with `--no-session`, while it is valid with a new
  session.

### R6 — Invalid session identifier refused

- **Actor:** A host passing a session identifier that is not a lowercase UUID.
- **Boundary:** `render` on `SessionSelection.withId`.
- **Given:** `session := .withId "not-a-uuid"`, `session := .withId
  "3F2504E0-4F89-11D3-9A0C-0305E82C3301"` (uppercase hex), and the control
  `session := .withId "3f2504e0-4f89-11d3-9a0c-0305e82c3301"`.
- **When:** Each value is rendered.
- **Then:** The first two are refused with `SpawnError.invalidSessionId` carrying their
  exact values; the lowercase UUID control renders `argv` equal to `["omp", "--mode",
  "rpc", "--session-id", "3f2504e0-4f89-11d3-9a0c-0305e82c3301"]` and `env` equal to `[]`.
- **Why:** `omp` rejects malformed and uppercase session identifiers before RPC starts; a
  lowercase UUID is accepted.

### R7 — Invalid profile refused

- **Actor:** A host passing a profile name outside the accepted profile shape.
- **Boundary:** `render` on `SpawnOptions.profile`.
- **Given:** `profile := some "Work"`, `profile := some ""`, and the control
  `profile := some "work"`.
- **When:** Each value is rendered.
- **Then:** The first two are refused with `SpawnError.invalidProfile` carrying `"Work"`
  and `""` respectively; the `work` control renders `argv` equal to `["omp", "--mode",
  "rpc", "--profile", "work"]` and `env` equal to `[]`.
- **Why:** Profile names must satisfy `omp`'s accepted lowercase shape; invalid and empty
  names are refused while a valid lowercase profile renders.

### SP1 — Wrapper argv RPC-mode refusal utility

- **Actor:** A wrapper author preparing a `.custom` argument vector for `omp --mode rpc`,
  invoking the public `OmpRpc.Spawn.refuseRpcFlags` utility from the `spawn_plan_check`
  executable.
- **Boundary:** `refuseRpcFlags : List String → Except SpawnError Unit` applied to a
  wrapper-shaped argument vector.
- **Given:** Three wrapper-shaped argument vectors: `["omp", "--mode", "rpc", "--no-ui",
  "@blocked"]`, the control `["omp", "--mode", "rpc", "--no-ui", "extra-positional"]`, and
  the control `["omp", "--mode", "rpc", "--resume", "abc123"]`.
- **When:** Each argument vector is passed to `refuseRpcFlags`.
- **Then:** The first returns exactly `.error (SpawnError.atFileArgument "@blocked")`, with
  constructor and refused token bound; the second and third return `.ok ()`. The `--mode`
  token is renderer-owned and does not trigger `duplicateFlag` in this utility, and a typed
  `--resume` target is accepted because only a bare `--resume` is an RPC-mode refusal.
- **Why:** A wrapper can apply the RPC-mode refusals to the tokens it passes through to
  `omp`, refusing `@file` arguments while accepting renderer-owned flags, unknown
  non-refused tokens, and a typed `--resume` target.
