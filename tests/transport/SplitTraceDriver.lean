import OmpRpcTransport.LeanIn

/-! Deterministic trace transcript for the public byte-stream session boundary.

The executable drives the scripted transcript source returned by
`OmpRpcTransport.LeanIn.Stream.makeStreamHooks` through the public `Session.handshake`,
`Session.send`, `Session.pump`, and `Session.teardown` machines. It names only the
stable public machines, `SessionDriverState` observation fields, `SessionError`,
`SessionEvent`, `SessionPump`, `StreamEvent`, and `StreamState`'s lifecycle and write
logs — never the hook's read field or a `SessionRead` constructor — so the same source
compiles against a line-shaped read hook and against a raw byte-chunk read hook.

Scenarios:

- `canonical-stream` — drives `fixtures/canonical_stream.jsonl`, a hand-written sanitized
  byte stream carrying a ready/negotiate handshake, a malformed line, a prompt
  acknowledgment, a two-chunk v2 `rpc_chunk` sequence completing a `get_state` response,
  a settled prompt result, and a final unterminated `get_state` response that the
  teardown drain delivers byte-for-byte at end of stream. The trace prints one intake
  observation per pump call and the final canonical observation: event tags and count,
  parse errors and tags, `settled`/`stretchOpen`/`tornDown` booleans, stream lifecycle
  events, and decoded written-command names and count.
- `cap-refusal` — drives an inline `defaultMaxFrameBytes + 1` unterminated transcript
  through `Session.handshake`; the typed `readFailed` carries the cap marker and cap
  value.

Every scenario runs inside a try/catch that records an outer `IO.Error` as a canonical
`outerError` outcome, prints one deterministic
`trace-case|scenario=...|outcome=...|cleanRelease=...` observation line, prints its
`trace-summary|scenario=...|arms=1` arm count, and counts one arm. The run ends with a
`trace-summary|scenario=total|arms=2` line. The transcript carries only result
constructors, stable event tags, decoded written-command names and counts, fixed
markers, and booleans — no paths, process ids, timings, hook call counts, hook-buffer
state, or operating-system error text. A scenario that does not produce its expected
outcome makes the executable print `trace-check|scenario=<id>|ok=false` lines and exit
nonzero; an unexpected argument is a setup error on stderr with exit status 2. -/

private def containsSubstr (haystack needle : String) : Bool :=
  (haystack.splitOn needle).length > 1

private def promptParams (message : String) : PromptParams :=
  { message := message, images := none, streamingBehavior := none }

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

private def wireErrorTag : WireError → String
  | .frameTooLarge size limit => s!"frameTooLarge:{size}:{limit}"
  | .invalidUtf8 => "invalidUtf8"
  | .malformedJson _ => "malformedJson"
  | .badFrameShape _ => "badFrameShape"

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

private partial def pumpUntilSettledIO (hooks : HookInterface)
    (state : SessionDriverState) (index : Nat) :
    IO (Except SessionError SessionDriverState) := do
  if !state.stretchOpen then
    pure (.ok state)
  else
    let outcome ← runMachine hooks (fun hooks completion =>
      Session.pump.run hooks state completion)
    match outcome with
    | .error err => pure (.error err)
    | .ok (pumped, next) =>
        match pumped with
        | .eof =>
            IO.println s!"trace-intake|scenario=canonical-stream|phase=pump|index={index}|outcome=eof"
            pure (.error (.readFailed "end of stream before settlement"))
        | .parseError err =>
            IO.println
              s!"trace-intake|scenario=canonical-stream|phase=pump|index={index}|outcome=parseError|errorTag={wireErrorTag err}"
            pumpUntilSettledIO hooks next (index + 1)
        | .line events _ =>
            let joined := String.intercalate "," (events.map eventTag)
            IO.println
              s!"trace-intake|scenario=canonical-stream|phase=pump|index={index}|outcome=line|events={events.length}|eventTags={joined}"
            pumpUntilSettledIO hooks next (index + 1)

private def canonicalStreamAction : IO (String × Bool) := do
  let transcript ← IO.FS.readBinFile "fixtures/canonical_stream.jsonl"
  let stream ← makeStreamHooks transcript
  let handshake ← runMachine stream.hooks (fun hooks completion =>
    Session.handshake.run hooks completion)
  match handshake with
  | .error err => pure (s!"error:{sessionErrorTag err}", false)
  | .ok handshakeState =>
      let sentPrompt ← runMachine stream.hooks (fun hooks completion =>
        Session.send.run hooks handshakeState (.prompt (promptParams "hello")) completion)
      match sentPrompt with
      | .error err => pure (s!"error:{sessionErrorTag err}", false)
      | .ok promptState =>
          let sentState ← runMachine stream.hooks (fun hooks completion =>
            Session.send.run hooks promptState .get_state completion)
          match sentState with
          | .error err => pure (s!"error:{sessionErrorTag err}", false)
          | .ok getStateSent =>
              let settledOutcome ← pumpUntilSettledIO stream.hooks getStateSent 1
              match settledOutcome with
              | .error err => pure (s!"error:{sessionErrorTag err}", false)
              | .ok settledState =>
                  let sentDrain ← runMachine stream.hooks (fun hooks completion =>
                    Session.send.run hooks settledState .get_state completion)
                  match sentDrain with
                  | .error err => pure (s!"error:{sessionErrorTag err}", false)
                  | .ok drainSent =>
                      let torn ← runMachine stream.hooks (fun hooks completion =>
                        Session.teardown.run hooks 1000 drainSent completion)
                      let st ← stream.state.get
                      match torn with
                      | .error err => pure (s!"error:{sessionErrorTag err}", false)
                      | .ok finalState =>
                          let tags := finalState.events.map eventTag
                          let joinedTags := String.intercalate "," tags
                          let parseTags := finalState.parseErrors.map wireErrorTag
                          let joinedParse := String.intercalate "," parseTags
                          let commands := st.writeLog.map writtenCommandTag
                          let joinedCommands := String.intercalate "," commands
                          let fields :=
                            s!"ok|events={tags.length}|eventTags={joinedTags}" ++
                            s!"|parseErrors={finalState.parseErrors.length}" ++
                            s!"|parseErrorTags={joinedParse}" ++
                            s!"|settled={finalState.engine.settled}" ++
                            s!"|stretchOpen={finalState.stretchOpen}" ++
                            s!"|tornDown={finalState.tornDown}" ++
                            s!"|streamEvents={streamEventsField st.events}" ++
                            s!"|writes={st.writeLog.length}|writeCommands={joinedCommands}"
                          let expectedTags :=
                            [ "completed:1:negotiate_protocol",
                              "completed:2:prompt",
                              "completed:3:get_state",
                              "promptCompleted:2:result:true:completed:none",
                              "settled",
                              "completed:4:get_state" ]
                          let ok := tags == expectedTags &&
                            finalState.parseErrors.length == 1 &&
                            parseTags == ["malformedJson"] &&
                            finalState.engine.settled &&
                            !finalState.stretchOpen &&
                            finalState.tornDown &&
                            st.events ==
                              [StreamEvent.spawn, StreamEvent.closeStdin,
                               StreamEvent.terminate] &&
                            st.writeLog.length == 4 &&
                            commands ==
                              ["negotiate_protocol", "prompt", "get_state", "get_state"]
                          pure (fields, ok)

private def capRefusalAction : IO (String × Bool) := do
  let oversize :=
    ByteArray.mk (Array.replicate (defaultMaxFrameBytes + 1) (97 : UInt8))
  let precondition :=
    defaultMaxFrameBytes == 1048576 && oversize.size > defaultMaxFrameBytes
  let stream ← makeStreamHooks oversize
  let outcome ← runMachine stream.hooks (fun hooks completion =>
    Session.handshake.run hooks completion)
  let st ← stream.state.get
  match outcome with
  | .error (.readFailed detail) =>
      let capMarker := containsSubstr detail "exceeded the read cap"
      let capValue := containsSubstr detail s!"{defaultMaxFrameBytes}"
      let detailNonEmpty := detail != ""
      let fields :=
        s!"error:readFailed|capMarker={capMarker}|capValue={capValue}" ++
        s!"|detailNonEmpty={detailNonEmpty}" ++
        s!"|streamEvents={streamEventsField st.events}"
      let ok := precondition && capMarker && capValue && detailNonEmpty &&
        st.events == [StreamEvent.spawn]
      pure (fields, ok)
  | .error err => pure (s!"error:{sessionErrorTag err}", false)
  | .ok _ => pure ("ok", false)

private def runAll : IO (List String) := do
  let canonical ← observe "canonical-stream" canonicalStreamAction
  let cap ← observe "cap-refusal" capRefusalAction
  let results := [canonical, cap]
  IO.println s!"trace-summary|scenario=total|arms={results.length}"
  pure (results.filterMap (fun r => if r.ok then none else some r.scenario))

def main (args : List String) : IO UInt32 := do
  match args with
  | [] =>
      let failures ← runAll
      for scenario in failures do
        IO.println s!"trace-check|scenario={scenario}|ok=false"
      (← IO.getStdout).flush
      if failures.isEmpty then pure 0 else pure 1
  | _ :: _ =>
      IO.eprintln "split_trace: unexpected argument (this driver takes no arguments)"
      (← IO.getStderr).flush
      pure 2
