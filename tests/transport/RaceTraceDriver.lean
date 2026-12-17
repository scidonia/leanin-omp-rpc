import OmpRpcTransport.LeanIn

/-! Deterministic trace transcript for the `openChild` delivery-versus-bracket race.

The executable takes the path of the built `fake_child` as its single required argument and
runs a fixed ordered scenario set over it and the hand-written JSONL fixtures:

- `delivery-lifecycle` — a complete prompt session settles with the decoded events and no parse
  errors, exercising the delivery-win path and terminate after the child self-exits.
- `delivery-drain-eof` — the child drains remaining scripted frames at stdin EOF and exits, so
  the session settles with the decoded events and no parse errors.
- `spawn-failure` — a missing `.omp` child program surfaces as a typed spawn failure through the
  bracket-settles-first branch and process spawn-error mapping.
- `custom-spawn-failure` — a missing `.custom` child program surfaces the same typed markers.
- `render-refusal` — an `@blocked` extra argument is refused by the spawn renderer.
- `empty-argv` — an empty `.custom` argv is refused before any bracket starts.
- `terminate-before-spawn` — driving only the hook record's terminate callback before any spawn
  completes silently with a clean release.

Every session scenario runs inside a try/catch that records an outer `IO.Error` as a canonical
`outerError` outcome, prints one deterministic `trace-case|scenario=...|outcome=...|cleanRelease=...`
observation line, prints its `trace-summary|scenario=...|arms=1` arm count, and counts one arm.
The run ends with a `trace-summary|scenario=total|arms=7` line. The transcript carries only
result constructors, stable event tags, fixed markers, and booleans — no paths, process ids,
timings, or operating-system error text. A scenario that does not produce its expected outcome
makes the executable print `trace-check|scenario=<id>|ok=false` lines and exit nonzero; a
missing `fake_child` argument is a setup error on stderr with exit status 2. -/

private def containsSubstr (haystack needle : String) : Bool :=
  (haystack.splitOn needle).length > 1

private def promptParams (message : String) : PromptParams :=
  { message := message, images := none, streamingBehavior := none }

private def sessionConfig (deadline : Nat) (plan : SpawnPlan) : SessionRunConfig :=
  { prompt := promptParams "hello", shutdownDeadlineMs := deadline, spawn := plan }

private def promptStatusTag : PromptStatus → String
  | .completed => "completed"
  | .aborted => "aborted"
  | .error => "error"

private def eventTag : SessionEvent → String
  | .completed id command _ => s!"completed:{id}:{command}"
  | .failed command id _ _ => s!"failed:{command}:{id}"
  | .completionRefused id command _ => s!"completionRefused:{id}:{command}"
  | .staleCompletion id command _ => s!"staleCompletion:{id}:{command}"
  | .uncorrelatedFrame _ => "uncorrelatedFrame"
  | .promptCompleted id (.localAck _) => s!"promptCompleted:{id}:localAck"
  | .promptCompleted id (.result agentInvoked status none) =>
      s!"promptCompleted:{id}:result:{agentInvoked}:{promptStatusTag status}:none"
  | .promptCompleted id (.result agentInvoked status (some _)) =>
      s!"promptCompleted:{id}:result:{agentInvoked}:{promptStatusTag status}:some"
  | .promptNotAccepted id _ _ => s!"promptNotAccepted:{id}"
  | .yielded => "yielded"
  | .settled => "settled"
  | .messageDelivered _ _ => "messageDelivered"
  | .messageMismatch _ _ => "messageMismatch"
  | .messageDelta _ _ => "messageDelta"
  | .tier3Event _ _ => "tier3Event"

private def sessionErrorTag : SessionError → String
  | .teardownWithOpenStretch => "teardownWithOpenStretch"
  | .submissionAfterTeardown => "submissionAfterTeardown"
  | .teardownAfterTeardown => "teardownAfterTeardown"
  | .spawnFailed _ => "spawnFailed"
  | .writeFailed _ => "writeFailed"
  | .readFailed _ => "readFailed"
  | .shutdownDeadlineExpired => "shutdownDeadlineExpired"
  | .engineFailed _ => "engineFailed"
  | .attachSessionUnknown _ => "attachSessionUnknown"
  | .hookFailed _ => "hookFailed"
  | .awaitAfterTeardown => "awaitAfterTeardown"
  | .awaitEndOfStream => "awaitEndOfStream"
  | .completionUnknown _ => "completionUnknown"
  | .completionAlreadyFinished _ => "completionAlreadyFinished"
  | .promptNotActive _ => "promptNotActive"
  | .promptRejected _ _ _ => "promptRejected"

private def unexpectedFields : Except SessionError SessionDriverState → String
  | .ok _ => "ok"
  | .error err => s!"error:{sessionErrorTag err}"

private structure ScenarioResult where
  scenario : String
  ok : Bool

private def observe (scenario : String) (config : SessionRunConfig)
    (judge : Except SessionError SessionDriverState → String × Bool) :
    IO ScenarioResult := do
  let observed : Except IO.Error (Except SessionError SessionDriverState) ←
    try
      pure (.ok (← runSession config))
    catch e =>
      pure (.error e)
  let (fields, judgedOk) : String × Bool :=
    match observed with
    | .error _ => ("outerError", false)
    | .ok result => judge result
  let cleanRelease : Bool :=
    match observed with
    | .error _ => false
    | .ok _ => true
  IO.println s!"trace-case|scenario={scenario}|outcome={fields}|cleanRelease={cleanRelease}"
  IO.println s!"trace-summary|scenario={scenario}|arms=1"
  pure { scenario := scenario, ok := judgedOk && cleanRelease }

/-- Lift one `HookInterface` callback into the `IO.Error`-failing-as-value task layer. -/
private def hookEAsync {α : Type}
    (register : (α → IO Unit) → (IO.Error → IO Unit) → IO Unit) :
    LeanIn.Task.EAsync IO.Error α :=
  ⟨fun k ctx => register
    (fun v => k (.ok v) ctx)
    (fun e => k (.error e) ctx)⟩

/-- Capture an async computation's raise channel as a value, so a raise is returned as a
typed result instead of aborting the sequence. -/
private def captureRaiseError {ε α : Type} (a : LeanIn.Task.EAsync ε α) :
    LeanIn.Task.EAsync IO.Error (Except ε α) :=
  ⟨fun k ctx => a.step (fun r ctx' => k (.ok r) ctx') ctx⟩

/-- Build the hook record over the plan in a LeanIn executor and drive only `terminateFn`
before any spawn, observing a silent completion and clean loop release. -/
private def observeTerminateBeforeSpawn (scenario : String) (fakeChild : String) :
    IO ScenarioResult := do
  let observed : Except IO.Error (Except IO.Error Unit) ←
    try
      let executor ← LeanIn.Sched.Executor.new LeanIn.Task.Item 256 1
      let push := LeanIn.Runtime.sharedPush executor
      let hooks ← makeHooks push (.omp { program := fakeChild })
      LeanIn.Runtime.run executor
        (captureRaiseError (hookEAsync hooks.terminateFn))
    catch e =>
      pure (.error e)
  let (fields, judgedOk) : String × Bool :=
    match observed with
    | .error _ => ("outerError", false)
    | .ok (.ok ()) => ("ok|terminateSilent=true", true)
    | .ok (.error _) => ("error:terminateRaise", false)
  let cleanRelease : Bool :=
    match observed with
    | .error _ => false
    | .ok _ => true
  IO.println s!"trace-case|scenario={scenario}|outcome={fields}|cleanRelease={cleanRelease}"
  IO.println s!"trace-summary|scenario={scenario}|arms=1"
  pure { scenario := scenario, ok := judgedOk && cleanRelease }

private def judgeLifecycle : Except SessionError SessionDriverState → String × Bool
  | .ok state =>
      let tags := state.events.map eventTag
      let expectedTags :=
        [ "completed:1:negotiate_protocol",
          "promptCompleted:2:result:true:completed:none",
          "settled" ]
      let joinedTags := String.intercalate "," tags
      let fields := s!"ok|events={tags.length}|eventTags={joinedTags}" ++
        s!"|settled={state.engine.settled}|parseErrors={state.parseErrors.length}"
      let ok := tags == expectedTags && state.engine.settled && state.parseErrors.isEmpty
      (fields, ok)
  | .error err => (s!"error:{sessionErrorTag err}", false)

private def judgeSpawnFailure (token : String) :
    Except SessionError SessionDriverState → String × Bool
  | .error (.spawnFailed detail) =>
      let routeMarker := containsSubstr detail "child spawn failed"
      let tokenMarker := containsSubstr detail token
      (s!"error:spawnFailed|spawnFailedMarker={routeMarker}|missingProgramToken={tokenMarker}",
        routeMarker && tokenMarker)
  | other => (unexpectedFields other, false)

private def judgeRenderRefusal : Except SessionError SessionDriverState → String × Bool
  | .error (.spawnFailed detail) =>
      let refusalPrefix := "spawn render refused"
      let prefixOk := detail.startsWith refusalPrefix
      let remainderNonEmpty := detail.length > refusalPrefix.length
      let marker := prefixOk && remainderNonEmpty
      let detailNonEmpty := detail != ""
      (s!"error:spawnFailed|renderRefusalMarker={marker}|detailNonEmpty={detailNonEmpty}",
        marker)
  | other => (unexpectedFields other, false)

private def judgeEmptyArgv : Except SessionError SessionDriverState → String × Bool
  | .error (.spawnFailed detail) =>
      let marker := containsSubstr detail "empty argv"
      let detailNonEmpty := detail != ""
      (s!"error:spawnFailed|emptyArgvMarker={marker}|detailNonEmpty={detailNonEmpty}",
        marker && detailNonEmpty)
  | other => (unexpectedFields other, false)

private def ompPlan (program : String) (extraArgs : List String) : SpawnPlan :=
  .omp { program := program, extraArgs := extraArgs }

private def lifecycleConfig (fakeChild : String) : SessionRunConfig :=
  sessionConfig 10000 (ompPlan fakeChild ["fixtures/fake_lifecycle.jsonl"])

private def drainEofConfig (fakeChild : String) : SessionRunConfig :=
  sessionConfig 10000 (ompPlan fakeChild ["fixtures/fake_drain.jsonl", "--drain-eof"])

private def spawnFailureConfig : SessionRunConfig :=
  sessionConfig 10000 (.omp { program := "/nonexistent/omp-rpc-p32-race-binary" })

private def customSpawnFailureConfig : SessionRunConfig :=
  sessionConfig 10000
    (.custom ["/nonexistent/omp-rpc-p32-race-wrapper", "ignored"]
      [("OMP_RPC_P32_TRACE", "1")])

private def renderRefusalConfig : SessionRunConfig :=
  sessionConfig 10000 (.omp { extraArgs := ["@blocked"] })

private def emptyArgvConfig : SessionRunConfig :=
  sessionConfig 10000 (.custom [] [])

private def runAll (fakeChild : String) : IO (List String) := do
  let deliveryLifecycle ← observe "delivery-lifecycle" (lifecycleConfig fakeChild) judgeLifecycle
  let deliveryDrainEof ← observe "delivery-drain-eof" (drainEofConfig fakeChild) judgeLifecycle
  let spawnFailure ← observe "spawn-failure" spawnFailureConfig
    (judgeSpawnFailure "/nonexistent/omp-rpc-p32-race-binary")
  let customSpawnFailure ← observe "custom-spawn-failure" customSpawnFailureConfig
    (judgeSpawnFailure "/nonexistent/omp-rpc-p32-race-wrapper")
  let renderRefusal ← observe "render-refusal" renderRefusalConfig judgeRenderRefusal
  let emptyArgv ← observe "empty-argv" emptyArgvConfig judgeEmptyArgv
  let terminateBeforeSpawn ← observeTerminateBeforeSpawn "terminate-before-spawn" fakeChild
  let results := [deliveryLifecycle, deliveryDrainEof, spawnFailure, customSpawnFailure,
    renderRefusal, emptyArgv, terminateBeforeSpawn]
  IO.println s!"trace-summary|scenario=total|arms={results.length}"
  pure (results.filterMap (fun r => if r.ok then none else some r.scenario))

def main (args : List String) : IO UInt32 := do
  match args with
  | fakeChild :: _ =>
      let failures ← runAll fakeChild
      for scenario in failures do
        IO.println s!"trace-check|scenario={scenario}|ok=false"
      (← IO.getStdout).flush
      if failures.isEmpty then pure 0 else pure 1
  | [] =>
      IO.eprintln "transport_race_trace: missing fakeChild path argument"
      (← IO.getStderr).flush
      pure 2
