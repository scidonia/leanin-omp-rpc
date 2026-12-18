import OmpRpcTransport.LeanIn

/-! Deterministic split-boundary replay driver for the public byte-stream session boundary.

The executable drives the public `Session.handshake`, `Session.send`, `Session.pump`, and
`Session.teardown` machines over a scripted synchronous chunk `HookInterface` whose
`readChunk` serves one transcript through an external deterministic split schedule. For each
schedule pair (a canonical-stream partition and a cap-refusal partition) the driver builds
the canonical trace block `T(P)` from the observed public results and compares it byte-exact
against the baseline block `B` extracted from `records/p36-line-behaviour.trace` between its
`trace-stdout` and `trace-stderr` lines.

The canonical stream is the immutable fixture `fixtures/canonical_stream.jsonl` (881 bytes);
each canonical schedule is a deterministic fixed partition of it (or, for `crlf-boundaries`,
of its CRLF-transformed form): whole, one-byte, newline-boundaries, crlf-boundaries, fixed-7,
fixed-64, fixed-4096, seeded-1, seeded-7, seeded-19 (LCG widths `1 + (x mod 97)`), and
two-part-every-offset (every cut `k` in `1 .. S.size - 1`). The cap-refusal input `C` is
`defaultMaxFrameBytes + 1` bytes of `'a'` split by cap-whole, cap-boundary
(`defaultMaxFrameBytes - 1` then the remaining 2 bytes), and cap-fixed-4096. The two-part
schedule pairs with cap-whole to keep replay cost bounded; still every combined block is
compared against all of `B`.

Self-controls run before the schedule comparisons: the baseline extraction sentinel checks
`B` is nonempty and starts/contains/ends with the expected canonical trace lines and trailing
newline; the comparator sensitivity control checks equality accepts `B` and rejects a
one-byte mutation; schedule validity checks every partition's chunks are nonempty and their
concatenation equals the schedule input (`one-byte` has `S.size` chunks, two-part has
`S.size - 1` offsets), and the hook's served chunk count is tracked per replay.

The same executable runs the real-pipe split sub-check: public
`OmpRpcTransport.LeanIn.Child.runSession` with a `.custom` plan launching `fake_child --split`
over `fixtures/split_pipe_stream.jsonl`, comparing the returned public `SessionDriverState`
fields to the baseline canonical-stream trace-case fields, plus the `--split` flag-conflict
and affirmative controls.

The driver takes four relative paths in this order: the baseline record, the canonical
fixture, the pipe fixture, and the built `fake_child` executable. It prints one
`split-replay|schedule=<name>|verdict=match|bytes=<n>` line per schedule and a final summary,
exits nonzero on any control failure or mismatch with the first differing byte/line, and
never reaches the network, a model, or a live clock. -/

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

private def bytesEqual (a b : ByteArray) : Bool := a == b

private partial def patternMatchesAt (hay needle : ByteArray) (i j : Nat) : Bool :=
  if j >= needle.size then
    true
  else if i + j >= hay.size then
    false
  else if hay.get! (i + j) == needle.get! j then
    patternMatchesAt hay needle i (j + 1)
  else
    false

private partial def findPatternFrom (hay needle : ByteArray) (i : Nat) : Option Nat :=
  if needle.isEmpty then
    some i
  else if i + needle.size > hay.size then
    none
  else if patternMatchesAt hay needle i 0 then
    some i
  else
    findPatternFrom hay needle (i + 1)

private def findPattern (hay needle : ByteArray) : Option Nat :=
  findPatternFrom hay needle 0

private def bytesContains (hay needle : ByteArray) : Bool :=
  (findPattern hay needle).isSome

private def bytesStartsWith (hay pref : ByteArray) : Bool :=
  hay.size >= pref.size && bytesEqual (hay.extract 0 pref.size) pref

private def bytesEndsWith (hay suffix : ByteArray) : Bool :=
  hay.size >= suffix.size &&
    bytesEqual (hay.extract (hay.size - suffix.size) hay.size) suffix

private def extractBaseline (record : ByteArray) : Option ByteArray := do
  let stdoutMarker := String.toUTF8 "trace-stdout\n"
  let stderrMarker := String.toUTF8 "trace-stderr\n"
  let startIdx ← findPattern record stdoutMarker
  if !(startIdx == 0 || record.get! (startIdx - 1) == 0x0A) then
    none
  else
    let start := startIdx + stdoutMarker.size
    let tail := record.extract start record.size
    let rel ← findPattern tail stderrMarker
    let stop := start + rel
    if stop == 0 || record.get! (stop - 1) != 0x0A then
      none
    else
      some (record.extract start stop)

private def mutateFirstByte (bytes : ByteArray) : ByteArray :=
  match bytes.data.toList with
  | [] => ByteArray.empty
  | first :: rest => ByteArray.mk ((first ^^^ 1) :: rest).toArray

private def baselineExtractionControl (B : ByteArray) : Except String Unit :=
  if B.isEmpty then
    .error "extracted baseline block is empty"
  else if !(bytesStartsWith B (String.toUTF8
      "trace-intake|scenario=canonical-stream|phase=pump|index=1|")) then
    .error "baseline block does not start with the first canonical pump observation"
  else if !(bytesContains B (String.toUTF8
      "trace-case|scenario=canonical-stream|outcome=ok|")) then
    .error "baseline block lacks the canonical-stream ok trace case"
  else if !(bytesContains B (String.toUTF8
      "trace-case|scenario=cap-refusal|outcome=error:readFailed|")) then
    .error "baseline block lacks the cap-refusal readFailed trace case"
  else if !(bytesEndsWith B (String.toUTF8
      "trace-summary|scenario=total|arms=2\n")) then
    .error "baseline block does not end with the total summary line and newline"
  else
    .ok ()

private def comparatorSensitivityControl (B : ByteArray) : Except String Unit :=
  let mutated := mutateFirstByte B
  if !(bytesEqual B B) then
    .error "byte comparator rejected identical baseline blocks"
  else if mutated.size != B.size || bytesEqual B mutated then
    .error "byte comparator accepted a one-byte-mutated baseline copy"
  else
    .ok ()

private def concatChunks (chunks : List ByteArray) : ByteArray :=
  ByteArray.mk ((chunks.toArray.map (fun chunk => chunk.data)).flatten)

private def chunksValid (chunks : List ByteArray) (input : ByteArray) : Bool :=
  !chunks.isEmpty &&
    chunks.all (fun chunk => !chunk.isEmpty) &&
    bytesEqual (concatChunks chunks) input

private partial def fixedChunksFrom (bytes : ByteArray) (width : Nat) (offset : Nat) :
    List ByteArray :=
  if offset >= bytes.size then
    []
  else
    let count := min width (bytes.size - offset)
    bytes.extract offset (offset + count) :: fixedChunksFrom bytes width (offset + count)

private def fixedChunks (bytes : ByteArray) (width : Nat) : List ByteArray :=
  if width == 0 then [] else fixedChunksFrom bytes width 0

private partial def newlineBoundaryChunksRev (bytes : ByteArray) (i start : Nat)
    (acc : List ByteArray) : List ByteArray :=
  if i >= bytes.size then
    if start < bytes.size then
      bytes.extract start bytes.size :: acc
    else
      acc
  else if bytes.get! i == 0x0A then
    let acc := if start < i then bytes.extract start i :: acc else acc
    newlineBoundaryChunksRev bytes (i + 1) (i + 1) (bytes.extract i (i + 1) :: acc)
  else
    newlineBoundaryChunksRev bytes (i + 1) start acc

private def newlineBoundaryChunks (bytes : ByteArray) : List ByteArray :=
  (newlineBoundaryChunksRev bytes 0 0 []).reverse

private partial def transformCrlfFrom (bytes : ByteArray) (i : Nat)
    (acc : Array UInt8) : Array UInt8 :=
  if i >= bytes.size then
    acc
  else
    let b := bytes.get! i
    if b == 0x0A then
      transformCrlfFrom bytes (i + 1) ((acc.push 0x0D).push 0x0A)
    else
      transformCrlfFrom bytes (i + 1) (acc.push b)

private def transformCrlf (bytes : ByteArray) : ByteArray :=
  ByteArray.mk (transformCrlfFrom bytes 0 (#[] : Array UInt8))

private partial def crlfBoundaryChunksRev (bytes : ByteArray) (i start : Nat)
    (acc : List ByteArray) : List ByteArray :=
  if i >= bytes.size then
    if start < bytes.size then
      bytes.extract start bytes.size :: acc
    else
      acc
  else
    let b := bytes.get! i
    if b == 0x0D || b == 0x0A then
      let chunk := bytes.extract start (i + 1)
      let acc := if chunk.isEmpty then acc else chunk :: acc
      crlfBoundaryChunksRev bytes (i + 1) (i + 1) acc
    else
      crlfBoundaryChunksRev bytes (i + 1) start acc

private def crlfBoundaryChunks (bytes : ByteArray) : List ByteArray :=
  (crlfBoundaryChunksRev bytes 0 0 []).reverse

private partial def seededChunksFrom (bytes : ByteArray) (offset x : Nat) :
    List ByteArray :=
  if offset >= bytes.size then
    []
  else
    let x' := (x * 1103515245 + 12345) % 2147483648
    let width := 1 + (x' % 97)
    let count := min width (bytes.size - offset)
    bytes.extract offset (offset + count) :: seededChunksFrom bytes (offset + count) x'

private def seededChunks (bytes : ByteArray) (seed : Nat) : List ByteArray :=
  seededChunksFrom bytes 0 seed

private structure ChunkState where
  pending : List ByteArray := []
  servedChunks : Nat := 0
  spawned : Bool := false
  closed : Bool := false
  terminated : Bool := false
  writeLog : List ByteArray := []
  events : List StreamEvent := []
  deriving Inhabited

private structure ChunkHooks where
  hooks : HookInterface
  state : IO.Ref ChunkState

private def makeChunkHooks (chunks : List ByteArray) : IO ChunkHooks := do
  let state ← IO.mkRef ({ pending := chunks } : ChunkState)
  let hooks : HookInterface :=
    { push := fun _ => pure ()
    , spawn := LeanIn.Task.EAsync.ofAsync (LeanIn.Task.Async.ofIO do
        let st ← state.get
        if st.terminated then
          pure (.error "frame source is terminated")
        else
          state.set { st with spawned := true, events := st.events ++ [.spawn] }
          pure (.ok ()))
    , write := fun bytes => LeanIn.Task.EAsync.ofAsync (LeanIn.Task.Async.ofIO do
        let st ← state.get
        if !st.spawned then
          pure (.error "frame source is not spawned")
        else if st.closed then
          pure (.error "frame sink is closed")
        else
          state.set { st with writeLog := st.writeLog ++ [bytes] }
          pure (.ok ()))
    , readChunk := fun _budget => LeanIn.Task.EAsync.ofAsync (LeanIn.Task.Async.ofIO do
        let st ← state.get
        if !st.spawned then
          pure (.error "frame source is not spawned")
        else
          match st.pending with
          | [] => pure (.ok .eof)
          | chunk :: rest =>
              state.set { st with pending := rest, servedChunks := st.servedChunks + 1 }
              pure (.ok (.chunk chunk)))
    , closeStdin := LeanIn.Task.EAsync.ofAsync (LeanIn.Task.Async.ofIO do
        let st ← state.get
        if st.spawned then
          state.set { st with closed := true, events := st.events ++ [.closeStdin] }
        else
          state.set { st with events := st.events ++ [.closeStdin] }
        pure ())
    , terminate := LeanIn.Task.EAsync.ofAsync (LeanIn.Task.Async.ofIO do
        let st ← state.get
        if st.spawned then
          state.set
            { st with spawned := false, terminated := true, closed := true,
                      events := st.events ++ [.terminate] }
        else
          state.set { st with events := st.events ++ [.terminate] }
        pure ())
    }
  pure { hooks := hooks, state := state }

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

private partial def pumpUntilSettledTrace (hooks : HookInterface)
    (state : SessionDriverState) (index : Nat) (intake : IO.Ref (List String)) :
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
            let line :=
              s!"trace-intake|scenario=canonical-stream|phase=pump|index={index}|outcome=eof"
            intake.set ((← intake.get) ++ [line])
            pure (.error (.readFailed "end of stream before settlement"))
        | .parseError err =>
            let line :=
              s!"trace-intake|scenario=canonical-stream|phase=pump|index={index}|outcome=parseError|errorTag={wireErrorTag err}"
            intake.set ((← intake.get) ++ [line])
            pumpUntilSettledTrace hooks next (index + 1) intake
        | .line events _ =>
            let joined := String.intercalate "," (events.map eventTag)
            let line :=
              s!"trace-intake|scenario=canonical-stream|phase=pump|index={index}|outcome=line|events={events.length}|eventTags={joined}"
            intake.set ((← intake.get) ++ [line])
            pumpUntilSettledTrace hooks next (index + 1) intake

private structure CanonicalReplay where
  lines : List String
  served : Nat

private def canonicalReplay (chunks : List ByteArray) : IO CanonicalReplay := do
  let hooksRef ← makeChunkHooks chunks
  let intake ← IO.mkRef ([] : List String)
  let attempt : Except IO.Error String ←
    try
      let action : IO String := do
        let handshake ← runMachine hooksRef.hooks (fun hooks completion =>
          Session.handshake.run hooks completion)
        match handshake with
        | .error err => pure s!"error:{sessionErrorTag err}"
        | .ok handshakeState =>
            let sentPrompt ← runMachine hooksRef.hooks (fun hooks completion =>
              Session.send.run hooks handshakeState (.prompt (promptParams "hello"))
                completion)
            match sentPrompt with
            | .error err => pure s!"error:{sessionErrorTag err}"
            | .ok promptState =>
                let sentState ← runMachine hooksRef.hooks (fun hooks completion =>
                  Session.send.run hooks promptState .get_state completion)
                match sentState with
                | .error err => pure s!"error:{sessionErrorTag err}"
                | .ok getStateSent =>
                    let settledOutcome ←
                      pumpUntilSettledTrace hooksRef.hooks getStateSent 1 intake
                    match settledOutcome with
                    | .error err => pure s!"error:{sessionErrorTag err}"
                    | .ok settledState =>
                        let sentDrain ← runMachine hooksRef.hooks (fun hooks completion =>
                          Session.send.run hooks settledState .get_state completion)
                        match sentDrain with
                        | .error err => pure s!"error:{sessionErrorTag err}"
                        | .ok drainSent =>
                            let torn ← runMachine hooksRef.hooks (fun hooks completion =>
                              Session.teardown.run hooks 1000 drainSent completion)
                            let st ← hooksRef.state.get
                            match torn with
                            | .error err => pure s!"error:{sessionErrorTag err}"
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
                                pure fields
      pure (.ok (← action))
    catch e =>
      pure (.error e)
  let st ← hooksRef.state.get
  let intakeLines ← intake.get
  match attempt with
  | .error _ =>
      pure { lines :=
               [ "trace-case|scenario=canonical-stream|outcome=outerError|cleanRelease=false",
                 "trace-summary|scenario=canonical-stream|arms=1" ],
             served := st.servedChunks }
  | .ok fields =>
      let lines := intakeLines ++
        [ s!"trace-case|scenario=canonical-stream|outcome={fields}|cleanRelease=true",
          "trace-summary|scenario=canonical-stream|arms=1" ]
      pure { lines := lines, served := st.servedChunks }

private structure CapReplay where
  lines : List String
  served : Nat
  ok : Bool

private def capReplay (chunks : List ByteArray) : IO CapReplay := do
  let hooksRef ← makeChunkHooks chunks
  let attempt : Except IO.Error (String × Bool) ←
    try
      let action : IO (String × Bool) := do
        let inputSize := chunks.foldl (fun total chunk => total + chunk.size) 0
        let precondition :=
          defaultMaxFrameBytes == 1048576 && inputSize == 1048577
        let outcome ← runMachine hooksRef.hooks (fun hooks completion =>
          Session.handshake.run hooks completion)
        let st ← hooksRef.state.get
        match outcome with
        | .error (.readFailed detail) =>
            let capMarker := containsSubstr detail "exceeded the read cap"
            let capValue := containsSubstr detail "1048576"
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
      pure (.ok (← action))
    catch e =>
      pure (.error e)
  let st ← hooksRef.state.get
  match attempt with
  | .error _ =>
      pure { lines :=
               [ "trace-case|scenario=cap-refusal|outcome=outerError|cleanRelease=false",
                 "trace-summary|scenario=cap-refusal|arms=1" ],
             served := st.servedChunks, ok := false }
  | .ok (fields, ok) =>
      pure { lines :=
               [ s!"trace-case|scenario=cap-refusal|outcome={fields}|cleanRelease=true",
                 "trace-summary|scenario=cap-refusal|arms=1" ],
             served := st.servedChunks, ok := ok }

private structure ScheduleSpec where
  name : String
  canonicalInput : ByteArray
  partitions : List (Option Nat × List ByteArray)
  capName : String

private def buildScheduleSpecs (S crlfS : ByteArray) : List ScheduleSpec :=
  let twoPart := (List.range (S.size - 1)).map (fun i =>
    let k := i + 1
    (some k, [S.extract 0 k, S.extract k S.size]))
  [ { name := "whole", canonicalInput := S, partitions := [(none, [S])],
      capName := "cap-whole" },
    { name := "one-byte", canonicalInput := S,
      partitions := [(none, fixedChunks S 1)], capName := "cap-whole" },
    { name := "newline-boundaries", canonicalInput := S,
      partitions := [(none, newlineBoundaryChunks S)], capName := "cap-boundary" },
    { name := "crlf-boundaries", canonicalInput := crlfS,
      partitions := [(none, crlfBoundaryChunks crlfS)], capName := "cap-boundary" },
    { name := "fixed-7", canonicalInput := S,
      partitions := [(none, fixedChunks S 7)], capName := "cap-whole" },
    { name := "fixed-64", canonicalInput := S,
      partitions := [(none, fixedChunks S 64)], capName := "cap-boundary" },
    { name := "fixed-4096", canonicalInput := S,
      partitions := [(none, fixedChunks S 4096)], capName := "cap-fixed-4096" },
    { name := "seeded-1", canonicalInput := S,
      partitions := [(none, seededChunks S 1)], capName := "cap-boundary" },
    { name := "seeded-7", canonicalInput := S,
      partitions := [(none, seededChunks S 7)], capName := "cap-fixed-4096" },
    { name := "seeded-19", canonicalInput := S,
      partitions := [(none, seededChunks S 19)], capName := "cap-boundary" },
    { name := "two-part-every-offset", canonicalInput := S,
      partitions := twoPart, capName := "cap-whole" },
    { name := "cap-whole", canonicalInput := S, partitions := [(none, [S])],
      capName := "cap-whole" },
    { name := "cap-boundary", canonicalInput := S, partitions := [(none, [S])],
      capName := "cap-boundary" },
    { name := "cap-fixed-4096", canonicalInput := S, partitions := [(none, [S])],
      capName := "cap-fixed-4096" } ]

private def capChunksFor (name : String) (C : ByteArray) : List ByteArray :=
  match name with
  | "cap-whole" => [C]
  | "cap-boundary" =>
      [ C.extract 0 (defaultMaxFrameBytes - 1),
        C.extract (defaultMaxFrameBytes - 1) C.size ]
  | "cap-fixed-4096" => fixedChunks C 4096
  | _ => []

private def validateSchedules (specs : List ScheduleSpec) (S C : ByteArray) :
    Except String Unit := do
  for spec in specs do
    if spec.partitions.isEmpty then
      throw s!"schedule '{spec.name}' has no partitions"
    for (cut?, chunks) in spec.partitions do
      if !chunksValid chunks spec.canonicalInput then
        let cutLabel := match cut? with
          | some k => s!" cut={k}"
          | none => ""
        throw s!"schedule '{spec.name}'{cutLabel} has an invalid partition"
    if spec.name == "one-byte" then
      match spec.partitions with
      | [(_, chunks)] =>
          if chunks.length != S.size then
            throw s!"one-byte schedule has {chunks.length} chunks, expected {S.size}"
      | _ => throw "one-byte schedule must have exactly one partition"
    if spec.name == "two-part-every-offset" then
      if spec.partitions.length != S.size - 1 then
        throw s!"two-part-every-offset has {spec.partitions.length} cuts, expected {S.size - 1}"
    let capChunks := capChunksFor spec.capName C
    if !chunksValid capChunks C then
      throw s!"schedule '{spec.name}' has an invalid cap partition '{spec.capName}'"
  pure ()

private def traceBlockLines (canonicalLines capLines : List String) : List String :=
  canonicalLines ++ capLines ++ ["trace-summary|scenario=total|arms=2"]

private def traceBytes (lines : List String) : ByteArray :=
  String.toUTF8 (String.intercalate "\n" lines ++ "\n")

private partial def countNewlines (bytes : ByteArray) (i limit acc : Nat) : Nat :=
  if i >= limit then
    acc
  else if bytes.get! i == 0x0A then
    countNewlines bytes (i + 1) limit (acc + 1)
  else
    countNewlines bytes (i + 1) limit acc

private def lineNumberAt (bytes : ByteArray) (idx : Nat) : Nat :=
  1 + countNewlines bytes 0 (min idx bytes.size) 0

private partial def firstDiffLoop (expected produced : ByteArray) (i n : Nat) :
    Option Nat :=
  if i >= n then
    if expected.size == produced.size then
      none
    else
      some n
  else if expected.get! i != produced.get! i then
    some i
  else
    firstDiffLoop expected produced (i + 1) n

private def firstDiff (expected produced : ByteArray) : Option Nat :=
  firstDiffLoop expected produced 0 (min expected.size produced.size)

private def diffDetail (expected produced : ByteArray) : String :=
  match firstDiff expected produced with
  | none => "equal"
  | some idx =>
      let expectedByte :=
        if idx < expected.size then toString (expected.get! idx) else "eof"
      let producedByte :=
        if idx < produced.size then toString (produced.get! idx) else "eof"
      s!"line={lineNumberAt expected idx}|byte={idx}" ++
        s!"|expectedSize={expected.size}|producedSize={produced.size}" ++
        s!"|expectedByte={expectedByte}|producedByte={producedByte}"

private def getCapReplay (cache : IO.Ref (List (String × CapReplay)))
    (C : ByteArray) (capName : String) : IO (Except String CapReplay) := do
  let existing ← cache.get
  match existing.find? (fun entry => entry.1 == capName) with
  | some (_, replay) => pure (.ok replay)
  | none =>
      let chunks := capChunksFor capName C
      if !chunksValid chunks C then
        pure (.error s!"cap schedule '{capName}' has an invalid partition")
      else
        let replay ← capReplay chunks
        if !replay.ok then
          pure (.error s!"cap schedule '{capName}' refusal assertion failed")
        else if replay.served == 0 then
          pure (.error s!"cap schedule '{capName}' served no chunk")
        else if replay.served > chunks.length then
          pure (.error
            s!"cap schedule '{capName}' served {replay.served} chunks of {chunks.length}")
        else
          cache.set (existing ++ [(capName, replay)])
          pure (.ok replay)

private partial def runSpecs (specs : List ScheduleSpec) (B : ByteArray) (C : ByteArray)
    (cache : IO.Ref (List (String × CapReplay))) (mismatches : Nat) : IO Nat := do
  match specs with
  | [] => pure mismatches
  | spec :: rest =>
      let capResult ← getCapReplay cache C spec.capName
      match capResult with
      | .error reason =>
          IO.eprintln s!"split-replay: control scheduleValidity failed: {reason}"
          IO.println s!"split-replay|schedule={spec.name}|verdict=mismatch|bytes={B.size}"
          runSpecs rest B C cache (mismatches + 1)
      | .ok capTrace =>
          let mut firstMismatch : Option String := none
          let mut servedFailure : Option String := none
          for (cut?, chunks) in spec.partitions do
            let canonical ← canonicalReplay chunks
            if canonical.served < chunks.length then
              servedFailure := some
                s!"schedule '{spec.name}' served {canonical.served} of {chunks.length} chunks"
            else
              let lines := traceBlockLines canonical.lines capTrace.lines
              let produced := traceBytes lines
              if !bytesEqual produced B then
                let cutLabel := match cut? with
                  | some k => s!"|cut={k}"
                  | none => ""
                let detail := diffDetail B produced
                firstMismatch := some (s!"{cutLabel}|{detail}")
          match servedFailure with
          | some reason =>
              IO.eprintln s!"split-replay: control servedChunks failed: {reason}"
              IO.println s!"split-replay|schedule={spec.name}|verdict=mismatch|bytes={B.size}"
              runSpecs rest B C cache (mismatches + 1)
          | none =>
              match firstMismatch with
              | none =>
                  IO.println
                    s!"split-replay|schedule={spec.name}|verdict=match|bytes={B.size}"
                  runSpecs rest B C cache mismatches
              | some detail =>
                  IO.println
                    s!"split-replay|schedule={spec.name}|verdict=mismatch|bytes={B.size}{detail}"
                  runSpecs rest B C cache (mismatches + 1)

private def csv (value : String) : List String :=
  if value.isEmpty then [] else value.splitOn ","

private def parseKeyValues (line : String) : List (String × String) :=
  (line.splitOn "|").filterMap (fun part =>
    match part.splitOn "=" with
    | [key, value] => some (key, value)
    | _ => none)

private def fieldOf (kv : List (String × String)) (key : String) : Option String :=
  (kv.find? (fun pair => pair.1 == key)).map (fun pair => pair.2)

private structure BaselineCase where
  tags : List String
  parseTags : List String
  settled : Bool
  stretchOpen : Bool
  tornDown : Bool

private def parseBaselineCase (B : ByteArray) : Option BaselineCase := do
  let text := String.fromUTF8! B
  let line ← (text.splitOn "\n").find? (fun candidate =>
    candidate.startsWith "trace-case|scenario=canonical-stream|")
  let kv := parseKeyValues line
  let tagsStr ← fieldOf kv "eventTags"
  let parseTagsStr ← fieldOf kv "parseErrorTags"
  let settledStr ← fieldOf kv "settled"
  let stretchStr ← fieldOf kv "stretchOpen"
  let tornStr ← fieldOf kv "tornDown"
  pure { tags := csv tagsStr,
         parseTags := csv parseTagsStr,
         settled := settledStr == "true",
         stretchOpen := stretchStr == "true",
         tornDown := tornStr == "true" }

private def runSplitPipeCheck (B : ByteArray) (fakeChild pipeFixture : String) :
    IO (Bool × List String) := do
  let baseline? := parseBaselineCase B
  match baseline? with
  | none =>
      pure (false,
        ["split-replay|scenario=split-pipe|verdict=mismatch|reason=baselineFieldsUnparsed"])
  | some baseline =>
      let expectedTags :=
        baseline.tags.filter (fun tag =>
          tag != "completed:2:prompt" &&
            tag != "completed:3:get_state" && tag != "completed:4:get_state")
      let config : SessionRunConfig :=
        { prompt := promptParams "hello",
          shutdownDeadlineMs := 10000,
          spawn := .custom [fakeChild, "--split", pipeFixture] [] }
      let observed : Except IO.Error (Except SessionError SessionDriverState) ←
        try
          pure (.ok (← runSession config))
        catch e =>
          pure (.error e)
      match observed with
      | .error _ =>
          pure (false,
            ["split-replay|scenario=split-pipe|verdict=mismatch|reason=outerError"])
      | .ok (.error err) =>
          pure (false,
            [ s!"split-replay|scenario=split-pipe|verdict=mismatch|reason=sessionError:{sessionErrorTag err}" ])
      | .ok (.ok state) =>
          let tags := state.events.map eventTag
          let parseTags := state.parseErrors.map wireErrorTag
          let tagsMatch := tags == expectedTags
          let parseMatch := state.parseErrors.isEmpty
          let settledMatch := state.engine.settled == baseline.settled
          let stretchMatch := state.stretchOpen == baseline.stretchOpen
          let tornMatch := state.tornDown == baseline.tornDown
          let ok := tagsMatch && parseMatch && settledMatch && stretchMatch && tornMatch
          let fields :=
            s!"events={tags.length}|eventTags={String.intercalate "," tags}" ++
            s!"|parseErrors={state.parseErrors.length}" ++
            s!"|parseErrorTags={String.intercalate "," parseTags}" ++
            s!"|settled={state.engine.settled}" ++
            s!"|stretchOpen={state.stretchOpen}" ++
            s!"|tornDown={state.tornDown}"
          let detail :=
            s!"|expectedEventTags={String.intercalate "," expectedTags}" ++
            s!"|tagsMatch={tagsMatch}|parseMatch={parseMatch}" ++
            s!"|settledMatch={settledMatch}|stretchMatch={stretchMatch}" ++
            s!"|tornMatch={tornMatch}"
          pure (ok,
            [ s!"split-replay|scenario=split-pipe|verdict={if ok then "match" else "mismatch"}|{fields}{detail}" ])

private def runFlagControls (fakeChild pipeFixture : String) : IO (Bool × List String) := do
  let conflict ← IO.Process.output
    { cmd := fakeChild, args := #["--split", "--hold", pipeFixture] }
  let conflictOk := conflict.exitCode == 2 && conflict.stderr != "" &&
    containsSubstr conflict.stderr "--split"
  let affirmative ← IO.Process.output
    { cmd := fakeChild, args := #["--split", pipeFixture] }
  let fixtureText ← IO.FS.readFile pipeFixture
  let firstLine := match fixtureText.splitOn "\n" with
    | line :: _ => line
    | [] => ""
  let affirmativeOk := affirmative.exitCode == 0 &&
    affirmative.stdout == (firstLine ++ "\n")
  let lines :=
    [ s!"split-replay|control=flagConflict|ok={conflictOk}|exit={conflict.exitCode}",
      s!"split-replay|control=splitAffirmative|ok={affirmativeOk}|exit={affirmative.exitCode}" ]
  pure (conflictOk && affirmativeOk, lines)

def main (args : List String) : IO UInt32 := do
  match args with
  | [recordPath, canonicalPath, pipePath, fakeChild] =>
      let record ← IO.FS.readBinFile recordPath
      let S ← IO.FS.readBinFile canonicalPath
      match extractBaseline record with
      | none =>
          IO.eprintln
            "split-replay: control baselineExtraction failed: no trace-stdout/trace-stderr block"
          pure 1
      | some B =>
          match baselineExtractionControl B with
          | .error reason =>
              IO.eprintln s!"split-replay: control baselineExtraction failed: {reason}"
              pure 1
          | .ok () =>
              match comparatorSensitivityControl B with
              | .error reason =>
                  IO.eprintln s!"split-replay: control comparatorSensitivity failed: {reason}"
                  pure 1
              | .ok () =>
                  let C :=
                    ByteArray.mk (Array.replicate (defaultMaxFrameBytes + 1) (97 : UInt8))
                  let crlfS := transformCrlf S
                  let specs := buildScheduleSpecs S crlfS
                  match validateSchedules specs S C with
                  | .error reason =>
                      IO.eprintln s!"split-replay: control scheduleValidity failed: {reason}"
                      pure 1
                  | .ok () =>
                      IO.println "split-replay|control=baselineExtraction|ok=true"
                      IO.println "split-replay|control=comparatorSensitivity|ok=true"
                      IO.println "split-replay|control=scheduleValidity|ok=true"
                      let cache ← IO.mkRef ([] : List (String × CapReplay))
                      let mismatches ← runSpecs specs B C cache 0
                      let (sr2Ok, sr2Lines) ← runSplitPipeCheck B fakeChild pipePath
                      for line in sr2Lines do
                        IO.println line
                      let (flagOk, flagLines) ← runFlagControls fakeChild pipePath
                      for line in flagLines do
                        IO.println line
                      let totalMismatches :=
                        mismatches + (if sr2Ok then 0 else 1) + (if flagOk then 0 else 1)
                      IO.println
                        s!"split-replay|summary|schedules={specs.length}|mismatches={totalMismatches}|bytes={B.size}"
                      (← IO.getStdout).flush
                      pure (if totalMismatches == 0 then 0 else 1)
  | _ =>
      IO.eprintln
        "split_replay: expected four arguments: <record> <canonical-fixture> <pipe-fixture> <fake-child>"
      pure 2
