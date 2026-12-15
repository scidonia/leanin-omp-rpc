import OmpRpc.Session
import OmpRpc.Value
import OmpRpc.Wire

/-! Executed checks for the `OmpRpc.Session` lifecycle driver. Every scenario drives the
public `Session.run` entry point over a pure scripted monad whose hooks record every
invocation, its argument bytes, and its armed budget, and exits nonzero on any mismatch.
The scenario fixtures are hand-written sanitized JSONL read by this harness only. -/

private def stripNewline (s : String) : String :=
  match s.toList.reverse with
  | '\n' :: rest => String.ofList rest.reverse
  | _ => s

private def readText (name : String) : IO String := do
  let s ← IO.FS.readFile (System.FilePath.mk s!"fixtures/{name}")
  pure (stripNewline s)

private def readBytes (name : String) : IO ByteArray := do
  let text ← readText name
  pure (String.toUTF8 text)

private def loadFrame (name : String) : IO Frame := do
  let text ← readText name
  match decodeFrame defaultMaxFrameBytes (String.toUTF8 text) with
  | .ok frame => pure frame
  | .error err => throw (IO.userError s!"fixture {name} decode failed: {reprStr err}")

private inductive ScriptEntry where
  | spawn (result : Except String Unit)
  | write (result : Except String Unit)
  | read (result : Except String SessionRead)
  | closeStdin
  | terminate

private def entryName : ScriptEntry → String
  | .spawn _ => "spawn"
  | .write _ => "write"
  | .read _ => "readLine"
  | .closeStdin => "closeStdin"
  | .terminate => "terminate"

private inductive Action where
  | spawn
  | write (bytes : ByteArray)
  | readLine (budget : Option Nat)
  | closeStdin
  | terminate
  deriving BEq

private structure ScriptState where
  pending : List ScriptEntry
  log : List Action := []
  setupError : Option String := none

private abbrev ScriptM := StateM ScriptState

private def recordAction (action : Action) : ScriptM Unit := do
  let st ← get
  set { st with log := st.log ++ [action] }

private def failSetup (message : String) : ScriptM Unit := do
  let st ← get
  match st.setupError with
  | some _ => pure ()
  | none => set { st with setupError := some message }

private def takeEntry (label : String) : ScriptM (Option ScriptEntry) := do
  let st ← get
  match st.pending with
  | [] =>
      set { st with
        setupError := some
          s!"script exhausted: {label} hook was called with no scripted result" }
      pure none
  | entry :: rest =>
      set { st with pending := rest }
      pure (some entry)

private def scriptSpawn : ScriptM (Except String Unit) := do
  recordAction .spawn
  match ← takeEntry "spawn" with
  | some (.spawn result) => pure result
  | some entry =>
      failSetup s!"spawn hook expected a spawn script entry, got {entryName entry}"
      pure (.error "script mismatch")
  | none => pure (.error "script exhausted")

private def scriptWrite (bytes : ByteArray) : ScriptM (Except String Unit) := do
  recordAction (.write bytes)
  match ← takeEntry "write" with
  | some (.write result) => pure result
  | some entry =>
      failSetup s!"write hook expected a write script entry, got {entryName entry}"
      pure (.error "script mismatch")
  | none => pure (.error "script exhausted")

private def scriptReadLine (budget : Option Nat) :
    ScriptM (Except String SessionRead) := do
  recordAction (.readLine budget)
  match ← takeEntry "readLine" with
  | some (.read result) => pure result
  | some entry =>
      failSetup s!"readLine hook expected a read script entry, got {entryName entry}"
      pure (.ok .eof)
  | none => pure (.ok .eof)

private def scriptCloseStdin : ScriptM Unit := do
  recordAction .closeStdin
  match ← takeEntry "closeStdin" with
  | some .closeStdin => pure ()
  | some entry =>
      failSetup s!"closeStdin hook expected a closeStdin script entry, got {entryName entry}"
  | none => pure ()

private def scriptTerminate : ScriptM Unit := do
  recordAction .terminate
  match ← takeEntry "terminate" with
  | some .terminate => pure ()
  | some entry =>
      failSetup s!"terminate hook expected a terminate script entry, got {entryName entry}"
  | none => pure ()

private def scriptHooks : SessionHooks ScriptM :=
  { spawn := scriptSpawn
    write := scriptWrite
    readLine := scriptReadLine
    closeStdin := scriptCloseStdin
    terminate := scriptTerminate }

private def execute (config : SessionConfig) (script : List ScriptEntry) :
    Except SessionError SessionSummary × ScriptState :=
  (Session.run scriptHooks config).run { pending := script }

private def promptParams (message : String) : PromptParams :=
  { message := message, images := none, streamingBehavior := none }

private def baseConfig : SessionConfig :=
  { prompt := promptParams "hello", shutdownDeadlineMs := 5000 }

private def negotiateFrame : Frame :=
  Frame.negotiate_protocol (some "1") { protocolVersion := 2 }

private def promptFrame (config : SessionConfig) : Frame :=
  Frame.prompt (some "2") config.prompt

private def writeBytes (frame : Frame) : ByteArray :=
  String.toUTF8 (encodeFrame frame ++ "\n")

private def bytesStr (bytes : ByteArray) : String :=
  match String.fromUTF8? bytes with
  | some text => reprStr text
  | none => s!"<{bytes.size} bytes>"

private def actionStr : Action → String
  | .spawn => "spawn"
  | .write bytes => s!"write({bytesStr bytes})"
  | .readLine none => "readLine none"
  | .readLine (some budget) => s!"readLine (some {budget})"
  | .closeStdin => "closeStdin"
  | .terminate => "terminate"

private def actionsStr (actions : List Action) : String :=
  actions.foldl (fun acc action => acc ++ actionStr action ++ "; ") "(empty)"

private def statusStr : PromptStatus → String
  | .completed => "completed"
  | .aborted => "aborted"
  | .error => "error"

private def promptErrorStr : Option PromptError → String
  | none => "none"
  | some e => s!"some({e.message})"

private def completionStr : PromptCompletion → String
  | .localAck ack => s!"localAck(agentInvoked={reprStr ack.agentInvoked})"
  | .result agentInvoked status error =>
      s!"result({agentInvoked},{statusStr status},{promptErrorStr error})"

private def outcomeStr : EngineOutcome → String
  | .correlatedResponse id command response =>
      s!"correlatedResponse({id},{command},{encodeFrame response})"
  | .promptCompleted id completion => s!"promptCompleted({id},{completionStr completion})"
  | .promptNotAccepted id error code =>
      s!"promptNotAccepted({id},{reprStr error},{reprStr code})"
  | .stalePromptCompletion id completion =>
      s!"stalePromptCompletion({id},{completionStr completion})"
  | .uncorrelatedFrame frame => s!"uncorrelatedFrame({encodeFrame frame})"
  | .yielded => "yielded"
  | .settled => "settled"
  | .messageDelivered messageId message =>
      s!"messageDelivered({reprStr messageId},{encodeFrame (.message_end message messageId)})"
  | .messageMismatch messageId assembled =>
      s!"messageMismatch({reprStr messageId},{encodeFrame (.message_end (.assistant assembled) messageId)})"

private def outcomesStr (outcomes : List EngineOutcome) : String :=
  outcomes.foldl (fun acc o => acc ++ outcomeStr o ++ "; ") "(empty)"

private def promptTableStr (entries : List (String × PromptProgress)) : String :=
  entries.foldl (fun acc (id, progress) =>
    let label := match progress with
      | .awaitingResult => "awaitingResult"
      | .completed => "completed"
    acc ++ s!"({id},{label}) ") "(empty)"

private def stateStr (state : EngineState) : String :=
  s!"pendingCommands={reprStr state.pendingCommands} pendingPrompts={promptTableStr state.pendingPrompts} nextId={state.nextId} settled={state.settled}"

private def resultStr : Except SessionError SessionSummary → String
  | .error err => s!"error({reprStr err})"
  | .ok summary =>
      s!"ok(outcomes={outcomesStr summary.outcomes}, parseErrors={reprStr summary.parseErrors}, {stateStr summary.state})"

private structure Assertion where
  label : String
  ok : Bool
  detail : String

private def checkEq [BEq α] (label : String) (actual expected : α)
    (render : α → String) : Assertion :=
  { label := label
    ok := actual == expected
    detail := s!"actual={render actual} expected={render expected}" }

private def checkBool (label : String) (ok : Bool) (detail : String) : Assertion :=
  { label := label, ok := ok, detail := detail }

private def report (id : String) (setupError : Option String)
    (assertions : List Assertion) : IO Nat := do
  match setupError with
  | some message =>
      IO.println s!"FAIL {id}: setup failure: {message}"
      pure 1
  | none =>
      let failed := assertions.filter (fun a => !a.ok)
      if failed.isEmpty then
        IO.println s!"PASS {id}"
        pure 0
      else
        for a in failed do
          IO.println s!"FAIL {id} {a.label}: {a.detail}"
        pure failed.length

private def runSE1 : IO Nat := do
  let readyV2 ← readBytes "ready_v2_capability.jsonl"
  let negotiateRespBytes ← readBytes "response_negotiate_protocol_2.jsonl"
  let promptRespBytes ← readBytes "response_prompt_2.jsonl"
  let agentStart ← readBytes "agent_start.jsonl"
  let agentEndYielded ← readBytes "agent_end_yielded.jsonl"
  let promptResult2 ← readBytes "prompt_result_completed_settled_2.jsonl"
  let turnEnd ← readBytes "turn_end.jsonl"
  let negotiateResp ← loadFrame "response_negotiate_protocol_2.jsonl"
  let promptResp ← loadFrame "response_prompt_2.jsonl"
  let config := baseConfig
  let script : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (.line readyV2)),
      .write (.ok ()),
      .read (.ok (.line negotiateRespBytes)),
      .write (.ok ()),
      .read (.ok (.line promptRespBytes)),
      .read (.ok (.line agentStart)),
      .read (.ok (.line agentEndYielded)),
      .read (.ok (.line promptResult2)),
      .closeStdin,
      .read (.ok (.line turnEnd)),
      .read (.ok .eof),
      .terminate ]
  let (result, st) := execute config script
  let expectedOutcomes : List EngineOutcome :=
    [ .correlatedResponse "1" "negotiate_protocol" negotiateResp,
      .correlatedResponse "2" "prompt" promptResp,
      .yielded,
      .promptCompleted "2" (.result true .completed none),
      .settled ]
  let expectedLog : List Action :=
    [ .spawn,
      .readLine none,
      .write (writeBytes negotiateFrame),
      .readLine none,
      .write (writeBytes (promptFrame config)),
      .readLine none,
      .readLine none,
      .readLine none,
      .readLine none,
      .closeStdin,
      .readLine (some config.shutdownDeadlineMs),
      .readLine (some config.shutdownDeadlineMs),
      .terminate ]
  let resultAssertions : List Assertion :=
    match result with
    | .error _ => [checkBool "result" false s!"got {resultStr result}"]
    | .ok summary =>
        [ checkEq "outcomes" summary.outcomes expectedOutcomes outcomesStr,
          checkEq "parseErrors" summary.parseErrors ([] : List WireError)
            (fun errs => reprStr errs),
          checkBool "state settled" summary.state.settled (stateStr summary.state),
          checkEq "pendingPrompts" summary.state.pendingPrompts [("2", .completed)]
            promptTableStr,
          checkEq "pendingCommands" summary.state.pendingCommands
            ([] : List (String × String)) (fun entries => reprStr entries),
          checkEq "nextId" summary.state.nextId 3 toString ]
  let logAssertion := checkEq "action log" st.log expectedLog actionsStr
  report "SE1" st.setupError (resultAssertions ++ [logAssertion])

private def runSE2 : IO Nat := do
  let config := baseConfig
  let script : List ScriptEntry := [ .spawn (.error "exec failed") ]
  let (result, st) := execute config script
  let expectedLog : List Action := [ .spawn ]
  let resultAssertion : Assertion :=
    match result with
    | .error err =>
        checkBool "result" (err == .spawnFailed "exec failed")
          s!"got {resultStr result}"
    | .ok _ => checkBool "result" false s!"got {resultStr result}"
  let logAssertion := checkEq "action log" st.log expectedLog actionsStr
  report "SE2" st.setupError [resultAssertion, logAssertion]

private def runSE3 : IO Nat := do
  let readyV2 ← readBytes "ready_v2_capability.jsonl"
  let negotiateRespBytes ← readBytes "response_negotiate_protocol_2.jsonl"
  let malformed ← readBytes "malformed.jsonl"
  let agentStart ← readBytes "agent_start.jsonl"
  let promptResult2 ← readBytes "prompt_result_completed_settled_2.jsonl"
  let negotiateResp ← loadFrame "response_negotiate_protocol_2.jsonl"
  let config := baseConfig
  let script : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (.line readyV2)),
      .write (.ok ()),
      .read (.ok (.line negotiateRespBytes)),
      .write (.ok ()),
      .read (.ok (.line malformed)),
      .read (.ok (.line agentStart)),
      .read (.ok (.line promptResult2)),
      .closeStdin,
      .read (.ok .eof),
      .terminate ]
  let (result, st) := execute config script
  let expectedOutcomes : List EngineOutcome :=
    [ .correlatedResponse "1" "negotiate_protocol" negotiateResp,
      .promptCompleted "2" (.result true .completed none),
      .settled ]
  let expectedLog : List Action :=
    [ .spawn,
      .readLine none,
      .write (writeBytes negotiateFrame),
      .readLine none,
      .write (writeBytes (promptFrame config)),
      .readLine none,
      .readLine none,
      .readLine none,
      .closeStdin,
      .readLine (some config.shutdownDeadlineMs),
      .terminate ]
  let resultAssertions : List Assertion :=
    match result with
    | .error _ => [checkBool "result" false s!"got {resultStr result}"]
    | .ok summary =>
        let parseErrorsOk : Bool :=
          match summary.parseErrors with
          | [.malformedJson detail] => detail != ""
          | _ => false
        [ checkBool "parseErrors one malformedJson with nonempty detail"
            parseErrorsOk s!"parseErrors={reprStr summary.parseErrors}",
          checkEq "outcomes" summary.outcomes expectedOutcomes outcomesStr ]
  let logAssertion := checkEq "action log" st.log expectedLog actionsStr
  report "SE3" st.setupError (resultAssertions ++ [logAssertion])

private def runSE4 : IO Nat := do
  let readyV2 ← readBytes "ready_v2_capability.jsonl"
  let negotiateRespBytes ← readBytes "response_negotiate_protocol_2.jsonl"
  let promptResult2 ← readBytes "prompt_result_completed_settled_2.jsonl"
  let config := baseConfig
  let script : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (.line readyV2)),
      .write (.ok ()),
      .read (.ok (.line negotiateRespBytes)),
      .write (.ok ()),
      .read (.ok (.line promptResult2)),
      .closeStdin,
      .read (.ok .timedOut),
      .terminate ]
  let (result, st) := execute config script
  let expectedLog : List Action :=
    [ .spawn,
      .readLine none,
      .write (writeBytes negotiateFrame),
      .readLine none,
      .write (writeBytes (promptFrame config)),
      .readLine none,
      .closeStdin,
      .readLine (some config.shutdownDeadlineMs),
      .terminate ]
  let resultAssertion : Assertion :=
    match result with
    | .error err =>
        checkBool "result" (err == .shutdownDeadlineExpired)
          s!"got {resultStr result}"
    | .ok _ => checkBool "result" false s!"got {resultStr result}"
  let logAssertion := checkEq "action log" st.log expectedLog actionsStr
  report "SE4" st.setupError [resultAssertion, logAssertion]

private def runSE5 : IO Nat := do
  let readyV1 ← readBytes "ready_v1_supported.jsonl"
  let config := baseConfig
  let script : List ScriptEntry :=
    [ .spawn (.ok ()),
      .read (.ok (.line readyV1)),
      .terminate ]
  let (result, st) := execute config script
  let expectedLog : List Action :=
    [ .spawn,
      .readLine none,
      .terminate ]
  let resultAssertion : Assertion :=
    match result with
    | .error err =>
        checkBool "result" (err == .engineFailed (.protocolUnsupported [1]))
          s!"got {resultStr result}"
    | .ok _ => checkBool "result" false s!"got {resultStr result}"
  let logAssertion := checkEq "action log" st.log expectedLog actionsStr
  report "SE5" st.setupError [resultAssertion, logAssertion]

private def run : IO UInt32 := do
  let mut failures := 0
  failures := failures + (← runSE1)
  failures := failures + (← runSE2)
  failures := failures + (← runSE3)
  failures := failures + (← runSE4)
  failures := failures + (← runSE5)
  if failures == 0 then
    IO.println "session checks: all passed"
    pure 0
  else
    IO.println s!"session checks: {failures} failure(s)"
    pure 1

def main : IO UInt32 := run
