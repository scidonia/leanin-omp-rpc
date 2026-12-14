import OmpRpc.Spawn

/-! Executed checks for the `OmpRpc.Spawn` renderer. Every check drives the public
`render` entry point and exits nonzero on any mismatch. -/

private def check (failures : Nat) (name : String) (ok : Bool) (detail : String := "") :
    IO Nat := do
  if ok then
    IO.println s!"PASS {name}"
    pure failures
  else
    IO.println s!"FAIL {name}: {detail}"
    pure (failures + 1)

private def expectRender (failures : Nat) (name : String) (opts : SpawnOptions)
    (wantArgv : List String) (wantEnv : List (String × String)) : IO Nat := do
  match render opts with
  | .ok got =>
      let failures ← check failures s!"{name} argv" (got.argv == wantArgv)
        s!"want {repr wantArgv}; got {repr got.argv}"
      check failures s!"{name} env" (got.env == wantEnv)
        s!"want {repr wantEnv}; got {repr got.env}"
  | .error err =>
      let failures ← check failures s!"{name} argv" false s!"refused {reprStr err}"
      check failures s!"{name} env" false s!"refused {reprStr err}"

private def expectError (failures : Nat) (name : String) (opts : SpawnOptions)
    (want : SpawnError) : IO Nat := do
  match render opts with
  | .error got =>
      check failures name (got == want) s!"want {reprStr want}; got {reprStr got}"
  | .ok got =>
      check failures name false
        s!"want refusal {reprStr want}; rendered argv={repr got.argv} env={repr got.env}"

private def run : IO UInt32 := do
  let mut failures := 0

  -- G1: every option category set renders in the documented order.
  let full : SpawnOptions :=
    {
      program := "omp"
      session := .withId "3f2504e0-4f89-11d3-9a0c-0305e82c3301"
      sessionDir := some "/sessions"
      fork := some "abc123"
      profile := some "work"
      configFiles := ["a.yaml", "b.yaml"]
      model := some "anthropic/claude"
      provider := some "anthropic"
      smolModel := some "m-smol"
      slowModel := some "m-slow"
      planModel := some "m-plan"
      preset := some "code"
      workingDir := some "/w"
      additionalDirs := ["/d1", "/d2"]
      env := [("PI_CONFIG_FILES", "a.yaml:b.yaml"), ("PI_NO_PTY", "1")]
      extraArgs := ["--print", "--no-ui"]
    }
  failures ← expectRender failures "G1 full-options" full
    ["omp", "--mode", "rpc", "--session-id", "3f2504e0-4f89-11d3-9a0c-0305e82c3301",
     "--fork", "abc123", "--session-dir", "/sessions", "--profile", "work", "--config",
     "a.yaml", "--config", "b.yaml", "--model", "anthropic/claude", "--provider",
     "anthropic", "--smol", "m-smol", "--slow", "m-slow", "--plan", "m-plan", "--preset",
     "code", "--cwd", "/w", "--add-dir", "/d1", "--add-dir", "/d2", "--print", "--no-ui"]
    [("PI_CONFIG_FILES", "a.yaml:b.yaml"), ("PI_NO_PTY", "1")]

  -- G2: defaults render only the program name and RPC mode.
  failures ← expectRender failures "G2 minimal" ({ program := "omp" } : SpawnOptions)
    ["omp", "--mode", "rpc"] []

  -- G3: each session selection renders its documented flag, and program overrides the head.
  failures ← expectRender failures "G3 session new" ({ session := .new } : SpawnOptions)
    ["omp", "--mode", "rpc"] []
  failures ← expectRender failures "G3 session withId"
    ({ session := .withId "3f2504e0-4f89-11d3-9a0c-0305e82c3301" } : SpawnOptions)
    ["omp", "--mode", "rpc", "--session-id", "3f2504e0-4f89-11d3-9a0c-0305e82c3301"] []
  failures ← expectRender failures "G3 session resume"
    ({ session := .resume "abc123" } : SpawnOptions)
    ["omp", "--mode", "rpc", "--resume", "abc123"] []
  failures ← expectRender failures "G3 session continueLast"
    ({ session := .continueLast } : SpawnOptions)
    ["omp", "--mode", "rpc", "--continue"] []
  failures ← expectRender failures "G3 session withoutSession"
    ({ session := .withoutSession } : SpawnOptions)
    ["omp", "--mode", "rpc", "--no-session"] []
  failures ← expectRender failures "G3 program override"
    ({ program := "/opt/omp/bin/omp" } : SpawnOptions)
    ["/opt/omp/bin/omp", "--mode", "rpc"] []

  -- G4: the "default" profile is treated as absent.
  failures ← expectRender failures "G4 default profile"
    ({ profile := some "default" } : SpawnOptions)
    ["omp", "--mode", "rpc"] []

  -- R1: an @file argument is refused; a plain token is accepted as a control.
  failures ← expectError failures "R1 atFileArgument"
    ({ extraArgs := ["@notes.md"] } : SpawnOptions) (.atFileArgument "@notes.md")
  failures ← expectRender failures "R1 control plain token"
    ({ extraArgs := ["notes.md"] } : SpawnOptions)
    ["omp", "--mode", "rpc", "notes.md"] []

  -- R2: one input per rejected-flag family; --no-ui is accepted as a control.
  for flag in ["--goal", "--restore", "--output-schema", "--output-schema-mode",
      "--from-claude", "--export", "--alias"] do
    failures ← expectError failures s!"R2 rejectedFlag {flag}"
      ({ extraArgs := [flag] } : SpawnOptions) (.rejectedFlag flag)
  failures ← expectRender failures "R2 control --no-ui"
    ({ extraArgs := ["--no-ui"] } : SpawnOptions)
    ["omp", "--mode", "rpc", "--no-ui"] []

  -- R3: a bare --resume is refused; a typed resume target renders as a control.
  failures ← expectError failures "R3 bareResume last token"
    ({ extraArgs := ["--resume"] } : SpawnOptions) .bareResume
  failures ← expectError failures "R3 bareResume before flag"
    ({ extraArgs := ["--resume", "--continue"] } : SpawnOptions) .bareResume
  failures ← expectRender failures "R3 control typed resume"
    ({ session := .resume "abc123" } : SpawnOptions)
    ["omp", "--mode", "rpc", "--resume", "abc123"] []

  -- R4: a modelled flag in extraArgs is refused; a non-modelled legal flag is accepted.
  failures ← expectError failures "R4 duplicateFlag --resume with value"
    ({ extraArgs := ["--resume", "abc"] } : SpawnOptions) (.duplicateFlag "--resume")
  failures ← expectError failures "R4 duplicateFlag --cwd"
    ({ extraArgs := ["--cwd", "/x"] } : SpawnOptions) (.duplicateFlag "--cwd")
  failures ← expectError failures "R4 duplicateFlag alias -c"
    ({ extraArgs := ["-c"] } : SpawnOptions) (.duplicateFlag "-c")
  failures ← expectRender failures "R4 control --print"
    ({ extraArgs := ["--print"] } : SpawnOptions)
    ["omp", "--mode", "rpc", "--print"] []

  -- R5: --fork with --no-session is refused; the same fork with a new session renders.
  failures ← expectError failures "R5 forkWithNoSession"
    ({ fork := some "abc123", session := .withoutSession } : SpawnOptions)
    .forkWithNoSession
  failures ← expectRender failures "R5 control fork new session"
    ({ fork := some "abc123", session := .new } : SpawnOptions)
    ["omp", "--mode", "rpc", "--fork", "abc123"] []

  -- R6: a non-UUID or uppercase-hex session identifier is refused; the lowercase UUID renders.
  failures ← expectError failures "R6 invalidSessionId non-uuid"
    ({ session := .withId "not-a-uuid" } : SpawnOptions)
    (.invalidSessionId "not-a-uuid")
  failures ← expectError failures "R6 invalidSessionId uppercase"
    ({ session := .withId "3F2504E0-4F89-11D3-9A0C-0305E82C3301" } : SpawnOptions)
    (.invalidSessionId "3F2504E0-4F89-11D3-9A0C-0305E82C3301")
  failures ← expectRender failures "R6 control lowercase uuid"
    ({ session := .withId "3f2504e0-4f89-11d3-9a0c-0305e82c3301" } : SpawnOptions)
    ["omp", "--mode", "rpc", "--session-id", "3f2504e0-4f89-11d3-9a0c-0305e82c3301"] []

  -- R7: an invalid profile name is refused; a lowercase name renders.
  failures ← expectError failures "R7 invalidProfile uppercase"
    ({ profile := some "Work" } : SpawnOptions) (.invalidProfile "Work")
  failures ← expectError failures "R7 invalidProfile empty"
    ({ profile := some "" } : SpawnOptions) (.invalidProfile "")
  failures ← expectRender failures "R7 control lowercase profile"
    ({ profile := some "work" } : SpawnOptions)
    ["omp", "--mode", "rpc", "--profile", "work"] []

  if failures == 0 then
    IO.println "spawn checks: all passed"
    pure 0
  else
    IO.println s!"spawn checks: {failures} failure(s)"
    pure 1

def main : IO UInt32 := run
