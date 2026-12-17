import OmpRpcTransport.LeanIn

/-! Deterministic trace transcript for the public `runSession` entry point.

The executable takes the path of the built `fake_child` as its single required argument and
runs a fixed ordered scenario set over it and the hand-written JSONL fixtures:

- `lifecycle` — a complete prompt session settles with the decoded events and no parse errors.
- `write-failed` — the child closes its stdin read end, so the prompt write fails typed.
- `read-failed` — the child emits an oversized first line, so the read fails with the cap marker.
- `deadline` — the child blocks without writing after stdin reaches EOF, so the armed drain read
  expires as `shutdownDeadlineExpired`.
- `render-refusal` — an `@blocked` extra argument is refused by the spawn renderer.
- `spawn-failure` — a missing child program surfaces as a typed spawn failure.

Every scenario runs inside a try/catch that records an outer `IO.Error` as a canonical
`outerError` outcome, prints one deterministic `trace-case|scenario=...|outcome=...|cleanRelease=...`
observation line, prints its `trace-summary|scenario=...|arms=1` arm count, and counts one arm.
The run ends with a `trace-summary|scenario=total|arms=6` line. The transcript carries only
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

private def judgeWriteFailed : Except SessionError SessionDriverState → String × Bool
  | .error (.writeFailed detail) =>
      let detailNonEmpty := detail != ""
      (s!"error:writeFailed|detailNonEmpty={detailNonEmpty}", detailNonEmpty)
  | other => (unexpectedFields other, false)

private def judgeReadFailed : Except SessionError SessionDriverState → String × Bool
  | .error (.readFailed detail) =>
      let capMarker := containsSubstr detail "exceeded the read cap"
      let notDeadline : Bool := true
      (s!"error:readFailed|capMarker={capMarker}|notDeadline={notDeadline}",
        capMarker && notDeadline)
  | other => (unexpectedFields other, false)

private def judgeDeadline : Except SessionError SessionDriverState → String × Bool
  | .error .shutdownDeadlineExpired => ("error:shutdownDeadlineExpired", true)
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

private def judgeSpawnFailure : Except SessionError SessionDriverState → String × Bool
  | .error (.spawnFailed detail) =>
      let missingToken := "/nonexistent/omp-rpc-p31-trace-binary"
      let routeMarker := containsSubstr detail "child spawn failed"
      let tokenMarker := containsSubstr detail missingToken
      (s!"error:spawnFailed|spawnFailedMarker={routeMarker}|missingProgramToken={tokenMarker}",
        routeMarker && tokenMarker)
  | other => (unexpectedFields other, false)

private def ompPlan (program : String) (extraArgs : List String) : SpawnPlan :=
  .omp { program := program, extraArgs := extraArgs }

private def lifecycleConfig (fakeChild : String) : SessionRunConfig :=
  sessionConfig 10000 (ompPlan fakeChild ["fixtures/fake_lifecycle.jsonl"])

private def writeFailedConfig (fakeChild : String) : SessionRunConfig :=
  sessionConfig 10000 (ompPlan fakeChild ["fixtures/fake_lifecycle.jsonl", "--close-stdin"])

private def readFailedConfig (fakeChild : String) : SessionRunConfig :=
  sessionConfig 10000 (ompPlan fakeChild ["fixtures/fake_lifecycle.jsonl", "--oversize"])

private def deadlineConfig (fakeChild : String) : SessionRunConfig :=
  sessionConfig 1000 (ompPlan fakeChild ["fixtures/fake_hold.jsonl", "--hold"])

private def renderRefusalConfig : SessionRunConfig :=
  sessionConfig 10000 (.omp { extraArgs := ["@blocked"] })

private def spawnFailureConfig : SessionRunConfig :=
  sessionConfig 10000 (.omp { program := "/nonexistent/omp-rpc-p31-trace-binary" })

private def runAll (fakeChild : String) : IO (List String) := do
  let lifecycle ← observe "lifecycle" (lifecycleConfig fakeChild) judgeLifecycle
  let writeFailed ← observe "write-failed" (writeFailedConfig fakeChild) judgeWriteFailed
  let readFailed ← observe "read-failed" (readFailedConfig fakeChild) judgeReadFailed
  let deadline ← observe "deadline" (deadlineConfig fakeChild) judgeDeadline
  let renderRefusal ← observe "render-refusal" renderRefusalConfig judgeRenderRefusal
  let spawnFailure ← observe "spawn-failure" spawnFailureConfig judgeSpawnFailure
  let results := [lifecycle, writeFailed, readFailed, deadline, renderRefusal, spawnFailure]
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
      IO.eprintln "transport_trace: missing fakeChild path argument"
      (← IO.getStderr).flush
      pure 2
