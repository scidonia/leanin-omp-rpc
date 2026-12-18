import OmpRpcTransport.LeanIn

/-! Executed behavior checks for `OmpRpcTransport.LeanIn`: the `Env` surface
(environment merging, parent-environment parsing, child-environment assembly over
the real parent environment), the `Child` hooks and top-level runner
over the fake child process, direct hook driving (armed reads, post-close drain, write
refusals), and the live `omp --mode rpc --no-session` handshake driven through those hooks
without a model call. Every scenario drives a public entry point and exits nonzero on any
mismatch. No network, model, or recorded transcript is used; TX5–TX8 spawn only the `fake_child` executable over hand-written sanitized JSONL fixtures and use live-clock
armed deadlines for the drain scenarios, TX10 repeats the full direct-hook teardown cycle
100 times against the same fixture and fake child, TX11 drives a deterministic mid-session
write failure through `runSession` with the fake child's `--close-stdin` flag, TX14 and
TX15 drive `.custom` spawn plans through the `fake_wrapper` fixture (which records the exact
argv and environment it received and execs the fake child) via `runSession` and `makeHooks`,
TX16 drives a `.custom` missing-program spawn failure through `runSession`, TX17 drives `Session.attach`
over hooks built by `makeHooks` from a `.custom` plan through the `fake_wrapper` and a fixture serving the
ready, negotiate response, and open_session response frames, TX9 spawns the real `omp` binary on PATH
without a prompt frame (with `--skip-live` as the third argument the check runs
TX1–TX2, TX4–TX17, and SX1–SX4 and omits TX9 — the omp-less/CI mode; `run.sh` prints the skip
line), and TX4 reads `/proc/self/environ`. SX1 drives the public scripted stream hooks
`makeStreamHooks` directly over the fixture line bytes and inline transcripts (no child,
no clock, no network, no model), and SX2–SX4 drive the session machines over those hooks
with fixture transcripts and an inline oversize line. -/

private def utf8 (s : String) : ByteArray := String.toUTF8 s

private def bytesStr (bytes : ByteArray) : String :=
  match String.fromUTF8? bytes with
  | some text => reprStr text
  | none => s!"<{bytes.size} bytes: {reprStr bytes.toList}>"

private def newlineByte : ByteArray := ByteArray.mk #[0x0A]

/-- Append a frame's trailing newline to its bytes, as the fake child emits each scripted
frame. -/
private def withNewline (bytes : ByteArray) : ByteArray := bytes ++ newlineByte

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


private def runTX4 : IO Nat := do
  let delta : List (String × String) := [("OMP_RPC_TXCHECK_XYZ", "1")]
  let parentBytes ← IO.FS.readBinFile "/proc/self/environ"
  let expected : Except EnvError (Array (String × String)) :=
    match parseEnviron parentBytes with
    | .ok parent => .ok (merge parent delta).toArray
    | .error err => .error err
  let actual ← childEnv delta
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

private def sessionConfig (deadline : Nat) (plan : SpawnPlan := .omp {}) : SessionRunConfig :=
  { prompt := promptParams "hello", shutdownDeadlineMs := deadline, spawn := plan }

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

private def assistantEventStr : AssistantMessageEvent → String
  | .start _ => "start"
  | .textStart contentIndex _ => s!"textStart({contentIndex})"
  | .textDelta contentIndex delta _ => s!"textDelta({contentIndex},{reprStr delta})"
  | .textEnd contentIndex content _ => s!"textEnd({contentIndex},{reprStr content})"
  | .thinkingStart contentIndex _ => s!"thinkingStart({contentIndex})"
  | .thinkingDelta contentIndex delta _ => s!"thinkingDelta({contentIndex},{reprStr delta})"
  | .thinkingEnd contentIndex content _ => s!"thinkingEnd({contentIndex},{reprStr content})"
  | .imageEnd contentIndex _ _ => s!"imageEnd({contentIndex})"
  | .toolCallStart contentIndex _ => s!"toolCallStart({contentIndex})"
  | .toolCallDelta contentIndex delta _ => s!"toolCallDelta({contentIndex},{reprStr delta})"
  | .toolCallEnd contentIndex toolCall _ => s!"toolCallEnd({contentIndex},{reprStr toolCall.id})"
  | .done _ message =>
      s!"done({encodeFrame (.message_end (.assistant message) none)})"
  | .error _ error =>
      s!"error({encodeFrame (.message_end (.assistant error) none)})"

private def eventStr : SessionEvent → String
  | .completed id command response =>
      s!"completed({id},{command},{encodeFrame response})"
  | .failed command id error code =>
      s!"failed({command},{id},{reprStr error},{reprStr code})"
  | .completionRefused id command detail =>
      s!"completionRefused({id},{command},{reprStr detail})"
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
  | .messageDelta messageId event =>
      s!"messageDelta({reprStr messageId},{assistantEventStr event})"
  | .tier3Event _ _ => "tier3Event"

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
  | .ok (.chunk bytes) => s!"ok(chunk({bytesStr bytes}))"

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

/-- Await one spawn or write hook entry through the executor route, propagating its raw
`IO.Error` failure channel on the machine's failure channel and returning its typed
result. -/
private async def awaitSpawnOrWrite (hooks : HookInterface)
    (entry : LeanIn.Task.Async (Except IO.Error (Except String Unit))) :
    Except String Unit := do
  let outcome : Except IO.Error (Except String Unit) :=
    await (LeanIn.Async.awaitOp hooks.push entry)
  match outcome with
  | .ok value => return value
  | .error ioErr => throw ioErr

/-- Await one readChunk hook entry through the executor route, propagating its raw
`IO.Error` failure channel on the machine's failure channel and returning its typed
result. -/
private async def awaitReadChunk (hooks : HookInterface)
    (entry : LeanIn.Task.Async (Except IO.Error (Except String SessionRead))) :
    Except String SessionRead := do
  let outcome : Except IO.Error (Except String SessionRead) :=
    await (LeanIn.Async.awaitOp hooks.push entry)
  match outcome with
  | .ok value => return value
  | .error ioErr => throw ioErr

/-- Await the closeStdin hook entry through the executor route, propagating a raw
`IO.Error` failure on the machine's failure channel. -/
private async def awaitCloseStdin (hooks : HookInterface) : Unit := do
  let outcome : Except IO.Error Unit :=
    await (LeanIn.Async.awaitOp hooks.push hooks.closeStdin)
  match outcome with
  | .ok () => return ()
  | .error ioErr => throw ioErr

/-- Await the terminate hook entry through the executor route, propagating a raw
`IO.Error` failure on the machine's failure channel. -/
private async def awaitTerminate (hooks : HookInterface) : Unit := do
  let outcome : Except IO.Error Unit :=
    await (LeanIn.Async.awaitOp hooks.push hooks.terminate)
  match outcome with
  | .ok () => return ()
  | .error ioErr => throw ioErr

private def checkIoUnitOk (label : String) (actual : Except IO.Error Unit) : Assertion :=
  match actual with
  | .ok () => { label := label, ok := true, detail := "actual=ok(())" }
  | .error err =>
      { label := label, ok := false, detail := s!"actual=error({err})" }

private def checkReadChunkFrameEq (label : String) (actual : Except String SessionRead)
    (expected : Frame) : Assertion :=
  match actual with
  | .ok (.chunk bytes) =>
      if bytes.size > 0 && bytes.get! (bytes.size - 1) == 0x0A then
        match decodeFrame defaultMaxFrameBytes
            (bytes.extract 0 (bytes.size - 1)) with
        | .ok frame =>
            checkBool label (frame == expected)
              s!"actual={encodeFrame frame} expected={encodeFrame expected}"
        | .error err =>
            checkBool label false
              s!"actual=chunk(decode error {reprStr err}) expected={encodeFrame expected}"
      else
        checkBool label false
          s!"actual=chunk({bytesStr bytes}) expected=chunk(line({encodeFrame expected})+\n)"
  | other =>
      checkBool label false
        s!"actual={readResultStr other} expected=chunk(line({encodeFrame expected})+\n)"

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
      let result ← runSession (sessionConfig 10000 (.omp options))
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
  let renderResult ← runSession (sessionConfig 10000 (.omp { extraArgs := ["@blocked"] }))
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
    (sessionConfig 10000 (.omp { program := "/nonexistent/omp-rpc-txcheck-binary" }))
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
  let result ← runSession (sessionConfig 1000 (.omp options))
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

private async def hookSequence (hooks : HookInterface) : HookRunResults := do
  let spawn : Except String Unit :=
    await (awaitSpawnOrWrite.run hooks hooks.spawn)
  let readReady : Except String SessionRead :=
    await (awaitReadChunk.run hooks (hooks.readChunk none))
  let writeTrigger : Except String Unit :=
    await (awaitSpawnOrWrite.run hooks (hooks.write (utf8 "trigger\n")))
  let readNegotiate : Except String SessionRead :=
    await (awaitReadChunk.run hooks (hooks.readChunk (some 5000)))
  let _closed : Unit := await (awaitCloseStdin.run hooks)
  let readDrainResult : Except String SessionRead :=
    await (awaitReadChunk.run hooks (hooks.readChunk (some 5000)))
  let readDrainEof : Except String SessionRead :=
    await (awaitReadChunk.run hooks (hooks.readChunk (some 5000)))
  let writeLate : Except String Unit :=
    await (awaitSpawnOrWrite.run hooks (hooks.write (utf8 "late\n")))
  let terminate : Except IO.Error Unit :=
    await (LeanIn.Async.awaitOp hooks.push hooks.terminate)
  let results : HookRunResults :=
    { spawn := spawn
      readReady := readReady
      writeTrigger := writeTrigger
      readNegotiate := readNegotiate
      readDrainResult := readDrainResult
      readDrainEof := readDrainEof
      writeLate := writeLate
      terminate := terminate }
  return results

private structure RefusalResults where
  writeBeforeSpawn : Except String Unit
  readBeforeSpawn : Except String SessionRead

private async def refusalSequence (hooks : HookInterface) : RefusalResults := do
  let writeBeforeSpawn : Except String Unit :=
    await (awaitSpawnOrWrite.run hooks (hooks.write (utf8 "trigger\n")))
  let readBeforeSpawn : Except String SessionRead :=
    await (awaitReadChunk.run hooks (hooks.readChunk none))
  let results : RefusalResults :=
    { writeBeforeSpawn := writeBeforeSpawn
      readBeforeSpawn := readBeforeSpawn }
  return results

private def runWithFreshHooks {α : Type} (plan : SpawnPlan)
    (program : HookInterface → LeanIn.Task.Async (Except IO.Error α)) :
    IO (Except IO.Error α) := do
  let executor ← LeanIn.Sched.Executor.new LeanIn.Task.Item 256 1
  let push := LeanIn.Runtime.sharedPush executor
  let hooks ← makeHooks push plan
  LeanIn.Runtime.run executor (program hooks)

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
      let sequence ←
        try
          runWithFreshHooks (.omp options) hookSequence
        catch e =>
          pure (.error e)
      let mainAssertions : List Assertion :=
        match sequence with
        | .error err =>
            [ checkBool "hook sequence completed" false s!"outer IO error: {err}" ]
        | .ok r =>
            [ checkUnitOk "spawn succeeds" r.spawn,
              checkReadEq "readChunk none returns immediate raw ready line bytes"
                r.readReady (.ok (.chunk (withNewline readyBytes))),
              checkUnitOk "write trigger succeeds" r.writeTrigger,
              checkReadEq "armed readChunk returns raw negotiate response line bytes"
                r.readNegotiate (.ok (.chunk (withNewline negotiateBytes))),
              checkReadEq "post-close drain read returns raw prompt result line bytes"
                r.readDrainResult (.ok (.chunk (withNewline promptBytes))),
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
      let refusal ← runWithFreshHooks (.omp options) refusalSequence
      let refusalAssertions : List Assertion :=
        match refusal with
        | .error _ =>
            [ checkBool "refusal sequence completed" false "outer IO error" ]
        | .ok r =>
            [ checkUnitError "write before spawn refused" "child is not spawned"
                r.writeBeforeSpawn,
              match r.readBeforeSpawn with
              | .error _ =>
                  checkBool "readChunk before spawn refused" true "got error"
              | .ok read =>
                  checkBool "readChunk before spawn refused" false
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

private async def teardownCycle (hooks : HookInterface) : TeardownCycleResults := do
  let spawn : Except String Unit :=
    await (awaitSpawnOrWrite.run hooks hooks.spawn)
  let readReady : Except String SessionRead :=
    await (awaitReadChunk.run hooks (hooks.readChunk none))
  let writeTrigger : Except String Unit :=
    await (awaitSpawnOrWrite.run hooks (hooks.write (utf8 "trigger\n")))
  let readNegotiate : Except String SessionRead :=
    await (awaitReadChunk.run hooks (hooks.readChunk (some 5000)))
  let _closed : Unit := await (awaitCloseStdin.run hooks)
  let readDrainResult : Except String SessionRead :=
    await (awaitReadChunk.run hooks (hooks.readChunk (some 5000)))
  let readDrainEof : Except String SessionRead :=
    await (awaitReadChunk.run hooks (hooks.readChunk (some 5000)))
  let terminate : Except IO.Error Unit :=
    await (LeanIn.Async.awaitOp hooks.push hooks.terminate)
  let results : TeardownCycleResults :=
    { spawn := spawn
      readReady := readReady
      writeTrigger := writeTrigger
      readNegotiate := readNegotiate
      readDrainResult := readDrainResult
      readDrainEof := readDrainEof
      terminate := terminate }
  return results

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
            runWithFreshHooks (.omp options) teardownCycle
          catch e =>
            pure (.error e)
        let assertions : List Assertion :=
          match cycleResult with
          | .error err =>
              [ checkBool s!"cycle {cycle}: completed without IO exception" false
                  s!"outer IO error: {err}" ]
          | .ok r =>
              [ checkUnitOk s!"cycle {cycle}: spawn succeeds" r.spawn,
                checkReadChunkFrameEq
                  s!"cycle {cycle}: readChunk none returns raw ready frame chunk"
                  r.readReady readyFrame,
                checkUnitOk s!"cycle {cycle}: write trigger succeeds" r.writeTrigger,
                checkReadChunkFrameEq
                  s!"cycle {cycle}: armed readChunk returns raw negotiate response chunk"
                  r.readNegotiate negotiateFrame,
                checkReadChunkFrameEq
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
      pure (.ok (← runSession (sessionConfig 10000 (.omp options))))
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
      pure (.ok (← runSession (sessionConfig 10000 (.omp options))))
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
              let capValueOk := containsSubstr detail s!"{defaultMaxFrameBytes}"
              checkBool "runSession returns typed readFailed with cap marker and cap value"
                (markerOk && capValueOk)
                s!"detail={reprStr detail} markerOk={markerOk} capValueOk={capValueOk}"
          | other =>
              checkBool "runSession returns typed readFailed with cap marker" false
                s!"got {resultStr other}",
          checkBool "result is not shutdownDeadlineExpired"
            (match result with
             | .error .shutdownDeadlineExpired => false
             | _ => true)
            s!"got {resultStr result}" ]
  report "TX12" assertions

private async def tailSessionMachine (ops : HookInterface) (budget : Nat) :
    SessionDriverState raises SessionError := do
  let state : SessionDriverState := await (Session.handshake.run ops)
  let torn : SessionDriverState := await (Session.teardown.run ops budget state)
  return torn

private async def tailProgram (hooks : HookInterface) (budget : Nat) :
    Except SessionError SessionDriverState := do
  let outcome : Except SessionError SessionDriverState :=
    await (LeanIn.Async.awaitOp hooks.push (tailSessionMachine hooks budget))
  return outcome

private def runTX13 (fakeChild : String) : IO Nat := do
  let lines ← readFixtureLines "fake_tail.jsonl"
  match lines with
  | _ :: negotiateLine :: promptLine :: [] =>
      let negotiateFrame ← decodeFixtureFrame "fake_tail negotiate response" negotiateLine
      let promptFrame ← decodeFixtureFrame "fake_tail prompt result" promptLine
      let options : SpawnOptions :=
        { program := fakeChild,
          extraArgs := [fixturePath "fake_tail.jsonl", "--tail-no-newline"] }
      let outcome ←
        try
          runWithFreshHooks (.omp options) (fun hooks => tailProgram hooks 5000)
        catch e =>
          pure (.error e)
      let assertions : List Assertion :=
        match outcome with
        | .error err =>
            [ checkBool "tail session completed" false s!"outer IO error: {err}" ]
        | .ok (.error err) =>
            [ checkBool "tail session returns ok state" false
                s!"got error({reprStr err})" ]
        | .ok (.ok finalState) =>
            [ checkEq
                "tail EOF remainder decodes as the final frame and settles through the driver"
                finalState.events
                [.completed "1" "negotiate_protocol" negotiateFrame,
                 .uncorrelatedFrame promptFrame, .settled]
                eventsStr,
              checkBool "tail EOF remainder bares the fixture's third frame bytes"
                ((match finalState.events with
                  | [_, .uncorrelatedFrame frame, _] => frame == promptFrame
                  | _ => false))
                (eventsStr finalState.events),
              checkBool "tail EOF remainder clears the driver framing buffer"
                (finalState.framing.buffered == 0 && finalState.framing.chunks.isEmpty &&
                  finalState.framing.ready.isEmpty)
                s!"buffered={finalState.framing.buffered} chunks={finalState.framing.chunks.length} ready={finalState.framing.ready.length}",
              checkEq "tail session accumulates no parse errors" finalState.parseErrors
                ([] : List WireError) (fun errs => reprStr errs),
              checkBool "tail session tears down cleanly"
                (finalState.tornDown && !finalState.stretchOpen && finalState.engine.settled)
                s!"tornDown={finalState.tornDown} stretchOpen={finalState.stretchOpen} settled={finalState.engine.settled}" ]
      report "TX13" assertions
  | _ =>
      report "TX13"
        [ checkBool "fixture has three frame lines" false
            s!"line count {lines.length}" ]

/-- Split NUL-separated bytes (the `/proc/self/cmdline` and `/proc/self/environ` form) into
strings, dropping the single trailing empty segment produced by the final NUL. -/
private def nulSeparated (bytes : ByteArray) : Option (List String) :=
  match String.fromUTF8? bytes with
  | none => none
  | some text =>
      let parts := text.splitOn "\u0000"
      let parts :=
        match parts.reverse with
        | "" :: rest => rest.reverse
        | _ => parts
      some parts

/-- Read the wrapper's recorded argv and environment files: `<base>.argv` holds the
NUL-separated received argv, and `<base>.env` holds the NUL-separated received environment. -/
private def readWrapperRecord (recordBase : String) :
    IO (Except String (List String × List (String × String))) := do
  try
    let argvBytes ← IO.FS.readBinFile s!"{recordBase}.argv"
    let envBytes ← IO.FS.readBinFile s!"{recordBase}.env"
    match nulSeparated argvBytes with
    | none => pure (.error "wrapper argv record is not valid UTF-8")
    | some argv =>
        match parseEnviron envBytes with
        | .ok env => pure (.ok (argv, env))
        | .error err => pure (.error s!"wrapper env record malformed: {reprStr err}")
  catch e =>
    pure (.error s!"wrapper record unreadable: {toString e}")

/-- Read the check process's own inherited environment through `parseEnviron`. -/
private def parentEnvEntries : IO (Except String (List (String × String))) := do
  let bytes ← IO.FS.readBinFile "/proc/self/environ"
  pure
    (match parseEnviron bytes with
     | .ok entries => .ok entries
     | .error err => .error (reprStr err))

/-- The first value for `key` in an environment entry list. -/
private def envLookup (key : String) (entries : List (String × String)) : Option String :=
  match entries.find? (fun pair => pair.1 == key) with
  | some pair => some pair.2
  | none => none

/-- Whether two environment entry lists carry exactly the same keys and values, one entry per
key, independent of entry order. The runtime that marshals the environment to the child owns
the child's entry order; the library's merge order is pinned separately by TX1 and TX4. -/
private def envSameEntries (actual expected : List (String × String)) : Bool :=
  actual.length == expected.length &&
    actual.all (fun pair => envLookup pair.1 expected == some pair.2) &&
    expected.all (fun pair => envLookup pair.1 actual == some pair.2)

private def runTX14 (fakeChild fakeWrapper : String) : IO Nat := do
  IO.FS.withTempDir fun dir => do
    let recordBase := s!"{dir.toString}/tx14"
    let plannedArgv : List String :=
      [ fakeWrapper, fakeChild, "--mode", "rpc", fixturePath "fake_lifecycle.jsonl",
        "@wrapped-token", "--goal", "--resume" ]
    let delta : List (String × String) :=
      [ ("PATH", "/nonexistent/omp-rpc-tx14-path-first"),
        ("OMP_RPC_TXCHECK_NEW", "first"),
        ("PATH", "/nonexistent/omp-rpc-tx14-path-final"),
        ("OMP_RPC_TXCHECK_NEW", "second"),
        ("OMP_RPC_TXCHECK_RECORD", recordBase) ]
    let lines ← readFixtureLines "fake_lifecycle.jsonl"
    match lines with
    | _ :: negotiateLine :: _ :: [] =>
        let negotiateFrame ←
          decodeFixtureFrame "fake_lifecycle negotiate response" negotiateLine
        let expected : List SessionEvent :=
          [ .completed "1" "negotiate_protocol" negotiateFrame,
            .promptCompleted "2" (.result true .completed none),
            .settled ]
        let parent ← parentEnvEntries
        let outcome : Except String (Except SessionError SessionDriverState) ←
          try
            pure (.ok (← runSession (sessionConfig 10000 (.custom plannedArgv delta))))
          catch e =>
            pure (.error (toString e))
        let record ← readWrapperRecord recordBase
        let lifecycleAssertions : List Assertion :=
          match outcome with
          | .error err =>
              [ checkBool "runSession returns a typed result over the wrapper" false
                  s!"outer IO exception: {err}" ]
          | .ok result =>
              match result with
              | .error err =>
                  [ checkBool "runSession completes the lifecycle over the wrapper" false
                      s!"got error({reprStr err})" ]
              | .ok finalState =>
                  [ checkEq "events bind decoded negotiate response and completion"
                      finalState.events expected eventsStr,
                    checkEq "parseErrors empty" finalState.parseErrors
                      ([] : List WireError) (fun errs => reprStr errs),
                    checkBool "engine settled" finalState.engine.settled
                      s!"settled={finalState.engine.settled}" ]
        let pathPrecondition : Assertion :=
          match parent with
          | .ok parentEntries =>
              checkBool "parent environment contains PATH (in-place replace precondition)"
                (parentEntries.any (fun pair => pair.1 == "PATH"))
                "PATH absent from parent environment"
          | .error detail =>
              checkBool "parent environment contains PATH (in-place replace precondition)"
                false detail
        let argvAssertion : Assertion :=
          match record with
          | .ok (argv, _) =>
              checkEq
                "wrapper received exactly the planned argv, program position included"
                argv plannedArgv (fun xs => reprStr xs)
          | .error detail =>
              checkBool
                "wrapper received exactly the planned argv, program position included"
                false detail
        let envAssertion : Assertion :=
          match record, parent with
          | .ok (_, env), .ok parentEntries =>
              let expectedEnv := merge parentEntries delta
              checkBool
                "wrapper environment holds exactly the merged entries: in-place replace, append new, last wins"
                (envSameEntries env expectedEnv)
                s!"actual={envListStr env} expected={envListStr expectedEnv}"
          | .ok (_, _), .error detail =>
              checkBool
                "wrapper environment holds exactly the merged entries: in-place replace, append new, last wins"
                false s!"parent environment unavailable: {detail}"
          | .error detail, _ =>
              checkBool
                "wrapper environment holds exactly the merged entries: in-place replace, append new, last wins"
                false detail
        let deltaValueAssertions : List Assertion :=
          match record with
          | .ok (_, env) =>
              [ checkEq "PATH delta key observed with its last value"
                  (envLookup "PATH" env) (some "/nonexistent/omp-rpc-tx14-path-final")
                  (fun x => reprStr x),
                checkEq "new delta key observed with its last value"
                  (envLookup "OMP_RPC_TXCHECK_NEW" env) (some "second")
                  (fun x => reprStr x) ]
          | .error detail =>
              [ checkBool "PATH delta key observed with its last value" false detail,
                checkBool "new delta key observed with its last value" false detail ]
        report "TX14"
          (lifecycleAssertions ++ [pathPrecondition, argvAssertion, envAssertion] ++
            deltaValueAssertions)
    | _ =>
        report "TX14"
          [ checkBool "fixture has three frame lines" false
              s!"line count {lines.length}" ]

private def runTX15 (fakeChild fakeWrapper : String) : IO Nat := do
  IO.FS.withTempDir fun dir => do
    let recordBase := s!"{dir.toString}/tx15"
    let plannedArgv : List String :=
      [ fakeWrapper, fakeChild, "--mode", "rpc", fixturePath "fake_drain.jsonl",
        "--drain-eof" ]
    let delta : List (String × String) :=
      [ ("OMP_RPC_TXCHECK_MARK", "first"),
        ("OMP_RPC_TXCHECK_MARK", "final"),
        ("OMP_RPC_TXCHECK_RECORD", recordBase) ]
    let lines ← readFixtureLines "fake_drain.jsonl"
    match lines with
    | readyLine :: negotiateLine :: promptLine :: [] =>
        let readyBytes := utf8 readyLine
        let negotiateBytes := utf8 negotiateLine
        let promptBytes := utf8 promptLine
        let sequence ←
          try
            runWithFreshHooks (.custom plannedArgv delta) hookSequence
          catch e =>
            pure (.error e)
        let record ← readWrapperRecord recordBase
        let sequenceAssertions : List Assertion :=
          match sequence with
          | .error err =>
              [ checkBool "hook sequence completed" false s!"outer IO error: {err}" ]
          | .ok r =>
              [ checkUnitOk "spawn succeeds" r.spawn,
                checkReadEq "readChunk none returns immediate raw ready line bytes"
                  r.readReady (.ok (.chunk (withNewline readyBytes))),
                checkUnitOk "write trigger succeeds" r.writeTrigger,
                checkReadEq "armed readChunk returns raw negotiate response line bytes"
                  r.readNegotiate (.ok (.chunk (withNewline negotiateBytes))),
                checkReadEq "post-close drain read returns raw prompt result line bytes"
                  r.readDrainResult (.ok (.chunk (withNewline promptBytes))),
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
        let argvAssertion : Assertion :=
          match record with
          | .ok (argv, _) =>
              checkEq "wrapper received exactly the planned argv through makeHooks"
                argv plannedArgv (fun xs => reprStr xs)
          | .error detail =>
              checkBool "wrapper received exactly the planned argv through makeHooks"
                false detail
        let envAssertions : List Assertion :=
          match record with
          | .ok (_, env) =>
              [ checkEq "new delta key merged with its last value through makeHooks"
                  (envLookup "OMP_RPC_TXCHECK_MARK" env) (some "final")
                  (fun x => reprStr x),
                checkEq "record delta key present with its planned value"
                  (envLookup "OMP_RPC_TXCHECK_RECORD" env) (some recordBase)
                  (fun x => reprStr x) ]
          | .error detail =>
              [ checkBool "new delta key merged with its last value through makeHooks"
                  false detail,
                checkBool "record delta key present with its planned value" false detail ]
        report "TX15" (sequenceAssertions ++ [argvAssertion] ++ envAssertions)
    | _ =>
        report "TX15"
          [ checkBool "fixture has three frame lines" false
              s!"line count {lines.length}" ]

private def runTX16 : IO Nat := do
  let missing := "/nonexistent/omp-rpc-txcheck-wrapper"
  let plan : SpawnPlan :=
    .custom [missing, "ignored-argument"] [("OMP_RPC_TXCHECK_NEW", "1")]
  let outcome : Except String (Except SessionError SessionDriverState) ←
    try
      pure (.ok (← runSession (sessionConfig 10000 plan)))
    catch e =>
      pure (.error (toString e))
  let assertions : List Assertion :=
    match outcome with
    | .error err =>
        [ checkBool "runSession returns typed spawnFailed rather than throwing" false
            s!"outer IO exception: {err}" ]
    | .ok result =>
        match result with
        | .error (.spawnFailed detail) =>
            [ checkBool "spawnFailed detail is nonempty" (detail != "")
                s!"detail={reprStr detail}",
              checkBool "spawnFailed detail names the missing program and spawn route"
                (containsSubstr detail "child spawn failed" &&
                  containsSubstr detail missing)
                s!"detail={reprStr detail}" ]
        | other =>
            [ checkBool "runSession returns typed spawnFailed" false
                s!"got {resultStr other}" ]
  report "TX16" assertions

private def submissionsStr (entries : List (String × SubmissionRecord)) : String :=
  entries.foldl (fun acc (id, record) =>
    let status :=
      match record.status with
      | .awaiting => "awaiting"
      | .finished => "finished"
    acc ++ s!"({id},{record.command},{status}) ") "(empty)"

private def promptTableStr (entries : List (String × PromptProgress)) : String :=
  entries.foldl (fun acc (id, progress) =>
    let label :=
      match progress with
      | .awaitingResult => "awaitingResult"
      | .completed => "completed"
    acc ++ s!"({id},{label}) ") "(empty)"

/-- The attach machine over the plan-built hooks. -/
async def attachSession (ops : HookInterface) (sessionId : String)
    (state : SessionDriverState) : SessionDriverState raises SessionError := do
  let attached : SessionDriverState := await (Session.attach.run ops sessionId state)
  return attached

/-- Drive `Session.attach` over the plan-built hooks and terminate the child on the way
out, capturing both the typed attach result and the terminate outcome. -/
private async def attachProgram (hooks : HookInterface) (sessionId : String)
    (state : SessionDriverState) :
    (Except SessionError SessionDriverState × Except IO.Error Unit) := do
  let attached : Except SessionError SessionDriverState :=
    await (LeanIn.Async.awaitOp hooks.push (attachSession hooks sessionId state))
  let terminated : Except IO.Error Unit :=
    await (LeanIn.Async.awaitOp hooks.push hooks.terminate)
  return (attached, terminated)

/-- Build a rehydrated driver state holding one in-flight steer under id "1" by submitting
through the public core and round-tripping it through `Session.snapshot`/`Session.restore`. -/
private def rehydratedSteerState : Except String SessionDriverState :=
  let steerParams : SteerParams := { message := "go", images := none }
  match Session.submit SessionDriverState.new (.steer steerParams) with
  | .error err => .error s!"steer submit refused: {reprStr err}"
  | .ok (_, state) => Session.restore (Session.snapshot state)

private def runTX17 (fakeChild fakeWrapper : String) : IO Nat := do
  IO.FS.withTempDir fun dir => do
    let recordBase := s!"{dir.toString}/tx17"
    let requestedSessionId : String := "sess-attach-1"
    let plannedArgv : List String :=
      [ fakeWrapper, fakeChild, "--mode", "rpc", fixturePath "fake_attach.jsonl" ]
    let delta : List (String × String) :=
      [ ("OMP_RPC_TXCHECK_RECORD", recordBase),
        ("OMP_RPC_TXCHECK_TX17", "first"),
        ("OMP_RPC_TXCHECK_TX17", "final") ]
    let plan : SpawnPlan := .custom plannedArgv delta
    let lines ← readFixtureLines "fake_attach.jsonl"
    match lines with
    | [readyLine, negotiateLine, openLine] =>
        match rehydratedSteerState with
        | .error err =>
            report "TX17" [checkBool "rehydrated steer state builds" false err]
        | .ok rehydrated =>
            let _readyFrame ← decodeFixtureFrame "fake_attach ready frame" readyLine
            let negotiateFrame ←
              decodeFixtureFrame "fake_attach negotiate response" negotiateLine
            let openFrame ←
              decodeFixtureFrame "fake_attach open_session response" openLine
            let rehydrationAssertions : List Assertion :=
              [ checkEq "rehydrated state keeps the in-flight steer pending under id 1"
                  rehydrated.engine.pendingCommands [("1", "steer")]
                  (fun entries => reprStr entries),
                checkEq "rehydrated state advances nextId to 2"
                  rehydrated.engine.nextId 2 toString,
                checkBool "rehydrated state starts unnegotiated with the steer awaiting"
                  (!rehydrated.engine.negotiated &&
                    rehydrated.submissions ==
                      [("1", { command := "steer", status := .awaiting })])
                  s!"negotiated={rehydrated.engine.negotiated} submissions={submissionsStr rehydrated.submissions}" ]
            let outcome : Except String
                (Except IO.Error
                  (Except SessionError SessionDriverState × Except IO.Error Unit)) ←
              try
                pure (.ok (← runWithFreshHooks plan
                  (fun hooks => attachProgram hooks requestedSessionId rehydrated)))
              catch e =>
                pure (.error (toString e))
            let record ← readWrapperRecord recordBase
            let argvAssertion : Assertion :=
              match record with
              | .ok (argv, _) =>
                  checkEq "wrapper received exactly the planned argv through makeHooks"
                    argv plannedArgv (fun xs => reprStr xs)
              | .error detail =>
                  checkBool "wrapper received exactly the planned argv through makeHooks"
                    false detail
            let envAssertions : List Assertion :=
              match record with
              | .ok (_, env) =>
                  [ checkEq "record delta key present with its planned value"
                      (envLookup "OMP_RPC_TXCHECK_RECORD" env) (some recordBase)
                      (fun x => reprStr x),
                    checkEq "delta key merged with its last value through makeHooks"
                      (envLookup "OMP_RPC_TXCHECK_TX17" env) (some "final")
                      (fun x => reprStr x) ]
              | .error detail =>
                  [ checkBool "record delta key present with its planned value" false detail,
                    checkBool "delta key merged with its last value through makeHooks" false detail ]
            let lifecycleAssertions : List Assertion :=
              match outcome with
              | .error err =>
                  [ checkBool "attach composition completed without an outer IO exception" false
                      s!"outer IO exception: {err}" ]
              | .ok (.error ioErr) =>
                  [ checkBool "attach composition completed without an outer IO error" false
                      s!"outer IO error: {ioErr}" ]
              | .ok (.ok (attachedResult, terminateResult)) =>
                  [ checkIoUnitOk "terminate completes without error after attach" terminateResult ] ++
                  match attachedResult with
                  | .error err =>
                      [ checkBool "Session.attach binds over the .custom plan hooks" false
                          s!"got error({reprStr err})" ]
                  | .ok attached =>
                      let expectedEvents : List SessionEvent :=
                        [ .completed "2" "negotiate_protocol" negotiateFrame,
                          .completed "3" "open_session" openFrame ]
                      let openSessionId? : Option String :=
                        match attached.events.filter (fun event =>
                            match event with
                            | .completed id _ _ => id == "3"
                            | _ => false) with
                        | [event] => (Session.completedOpenSession? event).map
                            (fun result => result.sessionId)
                        | _ => none
                      [ checkEq "attach events bind the renegotiate and open_session completions"
                          attached.events expectedEvents eventsStr,
                        checkEq "bind completion decodes the requested session id"
                          openSessionId? (some requestedSessionId) (fun o => reprStr o),
                        checkEq "attach preserves the steer registry and finishes the bind"
                          attached.submissions
                          [("1", { command := "steer", status := .awaiting }),
                           ("3", { command := "open_session", status := .finished })]
                          submissionsStr,
                        checkEq "attach preserves pendingCommands with only steer left"
                          attached.engine.pendingCommands [("1", "steer")]
                          (fun entries => reprStr entries),
                        checkEq "attach leaves no pending prompts"
                          attached.engine.pendingPrompts
                          ([] : List (String × PromptProgress)) promptTableStr,
                        checkBool "attach renegotiates the engine and leaves the stretch closed"
                          (attached.engine.negotiated && !attached.stretchOpen)
                          s!"negotiated={attached.engine.negotiated} stretchOpen={attached.stretchOpen}",
                        checkEq "attach advances nextId to 4"
                          attached.engine.nextId 4 toString,
                        checkEq "attach records no parse errors"
                          attached.parseErrors ([] : List WireError) (fun errs => reprStr errs),
                        checkBool "attach returns an untorn-down state" (!attached.tornDown)
                          s!"tornDown={attached.tornDown}" ]
            report "TX17"
              (rehydrationAssertions ++ lifecycleAssertions ++ [argvAssertion] ++ envAssertions)
    | _ =>
        report "TX17"
          [ checkBool "fake_attach fixture has three frame lines" false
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

private async def recordWrite (hooks : HookInterface)
    (writes : IO.Ref (List ByteArray)) (bytes : ByteArray) :
    Except String Unit := do
  let _recorded : Unit :=
    await (LeanIn.Async.awaitOp hooks.push
      (LeanIn.Task.Async.ofIO (writes.modify (fun existing => existing ++ [bytes]))))
  let written : Except String Unit :=
    await (awaitSpawnOrWrite.run hooks (hooks.write bytes))
  return written

/-- Split one live raw-line buffer at its first `\n`, stripping at most one preceding
`\r`; returns the line bytes and the unconsumed suffix. -/
private partial def takeLiveLineFrom (buffer : ByteArray) (i : Nat) :
    Option (ByteArray × ByteArray) :=
  if i >= buffer.size then
    none
  else if buffer.get! i == 0x0A then
    let raw := buffer.extract 0 i
    let line :=
      if raw.size > 0 && raw.get! (raw.size - 1) == 0x0D then
        raw.extract 0 (raw.size - 1)
      else
        raw
    some (line, buffer.extract (i + 1) buffer.size)
  else
    takeLiveLineFrom buffer (i + 1)

private def takeLiveLine (buffer : ByteArray) : Option (ByteArray × ByteArray) :=
  takeLiveLineFrom buffer 0

private inductive LiveLine where
  | line (bytes : ByteArray)
  | eof
  | timedOut

/-- Read one framed line for the live direct-hook sequence from raw chunk reads,
accumulating chunks in the caller's buffer until a newline or end of stream. -/
private async def nextLiveLine (hooks : HookInterface)
    (lines : IO.Ref ByteArray) (budget : Option Nat) :
    Except String LiveLine := do
  let buffer : ByteArray :=
    await (LeanIn.Async.awaitOp hooks.push
      (LeanIn.Task.Async.ofIO lines.get))
  match takeLiveLine buffer with
  | some pair =>
      let line := pair.1
      let suffix := pair.2
      let _stored : Unit :=
        await (LeanIn.Async.awaitOp hooks.push
          (LeanIn.Task.Async.ofIO (lines.set suffix)))
      return .ok (.line line)
  | none =>
      let readResult : Except String SessionRead :=
        await (awaitReadChunk.run hooks (hooks.readChunk budget))
      match readResult with
      | .error detail => return .error detail
      | .ok .timedOut => return .ok .timedOut
      | .ok .eof =>
          if buffer.isEmpty then
            return .ok .eof
          else
            let _cleared : Unit :=
              await (LeanIn.Async.awaitOp hooks.push
                (LeanIn.Task.Async.ofIO (lines.set ByteArray.empty)))
            return .ok (.line buffer)
      | .ok (.chunk bytes) =>
          let _stored : Unit :=
            await (LeanIn.Async.awaitOp hooks.push
              (LeanIn.Task.Async.ofIO (lines.set (buffer ++ bytes))))
          recurse

private async def readLiveUntil
    (hooks : HookInterface) (lines : IO.Ref ByteArray)
    (budget : Option Nat) (accept : Frame → Bool)
    (fuel : Nat) (skipped : Nat) (labels : List String) :
    Except String (Frame × Nat × List String) := do
  if fuel == 0 then
    return .error s!"no matching frame after {skipped} skipped line(s)"
  else
    let readResult : Except String LiveLine :=
      await (nextLiveLine.run hooks lines budget)
    match readResult with
    | .error detail => return .error s!"readChunk failed: {detail}"
    | .ok .eof =>
        return .error s!"eof before matching frame after {skipped} skipped line(s)"
    | .ok .timedOut =>
        return .error s!"timedOut before matching frame after {skipped} skipped line(s)"
    | .ok (.line bytes) =>
        match decodeFrame defaultMaxFrameBytes bytes with
        | .error err =>
            return .error
              s!"decode failed after {skipped} skipped line(s): {reprStr err}"
        | .ok frame =>
            if accept frame then
              return .ok (frame, skipped, labels)
            else
              let fuel := fuel - 1
              let skipped := skipped + 1
              let labels := labels ++ [frameKind frame]
              recurse

private async def drainLiveToEof
    (hooks : HookInterface) (lines : IO.Ref ByteArray)
    (budget : Nat) (fuel : Nat) (skipped : Nat) (labels : List String) :
    Except String (Nat × List String) := do
  if fuel == 0 then
    return .error s!"drain did not reach eof after {skipped} line(s)"
  else
    let readResult : Except String LiveLine :=
      await (nextLiveLine.run hooks lines (some budget))
    match readResult with
    | .error detail =>
        return .error s!"drain readChunk failed after {skipped} line(s): {detail}"
    | .ok .eof => return .ok (skipped, labels)
    | .ok .timedOut =>
        return .error
          s!"drain timedOut after {skipped} line(s) with budget {budget} ms"
    | .ok (.line bytes) =>
        match decodeFrame defaultMaxFrameBytes bytes with
        | .error err =>
            return .error
              s!"drain decode failed after {skipped} line(s): {reprStr err}"
        | .ok frame =>
            let fuel := fuel - 1
            let skipped := skipped + 1
            let labels := labels ++ [frameKind frame]
            recurse

/-- The ready-frame stage of the live handshake: a spawn error becomes a typed
`spawn failed` detail, otherwise the ready frame is read. -/
private async def liveReadyStage (hooks : HookInterface)
    (lines : IO.Ref ByteArray) (spawn : Except String Unit) :
    Except String (Frame × Nat × List String) := do
  match spawn with
  | .error detail => return .error s!"spawn failed: {detail}"
  | .ok () =>
      let ready : Except String (Frame × Nat × List String) :=
        await (readLiveUntil.run hooks lines none isReadyFrame 16 0 [])
      return ready

/-- One write stage of the live handshake: a failed prior read yields the stage's
unreached placeholder, otherwise the write is recorded in the write log and sent. -/
private async def liveWriteStage (hooks : HookInterface)
    (writes : IO.Ref (List ByteArray))
    (previous : Except String (Frame × Nat × List String))
    (payload : ByteArray) (notReached : String) :
    Except String Unit := do
  match previous with
  | .error _ => return .error notReached
  | .ok _ =>
      let written : Except String Unit :=
        await (recordWrite.run hooks writes payload)
      return written

/-- One read stage of the live handshake: a failed write becomes its failure prefix plus
the write detail, otherwise the next matching frame is read through the live loop. -/
private async def liveReadStage (hooks : HookInterface)
    (lines : IO.Ref ByteArray)
    (previous : Except String Unit) (failedPrefix : String)
    (accept : Frame → Bool) :
    Except String (Frame × Nat × List String) := do
  match previous with
  | .error detail => return .error s!"{failedPrefix}{detail}"
  | .ok () =>
      let response : Except String (Frame × Nat × List String) :=
        await (readLiveUntil.run hooks lines none accept 16 0 [])
      return response

/-- The drain stage of the live handshake: a failed parse-failure read leaves the drain
unreached, otherwise the armed drain loop runs to eof. -/
private async def liveDrainStage (hooks : HookInterface)
    (lines : IO.Ref ByteArray)
    (previous : Except String (Frame × Nat × List String)) :
    Except String (Nat × List String) := do
  match previous with
  | .error _ => return .error "drain not reached"
  | .ok _ =>
      let drained : Except String (Nat × List String) :=
        await (drainLiveToEof.run hooks lines 10000 16 0 [])
      return drained

private async def liveSequence (hooks : HookInterface) : LiveResults := do
  let writesRef : IO.Ref (List ByteArray) :=
    await (LeanIn.Async.awaitOp hooks.push
      (LeanIn.Task.Async.ofIO (IO.mkRef ([] : List ByteArray))))
  let linesRef : IO.Ref ByteArray :=
    await (LeanIn.Async.awaitOp hooks.push
      (LeanIn.Task.Async.ofIO (IO.mkRef ByteArray.empty)))
  let spawn : Except String Unit :=
    await (awaitSpawnOrWrite.run hooks hooks.spawn)
  let ready : Except String (Frame × Nat × List String) :=
    await (liveReadyStage.run hooks linesRef spawn)
  let negotiatePayload : ByteArray :=
    utf8 (encodeFrame liveNegotiateFrame ++ "\n")
  let writeNegotiate : Except String Unit :=
    await (liveWriteStage.run hooks writesRef ready negotiatePayload
      "write negotiate_protocol not reached")
  let negotiateResponse : Except String (Frame × Nat × List String) :=
    await (liveReadStage.run hooks linesRef writeNegotiate
      "write negotiate_protocol failed: " isNegotiateResponse)
  let getStatePayload : ByteArray :=
    utf8 (encodeFrame liveGetStateFrame ++ "\n")
  let writeGetState : Except String Unit :=
    await (liveWriteStage.run hooks writesRef negotiateResponse getStatePayload
      "write get_state not reached")
  let getStateResponse : Except String (Frame × Nat × List String) :=
    await (liveReadStage.run hooks linesRef writeGetState
      "write get_state failed: " isGetStateResponse)
  let garbagePayload : ByteArray := utf8 (liveGarbageLine ++ "\n")
  let writeGarbage : Except String Unit :=
    await (liveWriteStage.run hooks writesRef getStateResponse garbagePayload
      "write parse-recovery garbage line not reached")
  let parseFailure : Except String (Frame × Nat × List String) :=
    await (liveReadStage.run hooks linesRef writeGarbage
      "write garbage line failed: " isParseFailure)
  let _closed : Unit := await (awaitCloseStdin.run hooks)
  let drain : Except String (Nat × List String) :=
    await (liveDrainStage.run hooks linesRef parseFailure)
  let _terminated : Unit := await (awaitTerminate.run hooks)
  let writes : List ByteArray :=
    await (LeanIn.Async.awaitOp hooks.push
      (LeanIn.Task.Async.ofIO writesRef.get))
  let results : LiveResults :=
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
  return results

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
  let sequence ← runWithFreshHooks (.omp options) liveSequence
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

private def invokeHook {α : Type}
    (push : LeanIn.Task.Item → BaseIO Unit)
    (entry : LeanIn.Task.Async (Except IO.Error α)) :
    IO (Except IO.Error α) := do
  let result ← IO.mkRef (none : Option (Except IO.Error α))
  LeanIn.Async.Machine.awaitOp push entry
    (fun value => result.set (some value))
    (fun error => result.set (some (.error error)))
  match ← result.get with
  | some outcome => pure outcome
  | none =>
      pure (.error
        (IO.userError "hook entry returned without completing synchronously"))

private def checkHookTyped [BEq ε] [BEq α] (label : String)
    (actual : Except IO.Error (Except ε α)) (expected : Except ε α)
    (render : Except ε α → String) : Assertion :=
  match actual with
  | .ok value =>
      let equal :=
        match value, expected with
        | .ok a, .ok b => a == b
        | .error a, .error b => a == b
        | _, _ => false
      { label := label
        ok := equal
        detail := s!"actual={render value} expected={render expected}" }
  | .error err => checkBool label false s!"outer IO error: {err}"

private def streamEventsStr (events : List StreamEvent) : String :=
  reprStr events

private def byteListStr (bytes : List ByteArray) : String :=
  "[" ++ String.intercalate ", " (bytes.map bytesStr) ++ "]"

private def runSX1 : IO Nat := do
  let drainLines ← readFixtureLines "fake_drain.jsonl"
  let tailLines ← readFixtureLines "fake_tail.jsonl"
  match drainLines, tailLines with
  | _, _ :: _ :: _ :: [] =>
      let drainTranscript := utf8 (String.intercalate "\n" drainLines ++ "\n")
      let drain ← makeStreamHooks drainTranscript
      let spawn ← invokeHook drain.hooks.push drain.hooks.spawn
      let readReady ← invokeHook drain.hooks.push (drain.hooks.readChunk none)
      let writeTrigger ← invokeHook drain.hooks.push (drain.hooks.write (utf8 "trigger\n"))
      let readNegotiate ← invokeHook drain.hooks.push (drain.hooks.readChunk (some 5000))
      let closeStdin ← invokeHook drain.hooks.push drain.hooks.closeStdin
      let readDrainResult ← invokeHook drain.hooks.push (drain.hooks.readChunk (some 5000))
      let readDrainEof ← invokeHook drain.hooks.push (drain.hooks.readChunk (some 5000))
      let writeLate ← invokeHook drain.hooks.push (drain.hooks.write (utf8 "late\n"))
      let terminate ← invokeHook drain.hooks.push drain.hooks.terminate
      let spawnAfterTerminate ← invokeHook drain.hooks.push drain.hooks.spawn
      let drainState ← drain.state.get
      let mainAssertions : List Assertion :=
        [ checkHookTyped "spawn succeeds" spawn (.ok ()) exceptUnitStr,
          checkHookTyped "readChunk none returns the whole raw transcript chunk" readReady
            (.ok (.chunk drainTranscript)) readResultStr,
          checkHookTyped "write trigger succeeds" writeTrigger (.ok ()) exceptUnitStr,
          checkHookTyped "armed readChunk after consumption reaches eof" readNegotiate
            (.ok .eof) readResultStr,
          checkIoUnitOk "closeStdin succeeds" closeStdin,
          checkHookTyped "drain readChunk stays at eof" readDrainResult
            (.ok .eof) readResultStr,
          checkHookTyped "drain readChunk reaches eof idempotently" readDrainEof
            (.ok .eof) readResultStr,
          checkHookTyped "write after close refused as frame sink closed" writeLate
            (.error "frame sink is closed") exceptUnitStr,
          checkIoUnitOk "terminate succeeds" terminate,
          checkHookTyped "spawn after terminate refused as frame source terminated"
            spawnAfterTerminate (.error "frame source is terminated") exceptUnitStr,
          checkEq "recorded lifecycle events bind spawn, closeStdin, terminate"
            drainState.events
            [StreamEvent.spawn, StreamEvent.closeStdin, StreamEvent.terminate]
            streamEventsStr,
          checkEq "writeLog records only accepted writes" drainState.writeLog
            ([utf8 "trigger\n"] : List ByteArray) byteListStr,
          checkBool "state reflects consumed, closed and terminated source"
            (drainState.closed && drainState.terminated && !drainState.spawned &&
              drainState.eofReached && drainState.pending.isEmpty)
            s!"closed={drainState.closed} terminated={drainState.terminated} spawned={drainState.spawned} eofReached={drainState.eofReached} pending={drainState.pending.size}" ]

      let preSpawnTranscript := utf8 "pending\n"
      let preSpawn ← makeStreamHooks preSpawnTranscript
      let preWrite ← invokeHook preSpawn.hooks.push
        (preSpawn.hooks.write (utf8 "early\n"))
      let preRead ← invokeHook preSpawn.hooks.push (preSpawn.hooks.readChunk none)
      let preState ← preSpawn.state.get
      let preSpawnAssertions : List Assertion :=
        [ checkHookTyped "write before spawn refused as frame source not spawned"
            preWrite (.error "frame source is not spawned") exceptUnitStr,
          checkHookTyped "readChunk before spawn refused as frame source not spawned"
            preRead (.error "frame source is not spawned") readResultStr,
          checkEq "refused pre-spawn write is not recorded" preState.writeLog
            ([] : List ByteArray) byteListStr,
          checkEq "refused pre-spawn calls log no lifecycle events" preState.events
            ([] : List StreamEvent) streamEventsStr,
          checkBool "pre-spawn transcript unconsumed and source unspawned"
            (!preState.spawned && preState.pending == preSpawnTranscript)
            s!"spawned={preState.spawned} pendingSize={preState.pending.size} expectedSize={preSpawnTranscript.size}" ]

      let crTranscript := utf8 "first\r\nsecond\rthird\nfourth\r"
      let cr ← makeStreamHooks crTranscript
      let crSpawn ← invokeHook cr.hooks.push cr.hooks.spawn
      let crRaw ← invokeHook cr.hooks.push (cr.hooks.readChunk none)
      let crEof ← invokeHook cr.hooks.push (cr.hooks.readChunk none)
      let crTerminate ← invokeHook cr.hooks.push cr.hooks.terminate
      let crAssertions : List Assertion :=
        [ checkHookTyped "CRLF transcript spawn succeeds" crSpawn (.ok ())
            exceptUnitStr,
          checkHookTyped "readChunk returns raw CR bytes without line framing or stripping"
            crRaw (.ok (.chunk crTranscript)) readResultStr,
          checkHookTyped "readChunk after raw CR transcript reaches eof" crEof
            (.ok .eof) readResultStr,
          checkIoUnitOk "CR transcript terminate succeeds" crTerminate ]

      let oversizeTranscript : ByteArray :=
        ByteArray.mk (Array.replicate 2097152 (97 : UInt8))
      let capPrecondition : Assertion :=
        checkBool
          "cap precondition: oversize transcript exceeds defaultMaxFrameBytes with no newline"
          (defaultMaxFrameBytes < oversizeTranscript.size &&
            oversizeTranscript.size == 2097152)
          s!"defaultMaxFrameBytes={defaultMaxFrameBytes} oversizeBytes={oversizeTranscript.size}"
      let oversize ← makeStreamHooks oversizeTranscript
      let sliceSpawn ← invokeHook oversize.hooks.push oversize.hooks.spawn
      let sliceFirst ← invokeHook oversize.hooks.push (oversize.hooks.readChunk none)
      let sliceSecond ← invokeHook oversize.hooks.push (oversize.hooks.readChunk (some 5000))
      let sliceState ← oversize.state.get
      let sliceAssertions : List Assertion :=
        [ capPrecondition,
          checkHookTyped "oversize transcript spawn succeeds" sliceSpawn (.ok ())
            exceptUnitStr,
          match sliceFirst, sliceSecond with
          | .ok (.ok (.chunk first)), .ok (.ok (.chunk second)) =>
              let consumed := first.size + second.size
              let expectedSuffix := oversizeTranscript.extract consumed oversizeTranscript.size
              checkBool
                "readChunk yields bounded raw slices and retains the transcript suffix"
                (first.size > 0 && first.size <= 4096 &&
                  second.size == first.size &&
                  consumed < oversizeTranscript.size &&
                  sliceState.pending == expectedSuffix &&
                  sliceState.pending.size == oversizeTranscript.size - consumed &&
                  !sliceState.eofReached)
                s!"first={first.size} second={second.size} pending={sliceState.pending.size} eofReached={sliceState.eofReached}"
          | _, _ =>
              checkBool
                "readChunk yields bounded raw slices and retains the transcript suffix"
                false "readChunk did not return two raw chunks" ]

      let tailTranscript := utf8 (String.intercalate "\n" tailLines)
      let tail ← makeStreamHooks tailTranscript
      let tailSpawn ← invokeHook tail.hooks.push tail.hooks.spawn
      let tailRaw ← invokeHook tail.hooks.push (tail.hooks.readChunk none)
      let tailWriteTrigger ← invokeHook tail.hooks.push (tail.hooks.write (utf8 "trigger\n"))
      let tailReadEof ← invokeHook tail.hooks.push (tail.hooks.readChunk (some 5000))
      let tailClose ← invokeHook tail.hooks.push tail.hooks.closeStdin
      let tailTerminate ← invokeHook tail.hooks.push tail.hooks.terminate
      let tailState ← tail.state.get
      let tailAssertions : List Assertion :=
        [ checkHookTyped "tail transcript spawn succeeds" tailSpawn (.ok ())
            exceptUnitStr,
          checkHookTyped "tail transcript readChunk returns raw unterminated transcript bytes"
            tailRaw (.ok (.chunk tailTranscript)) readResultStr,
          checkHookTyped "tail transcript write trigger succeeds" tailWriteTrigger
            (.ok ()) exceptUnitStr,
          checkHookTyped "read after raw tail transcript reaches eof" tailReadEof
            (.ok .eof) readResultStr,
          checkIoUnitOk "tail transcript closeStdin succeeds" tailClose,
          checkIoUnitOk "tail transcript terminate succeeds" tailTerminate,
          checkEq "tail lifecycle records spawn, closeStdin, terminate"
            tailState.events
            [StreamEvent.spawn, StreamEvent.closeStdin, StreamEvent.terminate]
            streamEventsStr ]

      report "SX1"
        (mainAssertions ++ preSpawnAssertions ++ crAssertions ++ sliceAssertions ++
          tailAssertions)
  | _, _ =>
      report "SX1"
        [ checkBool "tail fixture has three frame lines" false
            s!"drain={drainLines.length} tail={tailLines.length}" ]

/-- Run one compiled session machine with synchronous delivery, capturing both the typed
`SessionError` channel and any outer `IO.Error` as values. -/
private def runMachineIO {R : Type}
    (machine : LeanIn.Async.CompletionOf SessionError R → IO Unit) :
    IO (Except IO.Error (Except SessionError R)) := do
  try
    let outcome ← IO.mkRef (none : Option (Except SessionError R))
    machine
      { done := fun value => outcome.set (some (.ok value))
        fail := fun error => outcome.set (some (.error error)) }
    match ← outcome.get with
    | some result => pure (.ok result)
    | none =>
        pure (.error
          (IO.userError "session machine returned without resolving its completion"))
  catch e =>
    pure (.error e)

/-- Test-local pump machine over the public `Session.pump` machine, stopping once the
prompt's settlement stretch closes. -/
private async def streamPumpUntilSettled (ops : HookInterface)
    (state : SessionDriverState) : SessionDriverState raises SessionError := do
  if !state.stretchOpen then
    return state
  else
    let pumped : SessionPump × SessionDriverState :=
      await (Session.pump.run ops state)
    match pumped.1 with
    | .eof => throw (.readFailed "end of stream before settlement")
    | .parseError _ =>
        let state := pumped.2
        recurse
    | .line _ _ =>
        let state := pumped.2
        recurse

/-- Test-local session lifecycle machine over the public Session machines: handshake,
prompt submission, intake until the prompt settles, and teardown. -/
private async def streamLifecycle (ops : HookInterface) (config : SessionRunConfig) :
    SessionDriverState raises SessionError := do
  let state : SessionDriverState := await (Session.handshake.run ops)
  let submitted : SessionDriverState :=
    await (Session.send.run ops state (.prompt config.prompt))
  let settled : SessionDriverState :=
    await (streamPumpUntilSettled.run ops submitted)
  let torn : SessionDriverState :=
    await (Session.teardown.run ops config.shutdownDeadlineMs settled)
  return torn

/-- Drive the session lifecycle machine over a hook record with synchronous delivery. -/
private def runStreamSession (hooks : HookInterface) (config : SessionRunConfig) :
    IO (Except IO.Error (Except SessionError SessionDriverState)) :=
  runMachineIO (fun completion => streamLifecycle.run hooks config completion)

private def runSX2 : IO Nat := do
  let lines ← readFixtureLines "fake_lifecycle.jsonl"
  match lines with
  | _ :: negotiateLine :: _ :: [] =>
      let negotiateFrame ←
        decodeFixtureFrame "fake_lifecycle negotiate response" negotiateLine
      let transcript := utf8 (String.intercalate "\n" lines ++ "\n")
      let stream ← makeStreamHooks transcript
      let outcome ← runStreamSession stream.hooks (sessionConfig 10000)
      let expected : List SessionEvent :=
        [ .completed "1" "negotiate_protocol" negotiateFrame,
          .promptCompleted "2" (.result true .completed none),
          .settled ]
      let assertions : List Assertion :=
        match outcome with
        | .error err =>
            [ checkBool "stream lifecycle machine returned ok finalState" false
                s!"outer IO error: {err}" ]
        | .ok result =>
            match result with
            | .error err =>
                [ checkBool "stream lifecycle machine returned ok finalState" false
                    s!"got error({reprStr err})" ]
            | .ok finalState =>
                [ checkEq "events bind decoded negotiate response and completion"
                    finalState.events expected eventsStr,
                  checkEq "parseErrors empty" finalState.parseErrors
                    ([] : List WireError) (fun errs => reprStr errs),
                  checkBool "engine settled" finalState.engine.settled
                    s!"settled={finalState.engine.settled}" ]
      report "SX2" assertions
  | _ =>
      report "SX2"
        [ checkBool "fixture has three frame lines" false
            s!"line count {lines.length}" ]

private def runSX3 : IO Nat := do
  let lines ← readFixtureLines "fake_lifecycle.jsonl"
  match lines with
  | _ :: _ :: _ :: [] =>
      let negotiateWrite :=
        utf8 (encodeFrame (.negotiate_protocol (some "1") { protocolVersion := 2 }) ++
          "\n")
      let transcript := utf8 (String.intercalate "\n" lines ++ "\n")
      let stream ← makeStreamHooks transcript
      let handshakeOutcome ←
        runMachineIO (fun completion => Session.handshake.run stream.hooks completion)
      match handshakeOutcome with
      | .error err =>
          report "SX3"
            [ checkBool "handshake returns ok state" false
                s!"outer IO error: {err}" ]
      | .ok (.error err) =>
          report "SX3"
            [ checkBool "handshake returns ok state" false
                s!"got error({reprStr err})" ]
      | .ok (.ok handshakeState) =>
          let closeResult ← invokeHook stream.hooks.push stream.hooks.closeStdin
          let stateAfterClose ← stream.state.get
          let sendOutcome ← runMachineIO (fun completion =>
            Session.send.run stream.hooks handshakeState
              (.prompt (promptParams "hello")) completion)
          let stateAfterSend ← stream.state.get
          let assertions : List Assertion :=
            [ checkIoUnitOk "explicit closeStdin closes the write side" closeResult,
              checkEq
                "writeLog holds exactly the handshake negotiate write before the prompt"
                stateAfterClose.writeLog [negotiateWrite] byteListStr,
              match sendOutcome with
              | .error err =>
                  checkBool "send returns typed writeFailed with nonempty detail" false
                    s!"outer IO error: {err}"
              | .ok (.error (.writeFailed detail)) =>
                  checkBool "send returns typed writeFailed with nonempty detail"
                    (detail != "") s!"detail={reprStr detail}"
              | .ok other =>
                  checkBool "send returns typed writeFailed with nonempty detail" false
                    s!"got {resultStr other}",
              checkEq "no prompt write was accepted after close"
                stateAfterSend.writeLog [negotiateWrite] byteListStr,
              checkEq "stream lifecycle records spawn then closeStdin"
                stateAfterSend.events [StreamEvent.spawn, StreamEvent.closeStdin]
                streamEventsStr,
              checkBool "stream write side is closed and source remains spawned"
                (stateAfterSend.closed && stateAfterSend.spawned)
                s!"closed={stateAfterSend.closed} spawned={stateAfterSend.spawned}" ]
          report "SX3" assertions
  | _ =>
      report "SX3"
        [ checkBool "fixture has three frame lines" false
            s!"line count {lines.length}" ]

private def runSX4 : IO Nat := do
  let oversizeTranscript : ByteArray :=
    ByteArray.mk (Array.replicate 2097152 (97 : UInt8))
  let capPrecondition : Assertion :=
    checkBool
      "cap precondition: transcript exceeds defaultMaxFrameBytes with no newline"
      (defaultMaxFrameBytes < oversizeTranscript.size &&
        oversizeTranscript.size == 2097152)
      s!"defaultMaxFrameBytes={defaultMaxFrameBytes} oversizeBytes={oversizeTranscript.size}"
  let stream ← makeStreamHooks oversizeTranscript
  let outcome ← runStreamSession stream.hooks (sessionConfig 10000)
  let streamState ← stream.state.get
  let assertions : List Assertion :=
    match outcome with
    | .error err =>
        [ capPrecondition,
          checkBool "stream lifecycle machine returns typed readFailed with cap marker" false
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
              let capValueOk := containsSubstr detail s!"{defaultMaxFrameBytes}"
              checkBool
                "stream lifecycle machine returns typed readFailed with cap marker and cap value"
                (markerOk && capValueOk)
                s!"detail={reprStr detail} markerOk={markerOk} capValueOk={capValueOk}"
          | other =>
              checkBool "stream lifecycle machine returns typed readFailed with cap marker" false
                s!"got {resultStr other}",
          checkBool "result is not shutdownDeadlineExpired"
            (match result with
             | .error .shutdownDeadlineExpired => false
             | _ => true)
            s!"got {resultStr result}",
          checkBool "cap refusal consumes raw chunks up to the cap with no line delivered"
            (!streamState.eofReached &&
              streamState.pending.size ==
                oversizeTranscript.size - defaultMaxFrameBytes)
            s!"eofReached={streamState.eofReached} pendingSize={streamState.pending.size} expectedSize={oversizeTranscript.size - defaultMaxFrameBytes}" ]
  report "SX4" assertions

private def run (fakeChild : Option String) (fakeWrapper : Option String)
    (ompPath : Option String) (skipLive : Bool := false) : IO UInt32 := do
  match fakeChild, fakeWrapper, ompPath, skipLive with
  | none, _, _, _ =>
      IO.println "FAIL setup: transport_check requires the fake_child binary path as its first argument"
      pure 2
  | some _, none, _, _ =>
      IO.println "FAIL setup: transport_check requires the fake_wrapper binary path as its second argument"
      pure 2
  | some _, some _, none, false =>
      IO.println "FAIL setup: transport_check requires the omp binary path as its third argument"
      pure 2
  | some fakeChild, some fakeWrapper, ompPath, skipLive =>
      let mut failures := 0
      failures := failures + (← runTX1)
      failures := failures + (← runTX2)
      failures := failures + (← runTX4)
      failures := failures + (← runTX5 fakeChild)
      failures := failures + (← runTX6)
      failures := failures + (← runTX7 fakeChild)
      failures := failures + (← runTX8 fakeChild)
      failures := failures + (← runTX10 fakeChild)
      failures := failures + (← runTX11 fakeChild)
      failures := failures + (← runTX12 fakeChild)
      failures := failures + (← runTX13 fakeChild)
      failures := failures + (← runTX14 fakeChild fakeWrapper)
      failures := failures + (← runTX15 fakeChild fakeWrapper)
      failures := failures + (← runTX16)
      failures := failures + (← runTX17 fakeChild fakeWrapper)
      failures := failures + (← runSX1)
      failures := failures + (← runSX2)
      failures := failures + (← runSX3)
      failures := failures + (← runSX4)
      if !skipLive then
        match ompPath with
        | some path => failures := failures + (← runTX9 path)
        | none => pure ()
      if failures == 0 then
        IO.println "transport checks: all passed"
        pure 0
      else
        IO.println s!"transport checks: {failures} failure(s)"
        pure 1

def main (args : List String) : IO UInt32 := do
  match args with
  | fakeChild :: fakeWrapper :: "--skip-live" :: _ =>
      run (some fakeChild) (some fakeWrapper) none true
  | fakeChild :: fakeWrapper :: ompPath :: _ =>
      run (some fakeChild) (some fakeWrapper) (some ompPath)
  | _ => run none none none
