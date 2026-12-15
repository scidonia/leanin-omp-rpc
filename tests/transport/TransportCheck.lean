import OmpRpcTransport.LeanIn

/-! Executed behavior checks for `OmpRpcTransport.LeanIn`: the `Env` and `LineBuffer`
surfaces (environment merging, parent-environment parsing, child-environment assembly over
the real parent environment, JSONL line assembly), the `Child` hooks and top-level runner
over the fake child process, direct hook driving (armed reads, post-close drain, write
refusals), and the live `omp --mode rpc --no-session` handshake driven through those hooks
without a model call. Every scenario drives a public entry point and exits nonzero on any
mismatch. No network, model, or recorded transcript is used; TX5–TX8 spawn only the `fake_child` executable over hand-written sanitized JSONL fixtures and use live-clock
armed deadlines for the drain scenarios, TX10 repeats the full direct-hook teardown cycle
100 times against the same fixture and fake child, TX11 drives a deterministic mid-session
write failure through `runSession` with the fake child's `--close-stdin` flag, TX9 spawns the real `omp` binary on PATH
without a prompt frame, and TX4 reads `/proc/self/environ`. -/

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

private def sessionConfig (deadline : Nat) : SessionRunConfig :=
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

private def eventStr : SessionEvent → String
  | .completed id command response =>
      s!"completed({id},{command},{encodeFrame response})"
  | .failed command id error code =>
      s!"failed({command},{id},{reprStr error},{reprStr code})"
  | .staleCompletion id command frame =>
      s!"staleCompletion({id},{command},{encodeFrame frame})"
  | .uncorrelatedFrame frame => s!"uncorrelatedFrame({encodeFrame frame})"
  | .promptCompleted id completion => s!"promptCompleted({id},{completionStr completion})"
  | .promptNotAccepted id error code =>
      s!"promptNotAccepted({id},{reprStr error},{reprStr code})"
  | .yielded => "yielded"
  | .settled => "settled"
  | .messageDelivered messageId _ => s!"messageDelivered({reprStr messageId})"
  | .messageMismatch messageId _ => s!"messageMismatch({reprStr messageId})"

private def eventsStr (events : List SessionEvent) : String :=
  "[" ++ String.intercalate ", " (events.map eventStr) ++ "]"

private def resultStr : Except SessionError SessionDriverState → String
  | .error err => s!"error({reprStr err})"
  | .ok state =>
      s!"ok(events={eventsStr state.events}, parseErrors={reprStr state.parseErrors}, settled={state.engine.settled})"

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

/-- Capture an async computation's `IO.Error`-channel failure as a value, so a throw from a
hook is returned as a typed result instead of aborting the sequence. -/
private def captureEAsyncError {α : Type} (a : LeanIn.Task.EAsync IO.Error α) :
    LeanIn.Task.EAsync IO.Error (Except IO.Error α) :=
  ⟨fun k ctx => a.step (fun r ctx' => k (.ok r) ctx') ctx⟩

private def checkIoUnitOk (label : String) (actual : Except IO.Error Unit) : Assertion :=
  match actual with
  | .ok () => { label := label, ok := true, detail := "actual=ok(())" }
  | .error err =>
      { label := label, ok := false, detail := s!"actual=error({err})" }

private def checkReadLineFrameEq (label : String) (actual : Except String SessionRead)
    (expected : Frame) : Assertion :=
  match actual with
  | .ok (.line bytes) =>
      match decodeFrame defaultMaxFrameBytes bytes with
      | .ok frame =>
          checkBool label (frame == expected)
            s!"actual={encodeFrame frame} expected={encodeFrame expected}"
      | .error err =>
          checkBool label false
            s!"actual=line(decode error {reprStr err}) expected={encodeFrame expected}"
  | other =>
      checkBool label false
        s!"actual={readResultStr other} expected=line({encodeFrame expected})"

private def runTX5 (fakeChild : String) : IO Nat := do
  let lines ← readFixtureLines "fake_lifecycle.jsonl"
  match lines with
  | _ :: negotiateLine :: _ :: [] =>
      let negotiateFrame ←
        decodeFixtureFrame "fake_lifecycle negotiate response" negotiateLine
      let options : SpawnOptions :=
        { program := fakeChild,
          extraArgs := [fixturePath "fake_lifecycle.jsonl"] }
      let expected : List SessionEvent :=
        [ .completed "1" "negotiate_protocol" negotiateFrame,
          .promptCompleted "2" (.result true .completed none),
          .settled ]
      let result ← runSession options (sessionConfig 10000)
      let assertions : List Assertion :=
        match result with
        | .error err =>
            [ checkBool "runSession returned ok finalState" false
                s!"got error({reprStr err})" ]
        | .ok finalState =>
            [ checkEq "events bind decoded negotiate response and completion"
                finalState.events expected eventsStr,
              checkEq "parseErrors empty" finalState.parseErrors ([] : List WireError)
                (fun errs => reprStr errs),
              checkBool "engine settled" finalState.engine.settled
                s!"settled={finalState.engine.settled}" ]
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
  terminate : Except IO.Error Unit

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
  let terminate ← captureEAsyncError hooks.terminate
  pure
    { spawn := spawn
      readReady := readReady
      writeTrigger := writeTrigger
      readNegotiate := readNegotiate
      readDrainResult := readDrainResult
      readDrainEof := readDrainEof
      writeLate := writeLate
      terminate := terminate }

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
      let sequence ←
        try
          runHooksAsync (hookSequence hooks)
        catch e =>
          pure (.error e)
      let mainAssertions : List Assertion :=
        match sequence with
        | .error err =>
            [ checkBool "hook sequence completed" false s!"outer IO error: {err}" ]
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
                    "write succeeded",
              checkIoUnitOk "terminate completes without error after child self-exit"
                r.terminate ]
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

private structure TeardownCycleResults where
  spawn : Except String Unit
  readReady : Except String SessionRead
  writeTrigger : Except String Unit
  readNegotiate : Except String SessionRead
  readDrainResult : Except String SessionRead
  readDrainEof : Except String SessionRead
  terminate : Except IO.Error Unit

private def teardownCycle (hooks : SessionHooks (LeanIn.Task.EAsync IO.Error)) :
    LeanIn.Task.EAsync IO.Error TeardownCycleResults := do
  let spawn ← hooks.spawn
  let readReady ← hooks.readLine none
  let writeTrigger ← hooks.write (utf8 "trigger\n")
  let readNegotiate ← hooks.readLine (some 5000)
  let _ ← hooks.closeStdin
  let readDrainResult ← hooks.readLine (some 5000)
  let readDrainEof ← hooks.readLine (some 5000)
  let terminate ← captureEAsyncError hooks.terminate
  pure
    { spawn := spawn
      readReady := readReady
      writeTrigger := writeTrigger
      readNegotiate := readNegotiate
      readDrainResult := readDrainResult
      readDrainEof := readDrainEof
      terminate := terminate }

private def runTX10 (fakeChild : String) : IO Nat := do
  let lines ← readFixtureLines "fake_drain.jsonl"
  match lines with
  | readyLine :: negotiateLine :: promptLine :: [] =>
      let readyFrame ← decodeFixtureFrame "fake_drain ready frame" readyLine
      let negotiateFrame ← decodeFixtureFrame "fake_drain negotiate response" negotiateLine
      let promptFrame ← decodeFixtureFrame "fake_drain prompt result" promptLine
      let options : SpawnOptions :=
        { program := fakeChild,
          extraArgs := [fixturePath "fake_drain.jsonl", "--drain-eof"] }
      let mut cycleAssertions : List Assertion := []
      for cycle in List.range 100 do
        let cycleResult ←
          try
            let hooks ← makeHooks options
            runHooksAsync (teardownCycle hooks)
          catch e =>
            pure (.error e)
        let assertions : List Assertion :=
          match cycleResult with
          | .error err =>
              [ checkBool s!"cycle {cycle}: completed without IO exception" false
                  s!"outer IO error: {err}" ]
          | .ok r =>
              [ checkUnitOk s!"cycle {cycle}: spawn succeeds" r.spawn,
                checkReadLineFrameEq
                  s!"cycle {cycle}: readLine none returns ready frame"
                  r.readReady readyFrame,
                checkUnitOk s!"cycle {cycle}: write trigger succeeds" r.writeTrigger,
                checkReadLineFrameEq
                  s!"cycle {cycle}: armed readLine returns negotiate response frame"
                  r.readNegotiate negotiateFrame,
                checkReadLineFrameEq
                  s!"cycle {cycle}: post-close drain read returns prompt result frame"
                  r.readDrainResult promptFrame,
                checkReadEq s!"cycle {cycle}: post-close drain reaches eof"
                  r.readDrainEof (.ok .eof),
                checkIoUnitOk s!"cycle {cycle}: terminate completes without error"
                  r.terminate ]
        cycleAssertions := cycleAssertions ++ assertions
      report "TX10" cycleAssertions
  | _ =>
      report "TX10"
        [ checkBool "fixture has three frame lines" false
            s!"line count {lines.length}" ]

private def runTX11 (fakeChild : String) : IO Nat := do
  let options : SpawnOptions :=
    { program := fakeChild,
      extraArgs := [fixturePath "fake_lifecycle.jsonl", "--close-stdin"] }
  let outcome : Except IO.Error (Except SessionError SessionDriverState) ←
    try
      pure (.ok (← runSession options (sessionConfig 10000)))
    catch e =>
      pure (.error e)
  let assertions : List Assertion :=
    match outcome with
    | .error err =>
        [ checkBool "runSession returns typed writeFailed with nonempty detail" false
            s!"outer IO error: {err}",
          checkBool "loop released cleanly after the reap on the error path" false
            s!"outer IO error: {err}" ]
    | .ok result =>
        [ match result with
          | .error (.writeFailed detail) =>
              checkBool "runSession returns typed writeFailed with nonempty detail"
                (detail != "") s!"detail={reprStr detail}"
          | other =>
              checkBool "runSession returns typed writeFailed with nonempty detail"
                false s!"got {resultStr other}",
          checkBool "loop released cleanly after the reap on the error path" true
            "runSession returned a typed result" ]
  report "TX11" assertions

private def runTX12 (fakeChild : String) : IO Nat := do
  let capPrecondition : Assertion :=
    checkBool "read-cap precondition: the wire default frame limit is below the oversize line"
      (defaultMaxFrameBytes < 2097152)
      s!"defaultMaxFrameBytes={defaultMaxFrameBytes} oversizeBytes=2097152"
  let options : SpawnOptions :=
    { program := fakeChild,
      extraArgs := [fixturePath "fake_lifecycle.jsonl", "--oversize"] }
  let outcome : Except IO.Error (Except SessionError SessionDriverState) ←
    try
      pure (.ok (← runSession options (sessionConfig 10000)))
    catch e =>
      pure (.error e)
  let assertions : List Assertion :=
    match outcome with
    | .error err =>
        [ capPrecondition,
          checkBool "runSession returns typed readFailed with cap marker" false
            s!"outer IO error: {err}",
          checkBool "result is not shutdownDeadlineExpired" false
            s!"outer IO error: {err}" ]
    | .ok result =>
        [ capPrecondition,
          match result with
          | .error (.readFailed detail) =>
              let marker := "exceeded the read cap"
              let markerOk :=
                match detail.splitOn marker with
                | _ :: remainder :: _ => remainder != ""
                | _ => false
              checkBool "runSession returns typed readFailed with cap marker" markerOk
                s!"detail={reprStr detail}"
          | other =>
              checkBool "runSession returns typed readFailed with cap marker" false
                s!"got {resultStr other}",
          checkBool "result is not shutdownDeadlineExpired"
            (match result with
             | .error .shutdownDeadlineExpired => false
             | _ => true)
            s!"got {resultStr result}" ]
  report "TX12" assertions

private structure TailSequenceResults where
  spawn : Except String Unit
  readReady : Except String SessionRead
  writeTrigger : Except String Unit
  readNegotiate : Except String SessionRead
  readTail : Except String SessionRead
  readEof : Except String SessionRead
  terminate : Except IO.Error Unit

private def tailSequence (hooks : SessionHooks (LeanIn.Task.EAsync IO.Error)) :
    LeanIn.Task.EAsync IO.Error TailSequenceResults := do
  let spawn ← hooks.spawn
  let readReady ← hooks.readLine none
  let writeTrigger ← hooks.write (utf8 "trigger\n")
  let readNegotiate ← hooks.readLine (some 5000)
  let _ ← hooks.closeStdin
  let readTail ← hooks.readLine (some 5000)
  let readEof ← hooks.readLine (some 5000)
  let terminate ← captureEAsyncError hooks.terminate
  pure
    { spawn := spawn
      readReady := readReady
      writeTrigger := writeTrigger
      readNegotiate := readNegotiate
      readTail := readTail
      readEof := readEof
      terminate := terminate }

private def runTX13 (fakeChild : String) : IO Nat := do
  let lines ← readFixtureLines "fake_tail.jsonl"
  match lines with
  | readyLine :: negotiateLine :: promptLine :: [] =>
      let promptBytes := utf8 promptLine
      let readyFrame ← decodeFixtureFrame "fake_tail ready frame" readyLine
      let negotiateFrame ← decodeFixtureFrame "fake_tail negotiate response" negotiateLine
      let promptFrame ← decodeFixtureFrame "fake_tail prompt result" promptLine
      let options : SpawnOptions :=
        { program := fakeChild,
          extraArgs := [fixturePath "fake_tail.jsonl", "--tail-no-newline"] }
      let sequence ←
        try
          let hooks ← makeHooks options
          runHooksAsync (tailSequence hooks)
        catch e =>
          pure (.error e)
      let assertions : List Assertion :=
        match sequence with
        | .error err =>
            [ checkBool "hook sequence completed" false s!"outer IO error: {err}" ]
        | .ok r =>
            [ checkUnitOk "spawn succeeds" r.spawn,
              checkReadLineFrameEq "readLine none returns ready frame"
                r.readReady readyFrame,
              checkUnitOk "write trigger succeeds" r.writeTrigger,
              checkReadLineFrameEq "armed readLine returns negotiate response frame"
                r.readNegotiate negotiateFrame,
              checkReadLineFrameEq
                "post-close armed read delivers the unterminated tail as one final line"
                r.readTail promptFrame,
              match r.readTail with
              | .ok (.line bytes) =>
                  checkEq "post-close tail line bytes equal the fixture's third line"
                    bytes promptBytes bytesStr
              | other =>
                  checkBool "post-close tail line bytes equal the fixture's third line"
                    false s!"actual={readResultStr other}",
              checkReadEq "read after the final tail line reaches eof" r.readEof (.ok .eof),
              checkIoUnitOk "terminate completes without error after child self-exit"
                r.terminate ]
      report "TX13" assertions
  | _ =>
      report "TX13"
        [ checkBool "fixture has three frame lines" false
            s!"line count {lines.length}" ]

private structure LiveResults where
  spawn : Except String Unit
  ready : Except String (Frame × Nat × List String)
  writeNegotiate : Except String Unit
  negotiateResponse : Except String (Frame × Nat × List String)
  writeGetState : Except String Unit
  getStateResponse : Except String (Frame × Nat × List String)
  writeGarbage : Except String Unit
  parseFailure : Except String (Frame × Nat × List String)
  drain : Except String (Nat × List String)
  writes : List ByteArray

private def decodeWrittenOutgoing (bytes : ByteArray) : Except WireError Frame :=
  let line :=
    if bytes.size > 0 && bytes.get! (bytes.size - 1) == 10 then
      bytes.extract 0 (bytes.size - 1)
    else
      bytes
  decodeFrame defaultMaxFrameBytes line

private def frameKind (frame : Frame) : String :=
  match frame with
  | .ready .. => "ready"
  | .response id command success _ _ _ =>
      s!"response(id={reprStr id},command={reprStr command},success={success})"
  | .unknown_frame _ => "unknown_frame"
  | _ => "event"

private def briefFrame (frame : Frame) : String :=
  match frame with
  | .ready protocolVersion supported maxFrameBytes maxReassembledFrameBytes supportsBash =>
      s!"ready(protocolVersion={reprStr protocolVersion},supportedProtocolVersions={reprStr supported},maxFrameBytes={reprStr maxFrameBytes},maxReassembledFrameBytes={reprStr maxReassembledFrameBytes},supportsBashExcludeFromContext={reprStr supportsBash})"
  | .response id command success data error code =>
      let dataStr :=
        match data with
        | .noData => "noData"
        | .negotiateProtocol version => s!"negotiateProtocol({version})"
        | .sessionState state =>
            s!"sessionState(modelPresent={state.model.isSome})"
        | .raw _ => "raw"
        | _ => "other"
      s!"response(id={reprStr id},command={reprStr command},success={success},data={dataStr},error={reprStr error},code={reprStr code})"
  | .negotiate_protocol id params =>
      s!"negotiate_protocol(id={reprStr id},protocolVersion={params.protocolVersion})"
  | .get_state id => s!"get_state(id={reprStr id})"
  | .prompt id _ => s!"prompt(id={reprStr id})"
  | .unknown_frame _ => "unknown_frame"
  | _ => "event"

private def outgoingWriteStr (bytes : ByteArray) : String :=
  match decodeWrittenOutgoing bytes with
  | .ok frame => briefFrame frame
  | .error err => s!"undecodable({reprStr err}) raw={bytesStr bytes}"

private def writesListStr (writes : List ByteArray) : String :=
  "[" ++ String.intercalate ", " (writes.map outgoingWriteStr) ++ "]"

private def exceptUnitStr : Except String Unit → String
  | .ok () => "ok"
  | .error detail => s!"error({detail})"

private def liveReadStr
    (result : Except String (Frame × Nat × List String)) : String :=
  match result with
  | .error detail => s!"error({detail})"
  | .ok (frame, skipped, labels) =>
      s!"ok(frame={briefFrame frame}, skipped={skipped}, skippedKinds={reprStr labels})"

private def drainStr (result : Except String (Nat × List String)) : String :=
  match result with
  | .error detail => s!"error({detail})"
  | .ok (skipped, labels) =>
      s!"ok(eof reached, skipped={skipped}, skippedKinds={reprStr labels})"

private def isReadyFrame : Frame → Bool
  | .ready .. => true
  | _ => false

private def readyAdvertisesV2 : Frame → Bool
  | .ready protocolVersion supported _ _ _ =>
      match supported with
      | some versions => versions.contains 2
      | none => protocolVersion == some 2
  | _ => false

private def isNegotiateRequest : Frame → Bool
  | .negotiate_protocol (some "1") params => params.protocolVersion == 2
  | _ => false

private def isGetStateRequest : Frame → Bool
  | .get_state (some "2") => true
  | _ => false

private def isNegotiateResponse : Frame → Bool
  | .response id command success data _ _ =>
      id == some "1" && command == "negotiate_protocol" && success &&
        match data with
        | .negotiateProtocol version => version == 2
        | _ => false
  | _ => false

private def isGetStateResponse : Frame → Bool
  | .response id command success data _ _ =>
      id == some "2" && command == "get_state" && success &&
        match data with
        | .sessionState _ => true
        | _ => false
  | _ => false

private def isParseFailure : Frame → Bool
  | .response _ command success _ (some error) _ =>
      command == "parse" && !success && error != ""
  | _ => false

private def liveNegotiateFrame : Frame :=
  .negotiate_protocol (some "1") { protocolVersion := 2 }

private def liveGetStateFrame : Frame :=
  .get_state (some "2")

private def liveGarbageLine : String := "garbage-not-json"

private def ioLift {α : Type} (act : IO α) : LeanIn.Task.EAsync IO.Error α :=
  LeanIn.Task.EAsync.ofAsync (LeanIn.Task.Async.ofIO act)

private def recordWrite (hooks : SessionHooks (LeanIn.Task.EAsync IO.Error))
    (writes : IO.Ref (List ByteArray)) (bytes : ByteArray) :
    LeanIn.Task.EAsync IO.Error (Except String Unit) := do
  let _ ← ioLift (writes.modify (fun existing => existing ++ [bytes]))
  hooks.write bytes

private partial def readLiveUntil
    (hooks : SessionHooks (LeanIn.Task.EAsync IO.Error))
    (budget : Option Nat) (accept : Frame → Bool) :
    Nat → Nat → List String →
    LeanIn.Task.EAsync IO.Error (Except String (Frame × Nat × List String))
  | 0, skipped, _ =>
      pure (.error s!"no matching frame after {skipped} skipped line(s)")
  | fuel + 1, skipped, labels => do
      match ← hooks.readLine budget with
      | .error detail => pure (.error s!"readLine failed: {detail}")
      | .ok .eof =>
          pure (.error s!"eof before matching frame after {skipped} skipped line(s)")
      | .ok .timedOut =>
          pure (.error s!"timedOut before matching frame after {skipped} skipped line(s)")
      | .ok (.line bytes) =>
          match decodeFrame defaultMaxFrameBytes bytes with
          | .error err =>
              pure (.error s!"decode failed after {skipped} skipped line(s): {reprStr err}")
          | .ok frame =>
              if accept frame then
                pure (.ok (frame, skipped, labels))
              else
                readLiveUntil hooks budget accept fuel (skipped + 1)
                  (labels ++ [frameKind frame])

private partial def drainLiveToEof
    (hooks : SessionHooks (LeanIn.Task.EAsync IO.Error))
    (budget : Nat) :
    Nat → Nat → List String →
    LeanIn.Task.EAsync IO.Error (Except String (Nat × List String))
  | 0, skipped, _ =>
      pure (.error s!"drain did not reach eof after {skipped} line(s)")
  | fuel + 1, skipped, labels => do
      match ← hooks.readLine (some budget) with
      | .error detail =>
          pure (.error s!"drain readLine failed after {skipped} line(s): {detail}")
      | .ok .eof => pure (.ok (skipped, labels))
      | .ok .timedOut =>
          pure (.error s!"drain timedOut after {skipped} line(s) with budget {budget} ms")
      | .ok (.line bytes) =>
          match decodeFrame defaultMaxFrameBytes bytes with
          | .error err =>
              pure (.error s!"drain decode failed after {skipped} line(s): {reprStr err}")
          | .ok frame =>
              drainLiveToEof hooks budget fuel (skipped + 1) (labels ++ [frameKind frame])

private def liveSequence (hooks : SessionHooks (LeanIn.Task.EAsync IO.Error)) :
    LeanIn.Task.EAsync IO.Error LiveResults := do
  let writesRef ← ioLift (IO.mkRef ([] : List ByteArray))
  let spawn ← hooks.spawn
  let ready ←
    match spawn with
    | .error detail => pure (.error s!"spawn failed: {detail}")
    | .ok () => readLiveUntil hooks none isReadyFrame 16 0 []
  let negotiatePayload := utf8 (encodeFrame liveNegotiateFrame ++ "\n")
  let writeNegotiate ←
    match ready with
    | .error _ => pure (.error "write negotiate_protocol not reached")
    | .ok _ => recordWrite hooks writesRef negotiatePayload
  let negotiateResponse ←
    match writeNegotiate with
    | .error detail => pure (.error s!"write negotiate_protocol failed: {detail}")
    | .ok () => readLiveUntil hooks none isNegotiateResponse 16 0 []
  let getStatePayload := utf8 (encodeFrame liveGetStateFrame ++ "\n")
  let writeGetState ←
    match negotiateResponse with
    | .error _ => pure (.error "write get_state not reached")
    | .ok _ => recordWrite hooks writesRef getStatePayload
  let getStateResponse ←
    match writeGetState with
    | .error detail => pure (.error s!"write get_state failed: {detail}")
    | .ok () => readLiveUntil hooks none isGetStateResponse 16 0 []
  let garbagePayload := utf8 (liveGarbageLine ++ "\n")
  let writeGarbage ←
    match getStateResponse with
    | .error _ => pure (.error "write parse-recovery garbage line not reached")
    | .ok _ => recordWrite hooks writesRef garbagePayload
  let parseFailure ←
    match writeGarbage with
    | .error detail => pure (.error s!"write garbage line failed: {detail}")
    | .ok () => readLiveUntil hooks none isParseFailure 16 0 []
  let _ ← hooks.closeStdin
  let drain ←
    match parseFailure with
    | .error _ => pure (.error "drain not reached")
    | .ok _ => drainLiveToEof hooks 10000 16 0 []
  hooks.terminate
  let writes ← ioLift writesRef.get
  pure
    { spawn := spawn
      ready := ready
      writeNegotiate := writeNegotiate
      negotiateResponse := negotiateResponse
      writeGetState := writeGetState
      getStateResponse := getStateResponse
      writeGarbage := writeGarbage
      parseFailure := parseFailure
      drain := drain
      writes := writes }

private def runTX9 (ompPath : String) : IO Nat := do
  let options : SpawnOptions :=
    { program := ompPath, session := .withoutSession }
  IO.println
    s!"TX9 transcript: options program={reprStr ompPath} session=.withoutSession envDelta=[] extraArgs=[]"
  match render options with
  | .ok rendered =>
      IO.println
        s!"TX9 transcript: rendered argv={reprStr rendered.argv} env={reprStr rendered.env} (env is a delta over inherited /proc/self/environ)"
  | .error err =>
      IO.println s!"TX9 transcript: render error={reprStr err}"
  let hooks ← makeHooks options
  let sequence ← runHooksAsync (liveSequence hooks)
  match sequence with
  | .error _ =>
      IO.println "TX9 transcript: outer IO error"
      report "TX9"
        [ checkBool "live hook sequence completed" false "outer IO error" ]
  | .ok results =>
      IO.println s!"TX9 transcript: spawn={exceptUnitStr results.spawn}"
      IO.println s!"TX9 transcript: ready={liveReadStr results.ready}"
      IO.println
        s!"TX9 transcript: write negotiate_protocol frame={reprStr (encodeFrame liveNegotiateFrame)} result={exceptUnitStr results.writeNegotiate}"
      IO.println
        s!"TX9 transcript: negotiate_response={liveReadStr results.negotiateResponse}"
      IO.println
        s!"TX9 transcript: write get_state frame={reprStr (encodeFrame liveGetStateFrame)} result={exceptUnitStr results.writeGetState}"
      IO.println
        s!"TX9 transcript: get_state_response={liveReadStr results.getStateResponse}"
      IO.println
        s!"TX9 transcript: write garbage line={reprStr liveGarbageLine} result={exceptUnitStr results.writeGarbage}"
      IO.println s!"TX9 transcript: parse_failure={liveReadStr results.parseFailure}"
      IO.println "TX9 transcript: closeStdin=closed"
      IO.println s!"TX9 transcript: drain={drainStr results.drain} budget=10000"
      IO.println "TX9 transcript: terminate=done"
      IO.println s!"TX9 transcript: outgoing_writes={writesListStr results.writes}"
      let readyAssertion : Assertion :=
        match results.ready with
        | .error detail =>
            checkBool "ready frame received and advertises v2" false detail
        | .ok (frame, skipped, labels) =>
            checkBool "ready frame received and advertises v2"
              (isReadyFrame frame && readyAdvertisesV2 frame)
              s!"frame={briefFrame frame} skipped={skipped} kinds={reprStr labels}"
      let negotiateAssertion : Assertion :=
        match results.negotiateResponse with
        | .error detail =>
            checkBool "negotiate_protocol n1 correlated success v2" false detail
        | .ok (frame, skipped, labels) =>
            checkBool "negotiate_protocol n1 correlated success v2"
              (isNegotiateResponse frame)
              s!"frame={briefFrame frame} skipped={skipped} kinds={reprStr labels}"
      let getStateAssertion : Assertion :=
        match results.getStateResponse with
        | .error detail =>
            checkBool "get_state s1 correlated success with typed state" false detail
        | .ok (frame, skipped, labels) =>
            checkBool "get_state s1 correlated success with typed state"
              (isGetStateResponse frame)
              s!"frame={briefFrame frame} skipped={skipped} kinds={reprStr labels}"
      let parseFailureAssertion : Assertion :=
        match results.parseFailure with
        | .error detail =>
            checkBool "garbage line yields typed parse failure response" false detail
        | .ok (frame, skipped, labels) =>
            checkBool "garbage line yields typed parse failure response"
              (isParseFailure frame)
              s!"frame={briefFrame frame} skipped={skipped} kinds={reprStr labels}"
      let drainAssertion : Assertion :=
        match results.drain with
        | .error detail =>
            checkBool "armed drain after closeStdin reaches eof" false detail
        | .ok (skipped, labels) =>
            checkBool "armed drain after closeStdin reaches eof" true
              s!"skipped={skipped} kinds={reprStr labels}"
      let writesAssertion : Assertion :=
        match results.writes with
        | [negotiateBytes, getStateBytes, garbageBytes] =>
            let negotiateOk :=
              match decodeWrittenOutgoing negotiateBytes with
              | .ok frame => isNegotiateRequest frame
              | .error _ => false
            let getStateOk :=
              match decodeWrittenOutgoing getStateBytes with
              | .ok frame => isGetStateRequest frame
              | .error _ => false
            let garbageOk :=
              match decodeWrittenOutgoing garbageBytes with
              | .error _ => true
              | .ok _ => false
            checkBool
              "outgoing writes are exactly negotiate_protocol id 1, get_state id 2, and garbage (no prompt frame)"
              (negotiateOk && getStateOk && garbageOk)
              s!"writes={reprStr (results.writes.map outgoingWriteStr)} negotiateOk={negotiateOk} getStateOk={getStateOk} garbageOk={garbageOk}"
        | other =>
            checkBool
              "outgoing writes are exactly negotiate_protocol id 1, get_state id 2, and garbage (no prompt frame)"
              false
              s!"write count {other.length} writes={reprStr (other.map outgoingWriteStr)}"
      report "TX9"
        [ checkUnitOk "spawn succeeds" results.spawn,
          readyAssertion,
          checkUnitOk "write negotiate_protocol succeeds" results.writeNegotiate,
          negotiateAssertion,
          checkUnitOk "write get_state succeeds" results.writeGetState,
          getStateAssertion,
          checkUnitOk "write garbage line succeeds" results.writeGarbage,
          parseFailureAssertion,
          drainAssertion,
          writesAssertion ]

private def run (fakeChild : Option String) (ompPath : Option String) : IO UInt32 := do
  match fakeChild, ompPath with
  | none, _ =>
      IO.println "FAIL setup: transport_check requires the fake_child binary path as its first argument"
      pure 2
  | some _, none =>
      IO.println "FAIL setup: transport_check requires the omp binary path as its second argument"
      pure 2
  | some fakeChild, some ompPath =>
      let mut failures := 0
      failures := failures + (← runTX1)
      failures := failures + (← runTX2)
      failures := failures + (← runTX3)
      failures := failures + (← runTX4)
      failures := failures + (← runTX5 fakeChild)
      failures := failures + (← runTX6)
      failures := failures + (← runTX7 fakeChild)
      failures := failures + (← runTX8 fakeChild)
      failures := failures + (← runTX10 fakeChild)
      failures := failures + (← runTX11 fakeChild)
      failures := failures + (← runTX12 fakeChild)
      failures := failures + (← runTX13 fakeChild)
      failures := failures + (← runTX9 ompPath)
      if failures == 0 then
        IO.println "transport checks: all passed"
        pure 0
      else
        IO.println s!"transport checks: {failures} failure(s)"
        pure 1

def main (args : List String) : IO UInt32 := do
  match args with
  | fakeChild :: ompPath :: _ => run (some fakeChild) (some ompPath)
  | fakeChild :: [] => run (some fakeChild) none
  | [] => run none none
