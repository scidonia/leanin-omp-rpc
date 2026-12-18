import OmpRpcTransport.LeanIn

/-! Deterministic trace transcript for the public hook-driven session boundaries.

The executable takes the path of the built `fake_child` as its single required argument and
runs a fixed ordered scenario set over it, the hand-written JSONL fixtures, and the scripted
in-memory stream hooks. Every hook operation is driven through public entry points — the
scripted stream scenarios through `makeStreamHooks` with the `Session.handshake`, `Session.send`,
`Session.pump`, and `Session.teardown` machines under a synchronous completion runner, and the
child scenarios through `runSession` over `makeHooks` — so the source is independent of the
`HookInterface` field representation:

- `stream-handshake` — the handshake over the lifecycle transcript succeeds with the decoded
  event tag, one written `negotiate_protocol` command, and the recorded `spawn` stream event.
- `stream-lifecycle` — handshake, prompt submission, intake until settlement, and a 1000 ms
  teardown over the lifecycle transcript settle with all three events, `tornDown`, stream
  events `[spawn, closeStdin, terminate]`, and the decoded `negotiate_protocol` and `prompt`
  writes.
- `stream-unspawned-teardown` — teardown over an empty, unspawned stream fails typed with
  `readFailed` detail `"frame source is not spawned"` after recording `closeStdin` and
  `terminate` with the source still unspawned and unterminated.
- `child-lifecycle` — a complete prompt session over `fixtures/fake_lifecycle.jsonl` settles
  with the decoded events and no parse errors.
- `child-drain-eof` — the same canonical session over `fixtures/fake_drain.jsonl --drain-eof`
  drains the remaining frames and settles with no parse errors.
- `child-write-failed` — the child closes its stdin read end (`--close-stdin`), so the prompt
  write fails typed with a nonempty detail.
- `child-read-failed` — the child emits an oversized first line (`--oversize`), so the read
  fails with the cap marker.
- `child-deadline` — the child blocks without writing after stdin reaches EOF (`--hold`), so the
  armed drain read expires as `shutdownDeadlineExpired`.
- `child-render-refusal` — an `@blocked` extra argument is refused by the spawn renderer.
- `child-spawn-failure` — a missing child program surfaces as a typed spawn failure carrying
  the `child spawn failed` route marker and the fixed program token.

Every scenario runs inside a try/catch that records an outer `IO.Error` as a canonical
`outerError` outcome, prints one deterministic `trace-case|scenario=...|outcome=...|cleanRelease=...`
observation line, prints its `trace-summary|scenario=...|arms=1` arm count, and counts one arm.
The run ends with a `trace-summary|scenario=total|arms=10` line. The transcript carries only
result constructors, stable event tags, decoded written-command names and counts, fixed markers,
and booleans — no paths, process ids, timings, or operating-system error text. A scenario that
does not produce its expected outcome makes the executable print `trace-check|scenario=<id>|ok=false`
lines and exit nonzero; a missing `fake_child` argument is a setup error on stderr with exit
status 2. -/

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

private def streamEventTag : StreamEvent → String
  | .spawn => "spawn"
  | .closeStdin => "closeStdin"
  | .terminate => "terminate"

private def streamEventsField (events : List StreamEvent) : String :=
  String.intercalate "," (events.map streamEventTag)

private def frameCommandTag : Frame → String
  | .ready _ _ _ _ _ => "ready"
  | .response _ _ _ _ _ _ => "response"
  | .prompt_result _ _ _ _ _ => "prompt_result"
  | .session_settled => "session_settled"
  | .negotiate_protocol _ _ => "negotiate_protocol"
  | .prompt _ _ => "prompt"
  | .get_state _ => "get_state"
  | .rpc_chunk _ => "rpc_chunk"
  | .unknown_frame _ => "unknown_frame"
  | _ => "other"

private def stripTrailingNewline (bytes : ByteArray) : ByteArray :=
  if bytes.size > 0 && bytes.get! (bytes.size - 1) == 0x0A then
    bytes.extract 0 (bytes.size - 1)
  else
    bytes

private def writtenCommandTag (bytes : ByteArray) : String :=
  match decodeFrame defaultMaxFrameBytes (stripTrailingNewline bytes) with
  | .error _ => "decodeError"
  | .ok frame => frameCommandTag frame

private structure ScenarioResult where
  scenario : String
  ok : Bool

private def observe (scenario : String) (action : IO (String × Bool)) :
    IO ScenarioResult := do
  let observed : Except IO.Error (String × Bool) ←
    try
      pure (.ok (← action))
    catch e =>
      pure (.error e)
  match observed with
  | .error _ =>
      IO.println s!"trace-case|scenario={scenario}|outcome=outerError|cleanRelease=false"
      IO.println s!"trace-summary|scenario={scenario}|arms=1"
      pure { scenario := scenario, ok := false }
  | .ok (fields, judgedOk) =>
      IO.println s!"trace-case|scenario={scenario}|outcome={fields}|cleanRelease=true"
      IO.println s!"trace-summary|scenario={scenario}|arms=1"
      pure { scenario := scenario, ok := judgedOk }

private def runMachine {R : Type} (hooks : HookInterface)
    (machine : HookInterface → LeanIn.Async.CompletionOf SessionError R → IO Unit) :
    IO (Except SessionError R) := do
  let result ← IO.mkRef (none : Option (Except SessionError R))
  let completion : LeanIn.Async.CompletionOf SessionError R :=
    { done := fun value => result.set (some (.ok value)),
      fail := fun error => result.set (some (.error error)) }
  machine hooks completion
  match ← result.get with
  | some value => pure value
  | none =>
      throw (IO.userError
        "machine returned without invoking its completion synchronously")

private def judgeStreamHandshake (result : Except SessionError SessionDriverState)
    (st : StreamState) : String × Bool :=
  match result with
  | .error err => (s!"error:{sessionErrorTag err}", false)
  | .ok state =>
      let tags := state.events.map eventTag
      let joinedTags := String.intercalate "," tags
      let commands := st.writeLog.map writtenCommandTag
      let joinedCommands := String.intercalate "," commands
      let fields := s!"ok|events={tags.length}|eventTags={joinedTags}" ++
        s!"|writes={st.writeLog.length}|writeCommands={joinedCommands}" ++
        s!"|streamEvents={streamEventsField st.events}|spawned={st.spawned}"
      let ok := tags == ["completed:1:negotiate_protocol"] &&
        st.writeLog.length == 1 && commands == ["negotiate_protocol"] &&
        st.events == [StreamEvent.spawn] && st.spawned
      (fields, ok)

private def judgeStreamLifecycle (result : Except SessionError SessionDriverState)
    (st : StreamState) : String × Bool :=
  match result with
  | .error err => (s!"error:{sessionErrorTag err}", false)
  | .ok state =>
      let tags := state.events.map eventTag
      let expectedTags :=
        [ "completed:1:negotiate_protocol",
          "promptCompleted:2:result:true:completed:none",
          "settled" ]
      let joinedTags := String.intercalate "," tags
      let commands := st.writeLog.map writtenCommandTag
      let joinedCommands := String.intercalate "," commands
      let fields := s!"ok|events={tags.length}|eventTags={joinedTags}" ++
        s!"|settled={state.engine.settled}|parseErrors={state.parseErrors.length}" ++
        s!"|tornDown={state.tornDown}" ++
        s!"|streamEvents={streamEventsField st.events}" ++
        s!"|writes={st.writeLog.length}|writeCommands={joinedCommands}"
      let ok := tags == expectedTags && state.engine.settled &&
        state.parseErrors.isEmpty && state.tornDown &&
        st.events == [StreamEvent.spawn, StreamEvent.closeStdin, StreamEvent.terminate] &&
        st.writeLog.length == 2 && commands == ["negotiate_protocol", "prompt"]
      (fields, ok)

private def judgeStreamUnspawnedTeardown
    (result : Except SessionError SessionDriverState) (st : StreamState) :
    String × Bool :=
  match result with
  | .error (.readFailed detail) =>
      let detailMarker := detail == "frame source is not spawned"
      let fields := s!"error:readFailed|detailMarker={detailMarker}" ++
        s!"|streamEvents={streamEventsField st.events}" ++
        s!"|spawned={st.spawned}|terminated={st.terminated}"
      let ok := detailMarker &&
        st.events == [StreamEvent.closeStdin, StreamEvent.terminate] &&
        !st.spawned && !st.terminated
      (fields, ok)
  | other => (unexpectedFields other, false)

private partial def pumpUntilSettledIO (hooks : HookInterface)
    (state : SessionDriverState) : IO (Except SessionError SessionDriverState) := do
  if !state.stretchOpen then
    pure (.ok state)
  else
    let outcome ← runMachine hooks (fun hooks completion =>
      Session.pump.run hooks state completion)
    match outcome with
    | .error err => pure (.error err)
    | .ok (pumped, next) =>
        match pumped with
        | .eof => pure (.error (.readFailed "end of stream before settlement"))
        | .parseError _ => pumpUntilSettledIO hooks next
        | .line _ _ => pumpUntilSettledIO hooks next

private def streamHandshakeAction : IO (String × Bool) := do
  let transcript ← IO.FS.readBinFile "fixtures/fake_lifecycle.jsonl"
  let stream ← makeStreamHooks transcript
  let outcome ← runMachine stream.hooks (fun hooks completion =>
    Session.handshake.run hooks completion)
  let st ← stream.state.get
  pure (judgeStreamHandshake outcome st)

private def streamLifecycleAction : IO (String × Bool) := do
  let transcript ← IO.FS.readBinFile "fixtures/fake_lifecycle.jsonl"
  let stream ← makeStreamHooks transcript
  let handshake ← runMachine stream.hooks (fun hooks completion =>
    Session.handshake.run hooks completion)
  let result : Except SessionError SessionDriverState ←
    match handshake with
    | .error err => pure (.error err)
    | .ok state =>
        let sent ← runMachine stream.hooks (fun hooks completion =>
          Session.send.run hooks state (.prompt (promptParams "hello")) completion)
        match sent with
        | .error err => pure (.error err)
        | .ok submitted =>
            let settled ← pumpUntilSettledIO stream.hooks submitted
            match settled with
            | .error err => pure (.error err)
            | .ok settledState =>
                runMachine stream.hooks (fun hooks completion =>
                  Session.teardown.run hooks 1000 settledState completion)
  let st ← stream.state.get
  pure (judgeStreamLifecycle result st)

private def streamUnspawnedTeardownAction : IO (String × Bool) := do
  let stream ← makeStreamHooks ByteArray.empty
  let outcome ← runMachine stream.hooks (fun hooks completion =>
    Session.teardown.run hooks 1000 SessionDriverState.new completion)
  let st ← stream.state.get
  pure (judgeStreamUnspawnedTeardown outcome st)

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
      let missingToken := "/nonexistent/omp-rpc-p34-hooks-binary"
      let routeMarker := containsSubstr detail "child spawn failed"
      let tokenMarker := containsSubstr detail missingToken
      (s!"error:spawnFailed|routeMarker={routeMarker}|tokenMarker={tokenMarker}",
        routeMarker && tokenMarker)
  | other => (unexpectedFields other, false)

private def ompPlan (program : String) (extraArgs : List String) : SpawnPlan :=
  .omp { program := program, extraArgs := extraArgs }

private def lifecycleConfig (fakeChild : String) : SessionRunConfig :=
  sessionConfig 10000 (ompPlan fakeChild ["fixtures/fake_lifecycle.jsonl"])

private def drainEofConfig (fakeChild : String) : SessionRunConfig :=
  sessionConfig 10000 (ompPlan fakeChild ["fixtures/fake_drain.jsonl", "--drain-eof"])

private def writeFailedConfig (fakeChild : String) : SessionRunConfig :=
  sessionConfig 10000 (ompPlan fakeChild ["fixtures/fake_lifecycle.jsonl", "--close-stdin"])

private def readFailedConfig (fakeChild : String) : SessionRunConfig :=
  sessionConfig 10000 (ompPlan fakeChild ["fixtures/fake_lifecycle.jsonl", "--oversize"])

private def deadlineConfig (fakeChild : String) : SessionRunConfig :=
  sessionConfig 1000 (ompPlan fakeChild ["fixtures/fake_hold.jsonl", "--hold"])

private def renderRefusalConfig : SessionRunConfig :=
  sessionConfig 10000 (.omp { extraArgs := ["@blocked"] })

private def spawnFailureConfig : SessionRunConfig :=
  sessionConfig 10000 (.omp { program := "/nonexistent/omp-rpc-p34-hooks-binary" })

private def observeSession (scenario : String) (config : SessionRunConfig)
    (judge : Except SessionError SessionDriverState → String × Bool) :
    IO ScenarioResult :=
  observe scenario do
    let result ← runSession config
    pure (judge result)

private def runAll (fakeChild : String) : IO (List String) := do
  let streamHandshake ← observe "stream-handshake" streamHandshakeAction
  let streamLifecycle ← observe "stream-lifecycle" streamLifecycleAction
  let streamUnspawned ←
    observe "stream-unspawned-teardown" streamUnspawnedTeardownAction
  let childLifecycle ← observeSession "child-lifecycle"
    (lifecycleConfig fakeChild) judgeLifecycle
  let childDrainEof ← observeSession "child-drain-eof"
    (drainEofConfig fakeChild) judgeLifecycle
  let childWriteFailed ← observeSession "child-write-failed"
    (writeFailedConfig fakeChild) judgeWriteFailed
  let childReadFailed ← observeSession "child-read-failed"
    (readFailedConfig fakeChild) judgeReadFailed
  let childDeadline ← observeSession "child-deadline"
    (deadlineConfig fakeChild) judgeDeadline
  let childRenderRefusal ← observeSession "child-render-refusal"
    renderRefusalConfig judgeRenderRefusal
  let childSpawnFailure ← observeSession "child-spawn-failure"
    spawnFailureConfig judgeSpawnFailure
  let results :=
    [ streamHandshake, streamLifecycle, streamUnspawned, childLifecycle,
      childDrainEof, childWriteFailed, childReadFailed, childDeadline,
      childRenderRefusal, childSpawnFailure ]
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
      IO.eprintln "hook_trace: missing fakeChild path argument"
      (← IO.getStderr).flush
      pure 2
