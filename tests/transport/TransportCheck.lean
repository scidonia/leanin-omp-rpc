import OmpRpcTransport.LeanIn

/-! Executed behavior checks for `OmpRpcTransport.LeanIn`: the `Env` and `LineBuffer`
surfaces (environment merging, parent-environment parsing, child-environment assembly over
the real parent environment, JSONL line assembly), the `Child` hooks and top-level runner
over the fake child process, and direct hook driving (armed reads, post-close drain, write
refusals). Every scenario drives a public entry point and exits nonzero on any mismatch.
No network, model, or recorded transcript is used; TX5–TX8 spawn only the `fake_child`
executable over hand-written sanitized JSONL fixtures and use live-clock armed deadlines
for the drain scenarios, while TX4 reads `/proc/self/environ`. -/

private def utf8 (s : String) : ByteArray := String.toUTF8 s

private def bytesStr (bytes : ByteArray) : String :=
  match String.fromUTF8? bytes with
  | some text => reprStr text
  | none => s!"<{bytes.size} bytes: {reprStr bytes.toList}>"

private def lineListStr (lines : List ByteArray) : String :=
  "[" ++ String.intercalate ", " (lines.map bytesStr) ++ "]"

private def envListStr (entries : List (String × String)) : String :=
  reprStr entries

private def exceptEnvStr (result : Except EnvError (List (String × String))) : String :=
  match result with
  | .ok entries => s!"ok({envListStr entries})"
  | .error err => s!"error({reprStr err})"

private def exceptArrayStr (result : Except EnvError (Array (String × String))) : String :=
  match result with
  | .ok entries => s!"ok({reprStr entries.toList})"
  | .error err => s!"error({reprStr err})"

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

private def checkExcept [BEq ε] [BEq α] (label : String)
    (actual expected : Except ε α) (render : Except ε α → String) : Assertion :=
  let equal :=
    match actual, expected with
    | .ok a, .ok b => a == b
    | .error a, .error b => a == b
    | _, _ => false
  { label := label
    ok := equal
    detail := s!"actual={render actual} expected={render expected}" }

private def report (id : String) (assertions : List Assertion) : IO Nat := do
  let failed := assertions.filter (fun a => !a.ok)
  if failed.isEmpty then
    IO.println s!"PASS {id}"
    pure 0
  else
    for a in failed do
      IO.println s!"FAIL {id} {a.label}: {a.detail}"
    pure failed.length

private def runTX1 : IO Nat := do
  let inherited : List (String × String) := [("A", "1"), ("B", "2"), ("C", "3")]
  let delta : List (String × String) := [("B", "9"), ("D", "4"), ("B", "7")]
  let expected : List (String × String) := [("A", "1"), ("B", "7"), ("C", "3"), ("D", "4")]
  let assertions : List Assertion :=
    [ checkEq "merge updates in place, last wins, appends" (merge inherited delta)
        expected envListStr,
      checkEq "empty delta leaves inherited unchanged" (merge inherited []) inherited
        envListStr,
      checkEq "empty inherited with duplicate delta" (merge [] [("B", "9"), ("B", "7")])
        ([("B", "7")] : List (String × String)) envListStr ]
  report "TX1" assertions

private def runTX2 : IO Nat := do
  let okCase (label input : String) (expected : List (String × String)) : Assertion :=
    checkExcept label (parseEnviron (utf8 input)) (.ok expected) exceptEnvStr
  let errCase (label input expected : String) : Assertion :=
    checkExcept label (parseEnviron (utf8 input)) (.error (.malformedEntry expected))
      exceptEnvStr
  let nonUtf8 : ByteArray := ByteArray.mk #[65, 61, 255]
  let nonUtf8Assertion : Assertion :=
    match parseEnviron nonUtf8 with
    | .error (.malformedEntry detail) =>
        checkBool "non-UTF-8 entry refused with nonempty detail" (detail != "")
          s!"detail={reprStr detail}"
    | other =>
        checkBool "non-UTF-8 entry refused with nonempty detail" false
          s!"got {exceptEnvStr other}"
  let assertions : List Assertion :=
    [ okCase "trailing NUL tolerated, file order" "A=1\u0000B=2\u0000"
        [("A", "1"), ("B", "2")],
      okCase "final segment without trailing NUL" "A=1\u0000B=2"
        [("A", "1"), ("B", "2")],
      okCase "empty input has no entries" "" [],
      okCase "split at first =" "A=b=c\u0000" [("A", "b=c")],
      okCase "file order preserved, not sorted" "B=2\u0000A=1\u0000"
        [("B", "2"), ("A", "1")],
      errCase "entry without = refused" "FOO\u0000" "FOO",
      errCase "interior empty segment refused" "A=1\u0000\u0000B=2\u0000" "",
      errCase "single NUL refused" "\u0000" "",
      nonUtf8Assertion ]
  report "TX2" assertions

private def runTX3 : IO Nat := do
  let empty := LineBuffer.empty
  let (fragBuf1, fragLines1) := feed empty (utf8 "line")
  let (fragBuf2, fragLines2) := feed fragBuf1 (utf8 "\n")
  let (coalBuf, coalLines) := feed empty (utf8 "a\nbb\nccc\n")
  let (splitBuf1, splitLines1) := feed empty (utf8 "a\nb")
  let (splitBuf2, splitLines2) := feed splitBuf1 (utf8 "c\nd\n")
  let (retBuf1, retLines1) := feed empty (utf8 "x")
  let (retBuf2, retLines2) := feed retBuf1 (utf8 "y")
  let (emptyChunkBuf, emptyChunkLines) := feed retBuf2 (utf8 "")
  let (_blankBuf, blankLines) := feed empty (utf8 "a\n\nb\n")
  let (_crBuf, crLines) := feed empty (utf8 "a\r\nb\n")
  let drained : List ByteArray := drain ({ remainder := utf8 "abc" } : LineBuffer)
  let drainedEmpty : List ByteArray := drain LineBuffer.empty
  let assertions : List Assertion :=
    [ checkEq "fragmented step1 no lines" fragLines1 ([] : List ByteArray) lineListStr,
      checkEq "fragmented step1 remainder retained" fragBuf1.remainder (utf8 "line")
        bytesStr,
      checkEq "fragmented step2 line returned" fragLines2 [utf8 "line"] lineListStr,
      checkEq "fragmented step2 remainder empty" fragBuf2.remainder ByteArray.empty
        bytesStr,
      checkEq "coalesced lines in order" coalLines [utf8 "a", utf8 "bb", utf8 "ccc"]
        lineListStr,
      checkEq "coalesced remainder empty" coalBuf.remainder ByteArray.empty bytesStr,
      checkEq "split mid-line first line" splitLines1 [utf8 "a"] lineListStr,
      checkEq "split mid-line first remainder" splitBuf1.remainder (utf8 "b") bytesStr,
      checkEq "split mid-line reassembled lines" splitLines2 [utf8 "bc", utf8 "d"]
        lineListStr,
      checkEq "split mid-line final remainder empty" splitBuf2.remainder ByteArray.empty
        bytesStr,
      checkEq "remainder retained step1 no lines" retLines1 ([] : List ByteArray)
        lineListStr,
      checkEq "remainder retained step1 bytes" retBuf1.remainder (utf8 "x") bytesStr,
      checkEq "remainder retained step2 no lines" retLines2 ([] : List ByteArray)
        lineListStr,
      checkEq "remainder retained step2 bytes" retBuf2.remainder (utf8 "xy") bytesStr,
      checkEq "empty chunk no lines" emptyChunkLines ([] : List ByteArray) lineListStr,
      checkEq "empty chunk buffer unchanged" emptyChunkBuf retBuf2
        (fun b => bytesStr b.remainder),
      checkEq "empty lines are lines" blankLines [utf8 "a", utf8 "", utf8 "b"]
        lineListStr,
      checkEq "CR is content" crLines [utf8 "a\r", utf8 "b"] lineListStr,
      checkEq "drain nonempty remainder" drained [utf8 "abc"] lineListStr,
      checkEq "drain empty remainder" drainedEmpty ([] : List ByteArray) lineListStr ]
  report "TX3" assertions

private def runTX4 : IO Nat := do
  let delta : List (String × String) := [("OMP_RPC_TXCHECK_XYZ", "1")]
  let rendered : RenderedSpawn := { argv := ["omp", "--mode", "rpc"], env := delta }
  let parentBytes ← IO.FS.readBinFile "/proc/self/environ"
  let expected : Except EnvError (Array (String × String)) :=
    match parseEnviron parentBytes with
    | .ok parent => .ok (merge parent delta).toArray
    | .error err => .error err
  let actual ← childEnv rendered
  let assertion : Assertion :=
    checkExcept "childEnv over real parent environment" actual expected exceptArrayStr
  report "TX4" [assertion]

private def fixturePath (name : String) : String := s!"fixtures/{name}"

private def readFixtureLines (name : String) : IO (List String) := do
  let text ← IO.FS.readFile (System.FilePath.mk (fixturePath name))
  let parts := text.splitOn "\n"
  match parts.reverse with
  | "" :: rest => pure rest.reverse
  | _ => pure parts

private def decodeFixtureFrame (label text : String) : IO Frame := do
  match decodeFrame defaultMaxFrameBytes (utf8 text) with
  | .ok frame => pure frame
  | .error err => throw (IO.userError s!"{label} decode failed: {reprStr err}")

private def promptParams (message : String) : PromptParams :=
  { message := message, images := none, streamingBehavior := none }

private def sessionConfig (deadline : Nat) : SessionConfig :=
  { prompt := promptParams "hello", shutdownDeadlineMs := deadline }

private def containsSubstr (haystack needle : String) : Bool :=
  (haystack.splitOn needle).length > 1

private def promptStatusStr : PromptStatus → String
  | .completed => "completed"
  | .aborted => "aborted"
  | .error => "error"

private def promptErrorStr : Option PromptError → String
  | none => "none"
  | some e => s!"some({e.message})"

private def completionStr : PromptCompletion → String
  | .localAck ack => s!"localAck(agentInvoked={reprStr ack.agentInvoked})"
  | .result agentInvoked status error =>
      s!"result({agentInvoked},{promptStatusStr status},{promptErrorStr error})"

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
  "[" ++ String.intercalate ", " (outcomes.map outcomeStr) ++ "]"

private def resultStr : Except SessionError SessionSummary → String
  | .error err => s!"error({reprStr err})"
  | .ok summary =>
      s!"ok(outcomes={outcomesStr summary.outcomes}, parseErrors={reprStr summary.parseErrors}, settled={summary.state.settled})"

private def readResultStr : Except String SessionRead → String
  | .error detail => s!"error({reprStr detail})"
  | .ok .eof => "ok(eof)"
  | .ok .timedOut => "ok(timedOut)"
  | .ok (.line bytes) => s!"ok(line({bytesStr bytes}))"

private def checkReadEq (label : String) (actual expected : Except String SessionRead) :
    Assertion :=
  let equal :=
    match actual, expected with
    | .ok a, .ok b => a == b
    | .error a, .error b => a == b
    | _, _ => false
  { label := label
    ok := equal
    detail := s!"actual={readResultStr actual} expected={readResultStr expected}" }

private def checkUnitOk (label : String) (actual : Except String Unit) : Assertion :=
  match actual with
  | .ok () => { label := label, ok := true, detail := "actual=ok(())" }
  | .error e => { label := label, ok := false, detail := s!"actual=error({reprStr e})" }

private def checkUnitError (label expected : String) (actual : Except String Unit) :
    Assertion :=
  match actual with
  | .ok () => { label := label, ok := false, detail := "actual=ok(())" }
  | .error e =>
      { label := label
        ok := e == expected
        detail := s!"actual=error({reprStr e}) expected=error({reprStr expected})" }

private def runTX5 (fakeChild : String) : IO Nat := do
  let lines ← readFixtureLines "fake_lifecycle.jsonl"
  match lines with
  | _ :: negotiateLine :: _ :: [] =>
      let negotiateFrame ←
        decodeFixtureFrame "fake_lifecycle negotiate response" negotiateLine
      let options : SpawnOptions :=
        { program := fakeChild,
          extraArgs := [fixturePath "fake_lifecycle.jsonl"] }
      let expected : List EngineOutcome :=
        [ .correlatedResponse "1" "negotiate_protocol" negotiateFrame,
          .promptCompleted "2" (.result true .completed none),
          .settled ]
      let result ← runSession options (sessionConfig 10000)
      let assertions : List Assertion :=
        match result with
        | .error err =>
            [ checkBool "runSession returned ok summary" false
                s!"got error({reprStr err})" ]
        | .ok summary =>
            [ checkEq "outcomes bind decoded negotiate response and completion"
                summary.outcomes expected outcomesStr,
              checkEq "parseErrors empty" summary.parseErrors ([] : List WireError)
                (fun errs => reprStr errs),
              checkBool "state.settled" summary.state.settled
                s!"settled={summary.state.settled}" ]
      report "TX5" assertions
  | _ =>
      report "TX5"
        [ checkBool "fixture has three frame lines" false
            s!"line count {lines.length}" ]

private def runTX6 : IO Nat := do
  let config := sessionConfig 10000
  let renderResult ← runSession { extraArgs := ["@blocked"] } config
  let renderAssertion : Assertion :=
    match renderResult with
    | .error (.spawnFailed detail) =>
        checkBool "render refusal surfaces typed spawnFailed with route prefix"
          (detail.startsWith "spawn render refused" &&
            detail.length > "spawn render refused".length)
          s!"detail={reprStr detail}"
    | other =>
        checkBool "render refusal surfaces typed spawnFailed with route prefix" false
          s!"got {resultStr other}"
  let spawnResult ← runSession
    { program := "/nonexistent/omp-rpc-txcheck-binary" } config
  let spawnAssertion : Assertion :=
    match spawnResult with
    | .error (.spawnFailed detail) =>
        checkBool "missing binary surfaces typed spawnFailed with route substring"
          (containsSubstr detail "child spawn failed" &&
            detail.length > "child spawn failed".length)
          s!"detail={reprStr detail}"
    | other =>
        checkBool "missing binary surfaces typed spawnFailed with route substring" false
          s!"got {resultStr other}"
  report "TX6" [renderAssertion, spawnAssertion]

private def runTX7 (fakeChild : String) : IO Nat := do
  let options : SpawnOptions :=
    { program := fakeChild,
      extraArgs := [fixturePath "fake_hold.jsonl", "--hold"] }
  let result ← runSession options (sessionConfig 1000)
  let assertions : List Assertion :=
    match result with
    | .error .shutdownDeadlineExpired =>
        [ checkBool "armed drain deadline expires as shutdownDeadlineExpired" true
            "got error(shutdownDeadlineExpired)" ]
    | other =>
        [ checkBool "armed drain deadline expires as shutdownDeadlineExpired" false
            s!"got {resultStr other}" ]
  report "TX7" assertions

private structure HookRunResults where
  spawn : Except String Unit
  readReady : Except String SessionRead
  writeTrigger : Except String Unit
  readNegotiate : Except String SessionRead
  readDrainResult : Except String SessionRead
  readDrainEof : Except String SessionRead
  writeLate : Except String Unit

private def hookSequence (hooks : SessionHooks (LeanIn.Task.EAsync IO.Error)) :
    LeanIn.Task.EAsync IO.Error HookRunResults := do
  let spawn ← hooks.spawn
  let readReady ← hooks.readLine none
  let writeTrigger ← hooks.write (utf8 "trigger\n")
  let readNegotiate ← hooks.readLine (some 5000)
  let _ ← hooks.closeStdin
  let readDrainResult ← hooks.readLine (some 5000)
  let readDrainEof ← hooks.readLine (some 5000)
  let writeLate ← hooks.write (utf8 "late\n")
  pure
    { spawn := spawn
      readReady := readReady
      writeTrigger := writeTrigger
      readNegotiate := readNegotiate
      readDrainResult := readDrainResult
      readDrainEof := readDrainEof
      writeLate := writeLate }

private structure RefusalResults where
  writeBeforeSpawn : Except String Unit
  readBeforeSpawn : Except String SessionRead

private def refusalSequence (hooks : SessionHooks (LeanIn.Task.EAsync IO.Error)) :
    LeanIn.Task.EAsync IO.Error RefusalResults := do
  let writeBeforeSpawn ← hooks.write (utf8 "trigger\n")
  let readBeforeSpawn ← hooks.readLine none
  pure
    { writeBeforeSpawn := writeBeforeSpawn
      readBeforeSpawn := readBeforeSpawn }

private def runHooksAsync {α : Type} (prog : LeanIn.Task.EAsync IO.Error α) :
    IO (Except IO.Error α) := do
  let executor ← LeanIn.Sched.Executor.new LeanIn.Task.Item 256 1
  LeanIn.Runtime.run executor prog

private def runTX8 (fakeChild : String) : IO Nat := do
  let lines ← readFixtureLines "fake_drain.jsonl"
  match lines with
  | readyLine :: negotiateLine :: promptLine :: [] =>
      let readyBytes := utf8 readyLine
      let negotiateBytes := utf8 negotiateLine
      let promptBytes := utf8 promptLine
      let options : SpawnOptions :=
        { program := fakeChild,
          extraArgs := [fixturePath "fake_drain.jsonl", "--drain-eof"] }
      let hooks ← makeHooks options
      let sequence ← runHooksAsync (hookSequence hooks)
      let mainAssertions : List Assertion :=
        match sequence with
        | .error _ =>
            [ checkBool "hook sequence completed" false "outer IO error" ]
        | .ok r =>
            [ checkUnitOk "spawn succeeds" r.spawn,
              checkReadEq "readLine none returns immediate ready line" r.readReady
                (.ok (.line readyBytes)),
              checkUnitOk "write trigger succeeds" r.writeTrigger,
              checkReadEq "armed readLine returns negotiate response line"
                r.readNegotiate (.ok (.line negotiateBytes)),
              checkReadEq "post-close drain read returns prompt result line"
                r.readDrainResult (.ok (.line promptBytes)),
              checkReadEq "post-close drain reaches eof" r.readDrainEof (.ok .eof),
              match r.writeLate with
              | .error detail =>
                  checkBool "write after close fails with nonempty detail"
                    (detail != "") s!"detail={reprStr detail}"
              | .ok () =>
                  checkBool "write after close fails with nonempty detail" false
                    "write succeeded" ]
      let freshHooks ← makeHooks options
      let refusal ← runHooksAsync (refusalSequence freshHooks)
      let refusalAssertions : List Assertion :=
        match refusal with
        | .error _ =>
            [ checkBool "refusal sequence completed" false "outer IO error" ]
        | .ok r =>
            [ checkUnitError "write before spawn refused" "child is not spawned"
                r.writeBeforeSpawn,
              match r.readBeforeSpawn with
              | .error _ =>
                  checkBool "readLine before spawn refused" true "got error"
              | .ok read =>
                  checkBool "readLine before spawn refused" false
                    s!"got {readResultStr (.ok read)}" ]
      report "TX8" (mainAssertions ++ refusalAssertions)
  | _ =>
      report "TX8"
        [ checkBool "fixture has three frame lines" false
            s!"line count {lines.length}" ]

private def run (fakeChild : Option String) : IO UInt32 := do
  match fakeChild with
  | none =>
      IO.println "FAIL setup: transport_check requires the fake_child binary path as its first argument"
      pure 2
  | some fakeChild =>
      let mut failures := 0
      failures := failures + (← runTX1)
      failures := failures + (← runTX2)
      failures := failures + (← runTX3)
      failures := failures + (← runTX4)
      failures := failures + (← runTX5 fakeChild)
      failures := failures + (← runTX6)
      failures := failures + (← runTX7 fakeChild)
      failures := failures + (← runTX8 fakeChild)
      if failures == 0 then
        IO.println "transport checks: all passed"
        pure 0
      else
        IO.println s!"transport checks: {failures} failure(s)"
        pure 1

def main (args : List String) : IO UInt32 := do
  match args with
  | fakeChild :: _ => run (some fakeChild)
  | [] => run none
