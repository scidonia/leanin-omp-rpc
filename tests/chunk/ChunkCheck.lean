import OmpRpc.Chunk
import OmpRpc.Value
import OmpRpc.Wire

/-! Executed checks for the `OmpRpc.Chunk` v2 chunk reassembler. Every check drives the
public `ChunkAssembler.new`, `pushChunk`, `ChunkOutcome`, and `ChunkError` surface and
exits nonzero on any mismatch. -/

private instance : Repr Frame where
  reprPrec frame _ := Std.Format.text (encodeFrame frame)

private def check (failures : Nat) (name : String) (ok : Bool) (detail : String := "") :
    IO Nat := do
  if ok then
    IO.println s!"PASS {name}"
    pure failures
  else
    IO.println s!"FAIL {name}: {detail}"
    pure (failures + 1)

private def stripNewline (s : String) : String :=
  match s.toList.reverse with
  | '\n' :: rest => String.ofList rest.reverse
  | _ => s

private def readText (name : String) : IO String := do
  let s ← IO.FS.readFile (System.FilePath.mk s!"fixtures/{name}")
  pure (stripNewline s)

private def loadFrame (name : String) : IO Frame := do
  let text ← readText name
  match decodeFrame defaultMaxFrameBytes (String.toUTF8 text) with
  | .ok frame => pure frame
  | .error err => throw (IO.userError s!"fixture {name} decode failed: {reprStr err}")

private def jInt (n : Int) : Lean.Json := Lean.Json.num (Lean.JsonNumber.fromInt n)

private def jNat (n : Nat) : Lean.Json := jInt (Int.ofNat n)

private def jNumber (mantissa : Int) (exponent : Nat) : Lean.Json :=
  Lean.Json.num { mantissa := mantissa, exponent := exponent }

private def b64Char (v : Nat) : Char :=
  if v < 26 then Char.ofNat (65 + v)
  else if v < 52 then Char.ofNat (97 + v - 26)
  else if v < 62 then Char.ofNat (48 + v - 52)
  else if v == 62 then '+'
  else '/'

private def b64Encode (bytes : ByteArray) : String :=
  let rec go (i : Nat) (acc : List Char) : List Char :=
    if i ≥ bytes.size then
      acc.reverse
    else
      let b0 := (bytes.get! i).toNat
      if i + 1 ≥ bytes.size then
        let c0 := b64Char (b0 / 4)
        let c1 := b64Char ((b0 % 4) * 16)
        ('=' :: '=' :: c1 :: c0 :: acc).reverse
      else if i + 2 ≥ bytes.size then
        let b1 := (bytes.get! (i + 1)).toNat
        let c0 := b64Char (b0 / 4)
        let c1 := b64Char ((b0 % 4) * 16 + b1 / 16)
        let c2 := b64Char ((b1 % 16) * 4)
        ('=' :: c2 :: c1 :: c0 :: acc).reverse
      else
        let b1 := (bytes.get! (i + 1)).toNat
        let b2 := (bytes.get! (i + 2)).toNat
        let c0 := b64Char (b0 / 4)
        let c1 := b64Char ((b0 % 4) * 16 + b1 / 16)
        let c2 := b64Char ((b1 % 16) * 4 + b2 / 64)
        let c3 := b64Char (b2 % 64)
        go (i + 3) (c3 :: c2 :: c1 :: c0 :: acc)
  String.ofList (go 0 [])

private def chunkFrameWith (chunkId index count byteLength data : Lean.Json) : Frame :=
  .rpc_chunk (Lean.Json.mkObj [
    ("type", Lean.Json.str "rpc_chunk"),
    ("chunkId", chunkId),
    ("index", index),
    ("count", count),
    ("byteLength", byteLength),
    ("data", data)
  ])

private def chunkFrame (chunkId : String) (index count byteLength : Nat)
    (payload : ByteArray) : Frame :=
  chunkFrameWith (Lean.Json.str chunkId) (jNat index) (jNat count) (jNat byteLength)
    (Lean.Json.str (b64Encode payload))

private def textChunk (chunkId : String) (index count byteLength : Nat)
    (payload : String) : Frame :=
  chunkFrame chunkId index count byteLength (String.toUTF8 payload)

private def outcomeStr : ChunkOutcome → String
  | .passthrough frame => s!"passthrough {encodeFrame frame}"
  | .pending => "pending"
  | .complete bytes => s!"complete size={bytes.size}"

private def failedAssembler : ChunkAssembler := ChunkAssembler.new 0

private def pushPendingOr (failures : Nat) (name : String)
    (assembler : ChunkAssembler) (frame : Frame) : IO (Nat × ChunkAssembler) := do
  match pushChunk assembler frame with
  | .ok (.pending, next) => pure (← check failures name true, next)
  | .ok (outcome, _) =>
      let f ← check failures name false s!"expected pending, got {outcomeStr outcome}"
      pure (f, failedAssembler)
  | .error err =>
      let f ← check failures name false s!"expected pending, refused: {reprStr err}"
      pure (f, failedAssembler)

private def pushCompleteOr (failures : Nat) (name : String)
    (assembler : ChunkAssembler) (frame : Frame) :
    IO (Nat × ByteArray × ChunkAssembler) := do
  match pushChunk assembler frame with
  | .ok (.complete bytes, next) => pure (← check failures name true, bytes, next)
  | .ok (outcome, _) =>
      let f ← check failures name false s!"expected complete, got {outcomeStr outcome}"
      pure (f, ByteArray.empty, failedAssembler)
  | .error err =>
      let f ← check failures name false s!"expected complete, refused: {reprStr err}"
      pure (f, ByteArray.empty, failedAssembler)

private def pushPassthroughOr (failures : Nat) (name : String) (assembler : ChunkAssembler)
    (frame : Frame) : IO (Nat × Option Frame × ChunkAssembler) := do
  match pushChunk assembler frame with
  | .ok (.passthrough echoed, next) => pure (← check failures name true, some echoed, next)
  | .ok (outcome, _) =>
      let f ← check failures name false s!"expected passthrough, got {outcomeStr outcome}"
      pure (f, none, failedAssembler)
  | .error err =>
      let f ← check failures name false s!"expected passthrough, refused: {reprStr err}"
      pure (f, none, failedAssembler)

private def expectInvalidMetadata (failures : Nat) (name : String)
    (res : Except ChunkError (ChunkOutcome × ChunkAssembler)) : IO Nat := do
  match res with
  | .error (.invalidMetadata detail) =>
      check failures name (detail != "") "empty detail"
  | .error err =>
      check failures name false s!"wrong error {reprStr err}"
  | .ok (outcome, _) =>
      check failures name false s!"expected invalidMetadata, got {outcomeStr outcome}"

private def expectInvalidData (failures : Nat) (name : String)
    (res : Except ChunkError (ChunkOutcome × ChunkAssembler)) : IO Nat := do
  match res with
  | .error (.invalidData detail) =>
      check failures name (detail != "") "empty detail"
  | .error err =>
      check failures name false s!"wrong error {reprStr err}"
  | .ok (outcome, _) =>
      check failures name false s!"expected invalidData, got {outcomeStr outcome}"

private def expectSequenceMismatch (failures : Nat) (name : String)
    (res : Except ChunkError (ChunkOutcome × ChunkAssembler))
    (needle : String) (expectedIndex receivedIndex : Nat) : IO Nat := do
  match res with
  | .error (.sequenceMismatch detail expected received) =>
      let ok := detail.contains needle && expected == expectedIndex && received == receivedIndex
      check failures name ok
        s!"detail='{detail}' expected={expected} received={received}; wanted needle '{needle}' expected={expectedIndex} received={receivedIndex}"
  | .error err =>
      check failures name false s!"wrong error {reprStr err}"
  | .ok (outcome, _) =>
      check failures name false s!"expected sequenceMismatch, got {outcomeStr outcome}"

private def expectOverCap (failures : Nat) (name : String)
    (res : Except ChunkError (ChunkOutcome × ChunkAssembler))
    (expectedDeclared expectedCap : Nat) : IO Nat := do
  match res with
  | .error (.overCap declared cap) =>
      check failures name (declared == expectedDeclared && cap == expectedCap)
        s!"declared={declared} cap={cap}; wanted declared={expectedDeclared} cap={expectedCap}"
  | .error err =>
      check failures name false s!"wrong error {reprStr err}"
  | .ok (outcome, _) =>
      check failures name false s!"expected overCap, got {outcomeStr outcome}"

private def expectExceedsDeclared (failures : Nat) (name : String)
    (res : Except ChunkError (ChunkOutcome × ChunkAssembler))
    (expectedReceived expectedDeclared : Nat) : IO Nat := do
  match res with
  | .error (.exceedsDeclared received declared) =>
      check failures name (received == expectedReceived && declared == expectedDeclared)
        s!"received={received} declared={declared}; wanted received={expectedReceived} declared={expectedDeclared}"
  | .error err =>
      check failures name false s!"wrong error {reprStr err}"
  | .ok (outcome, _) =>
      check failures name false s!"expected exceedsDeclared, got {outcomeStr outcome}"

private def expectLengthMismatch (failures : Nat) (name : String)
    (res : Except ChunkError (ChunkOutcome × ChunkAssembler))
    (expectedReceived expectedDeclared : Nat) : IO Nat := do
  match res with
  | .error (.lengthMismatch received declared) =>
      check failures name (received == expectedReceived && declared == expectedDeclared)
        s!"received={received} declared={declared}; wanted received={expectedReceived} declared={expectedDeclared}"
  | .error err =>
      check failures name false s!"wrong error {reprStr err}"
  | .ok (outcome, _) =>
      check failures name false s!"expected lengthMismatch, got {outcomeStr outcome}"

private def run : IO UInt32 := do
  let mut failures := 0
  let start := ChunkAssembler.new
  let readyFrame ← loadFrame "ready.jsonl"
  let chunk0 ← loadFrame "valid_chunk0.jsonl"
  let chunk1 ← loadFrame "valid_chunk1.jsonl"
  let interleaved ← loadFrame "interleaved_other.jsonl"
  let assembled := String.toUTF8 "hello world"

  -- C1: valid reassembly in index order, idle passthrough, pending/complete, reuse.
  failures ← check failures "C1 defaultMaxReassembledBytes constant"
    (defaultMaxReassembledBytes == 67108864) s!"got {defaultMaxReassembledBytes}"
  failures ← check failures "C1 default assembler cap"
    (start.maxReassembledBytes == defaultMaxReassembledBytes)
    s!"got {start.maxReassembledBytes}"
  let r ← pushPassthroughOr failures "C1 idle non-chunk passthrough" start readyFrame
  failures := r.1
  let echoed := r.2.1
  let passthroughNext := r.2.2
  failures ← check failures "C1 passthrough preserves frame untouched"
    (echoed == some readyFrame) s!"echoed={outcomeStr (.passthrough readyFrame)}"
  failures ← check failures "C1 passthrough keeps assembler idle"
    (passthroughNext == start) "assembler changed"
  let r ← pushPendingOr failures "C1 sequence first chunk pending" start chunk0
  failures := r.1
  let next0 := r.2
  let r ← pushCompleteOr failures "C1 sequence final chunk completes" next0 chunk1
  failures := r.1
  let bytes := r.2.1
  let next1 := r.2.2
  failures ← check failures "C1 completion concatenates decoded bytes in index order"
    (bytes == assembled) s!"got size={bytes.size}, expected size={assembled.size}"
  failures ← check failures "C1 assembler idle after completion"
    (next1 == start) "assembler stayed pending"
  let r ← pushPendingOr failures "C1 reuse starts a fresh sequence pending" next1 chunk0
  failures := r.1
  let next2 := r.2
  let r ← pushCompleteOr failures "C1 reuse completes the fresh sequence" next2 chunk1
  failures := r.1
  let bytes2 := r.2.1
  let next3 := r.2.2
  failures ← check failures "C1 reuse returns the same reassembled bytes and idle state"
    (bytes2 == assembled && next3 == start) "reuse mismatch"

  -- C2: wrong chunkId and interleaved second sequence, with control.
  let r ← pushPendingOr failures "C2 first chunk pending" start chunk0
  failures := r.1
  let c2Pending := r.2
  failures ← expectSequenceMismatch failures "C2 interleaved second sequence chunkId refused"
    (pushChunk c2Pending interleaved) "chunkId" 1 0
  let otherAtExpected := textChunk "seq-2" 1 2 11 "world"
  failures ← expectSequenceMismatch failures "C2 wrong chunkId at expected index refused"
    (pushChunk c2Pending otherAtExpected) "chunkId" 1 1
  let r ← pushCompleteOr failures "C2 matching chunkId control accepted" c2Pending chunk1
  failures := r.1
  let c2Bytes := r.2.1
  let c2Next := r.2.2
  failures ← check failures "C2 control completes reassembled bytes and idle state"
    (c2Bytes == assembled && c2Next == start) "control mismatch"

  -- C3: wrong index — nonzero start, skip, repeat — with an expected-index control.
  let nonzeroStart := textChunk "seq-1" 1 2 11 "world"
  failures ← expectSequenceMismatch failures "C3 nonzero start index refused"
    (pushChunk start nonzeroStart) "index" 0 1
  let seqC0 := textChunk "seq-3" 0 3 9 "abc"
  let seqC1 := textChunk "seq-3" 1 3 9 "def"
  let seqC2 := textChunk "seq-3" 2 3 9 "ghi"
  let r ← pushPendingOr failures "C3 three-chunk sequence first chunk pending" start seqC0
  failures := r.1
  let c3Pending := r.2
  failures ← expectSequenceMismatch failures "C3 skipped index refused"
    (pushChunk c3Pending seqC2) "index" 1 2
  failures ← expectSequenceMismatch failures "C3 repeated index refused"
    (pushChunk c3Pending seqC0) "index" 1 0
  let r ← pushPendingOr failures "C3 expected index control accepted" c3Pending seqC1
  failures := r.1
  let c3Next := r.2
  let threeBytes := String.toUTF8 "abcdefghi"
  let r ← pushCompleteOr failures "C3 three-chunk sequence completes after control" c3Next seqC2
  failures := r.1
  let c3Bytes := r.2.1
  let c3Done := r.2.2
  failures ← check failures "C3 control concatenates chunks in index order"
    (c3Bytes == threeBytes && c3Done == start) "control mismatch"

  -- C4: wrong count or byteLength, with matching control.
  let r ← pushPendingOr failures "C4 first chunk pending" start chunk0
  failures := r.1
  let c4Pending := r.2
  let wrongCount := textChunk "seq-1" 1 3 11 "world"
  failures ← expectSequenceMismatch failures "C4 wrong count refused"
    (pushChunk c4Pending wrongCount) "count" 1 1
  let wrongLength := textChunk "seq-1" 1 2 12 "world"
  failures ← expectSequenceMismatch failures "C4 wrong byteLength refused"
    (pushChunk c4Pending wrongLength) "byteLength" 1 1
  let r ← pushCompleteOr failures "C4 matching count and byteLength control accepted" c4Pending chunk1
  failures := r.1
  let c4Bytes := r.2.1
  let c4Next := r.2.2
  failures ← check failures "C4 control completes reassembled bytes and idle state"
    (c4Bytes == assembled && c4Next == start) "control mismatch"

  -- C5: non-chunk frame interrupts pending sequence; same frame passes through while idle.
  let r ← pushPassthroughOr failures "C5 idle non-chunk control passes through" start readyFrame
  failures := r.1
  let idleEcho := r.2.1
  let idleNext := r.2.2
  failures ← check failures "C5 idle control preserves frame untouched" (idleEcho == some readyFrame) "frame changed"
  failures ← check failures "C5 idle control keeps assembler idle" (idleNext == start) "assembler changed"
  let r ← pushPendingOr failures "C5 first chunk pending" start chunk0
  failures := r.1
  let c5Pending := r.2
  match pushChunk c5Pending readyFrame with
  | .error (.sequenceInterrupted detail) =>
      failures ← check failures "C5 non-chunk frame while pending refused as interrupted"
        (detail != "") "empty detail"
  | .error err =>
      failures ← check failures "C5 non-chunk frame while pending refused as interrupted"
        false s!"wrong error {reprStr err}"
  | .ok (outcome, _) =>
      failures ← check failures "C5 non-chunk frame while pending refused as interrupted"
        false s!"expected sequenceInterrupted, got {outcomeStr outcome}"
  let r ← pushCompleteOr failures "C5 pending sequence continues with matching chunk" c5Pending chunk1
  failures := r.1
  let c5Bytes := r.2.1
  let c5Next := r.2.2
  failures ← check failures "C5 control completes reassembled bytes and idle state"
    (c5Bytes == assembled && c5Next == start) "control mismatch"

  -- C6: reassembly cap, with reduced test cap and at-cap control.
  let overDefault := textChunk "seq-cap" 0 2 (defaultMaxReassembledBytes + 1) "x"
  failures ← expectOverCap failures "C6 default cap refuses declared byteLength over cap"
    (pushChunk start overDefault) (defaultMaxReassembledBytes + 1) defaultMaxReassembledBytes
  let overDefaultBadData := chunkFrameWith (Lean.Json.str "seq-cap") (jNat 0) (jNat 2)
    (jNat (defaultMaxReassembledBytes + 1)) (Lean.Json.str "!!!!")
  failures ← expectOverCap failures "C6 cap checked before payload decode"
    (pushChunk start overDefaultBadData) (defaultMaxReassembledBytes + 1) defaultMaxReassembledBytes
  let smallCap := ChunkAssembler.new 16
  failures ← check failures "C6 reduced assembler cap" (smallCap.maxReassembledBytes == 16)
    s!"got {smallCap.maxReassembledBytes}"
  let overSmall := textChunk "seq-small" 0 2 17 "01234567"
  failures ← expectOverCap failures "C6 reduced cap refuses chunk over cap"
    (pushChunk smallCap overSmall) 17 16
  let atCap0 := textChunk "seq-atcap" 0 2 16 "12345678"
  let atCap1 := textChunk "seq-atcap" 1 2 16 "abcdefgh"
  let r ← pushPendingOr failures "C6 at-cap first chunk pending" smallCap atCap0
  failures := r.1
  let atCapPending := r.2
  let atCapBytesExpected := String.toUTF8 "12345678abcdefgh"
  let r ← pushCompleteOr failures "C6 at-cap sequence completes" atCapPending atCap1
  failures := r.1
  let atCapBytes := r.2.1
  let atCapNext := r.2.2
  failures ← check failures "C6 at-cap control returns bytes and idle state"
    (atCapBytes == atCapBytesExpected && atCapBytes.size == 16 && atCapNext == smallCap)
    "at-cap mismatch"

  -- C7: envelope sanity with valid-chunk controls.
  let validEnv ← loadFrame "envelope_valid.jsonl"
  let r ← pushPendingOr failures "C7 valid envelope control accepted" start validEnv
  failures := r.1
  let paddedCanonical := chunkFrameWith (Lean.Json.str "env-2") (jNat 0) (jNat 2)
    (jNat 1) (Lean.Json.str "QQ==")
  let r ← pushPendingOr failures "C7 two-padding canonical base64 control accepted" start paddedCanonical
  failures := r.1
  let onePaddingCanonical := chunkFrameWith (Lean.Json.str "env-3") (jNat 0) (jNat 2)
    (jNat 2) (Lean.Json.str "QUI=")
  let r ← pushPendingOr failures "C7 one-padding canonical base64 control accepted" start onePaddingCanonical
  failures := r.1
  let paddedMidTwo := chunkFrameWith (Lean.Json.str "env-4") (jNat 0) (jNat 2)
    (jNat 4) (Lean.Json.str "QA==AAAA")
  failures ← expectInvalidData failures "C7 mid-sequence two-padding base64 refused"
    (pushChunk start paddedMidTwo)
  let paddedMidBoth := chunkFrameWith (Lean.Json.str "env-5") (jNat 0) (jNat 2)
    (jNat 2) (Lean.Json.str "QQ==QQ==")
  failures ← expectInvalidData failures "C7 padding in both quanta refused"
    (pushChunk start paddedMidBoth)
  let multiQuantumPadded := chunkFrameWith (Lean.Json.str "env-6") (jNat 0) (jNat 1)
    (jNat 4) (Lean.Json.str "QUJDRA==")
  let r ← pushCompleteOr failures "C7 multi-quantum canonical one-padding control completes"
    start multiQuantumPadded
  failures := r.1
  let multiQuantumBytes := r.2.1
  let multiQuantumNext := r.2.2
  failures ← check failures "C7 multi-quantum control decodes and returns idle"
    (multiQuantumBytes == String.toUTF8 "ABCD" && multiQuantumNext == start)
    "multi-quantum control mismatch"
  let long128 := String.ofList (List.replicate 128 'a')
  let long129 := String.ofList (List.replicate 129 'a')
  let okLong := chunkFrameWith (Lean.Json.str long128) (jNat 0) (jNat 2)
    (jNat 1) (Lean.Json.str "QQ==")
  let r ← pushPendingOr failures "C7 128-character chunkId control accepted" start okLong
  failures := r.1
  let badLong := chunkFrameWith (Lean.Json.str long129) (jNat 0) (jNat 2)
    (jNat 1) (Lean.Json.str "QQ==")
  failures ← expectInvalidMetadata failures "C7 overlong 129-character chunkId refused"
    (pushChunk start badLong)
  let metaFixtures : List (String × String) := [
    ("envelope_empty_chunk_id.jsonl", "empty chunkId"),
    ("envelope_nonstring_chunk_id.jsonl", "non-string chunkId"),
    ("envelope_noninteger_index.jsonl", "non-integer index"),
    ("envelope_negative_index.jsonl", "negative index"),
    ("envelope_missing_count.jsonl", "missing count"),
    ("envelope_negative_byte_length.jsonl", "negative byteLength"),
    ("envelope_index_at_count.jsonl", "index at count")
  ]
  for (file, label) in metaFixtures do
    let frame ← loadFrame file
    failures ← expectInvalidMetadata failures s!"C7 {label} refused" (pushChunk start frame)
  let dataFixtures : List (String × String) := [
    ("envelope_bad_alphabet.jsonl", "bad base64 alphabet"),
    ("envelope_wrong_padding.jsonl", "wrong base64 padding"),
    ("envelope_noncanonical_base64.jsonl", "non-canonical base64"),
    ("envelope_empty_data.jsonl", "empty data"),
    ("envelope_nonstring_data.jsonl", "non-string data")
  ]
  for (file, label) in dataFixtures do
    let frame ← loadFrame file
    failures ← expectInvalidData failures s!"C7 {label} refused" (pushChunk start frame)
  let nonObject : Frame := .rpc_chunk (Lean.Json.str "not an object")
  failures ← expectInvalidMetadata failures "C7 non-object envelope refused" (pushChunk start nonObject)
  let missingChunkId : Frame := .rpc_chunk (Lean.Json.mkObj [
    ("type", Lean.Json.str "rpc_chunk"), ("index", jNat 0), ("count", jNat 2),
    ("byteLength", jNat 1), ("data", Lean.Json.str "QQ==")])
  failures ← expectInvalidMetadata failures "C7 missing chunkId refused" (pushChunk start missingChunkId)
  let missingData : Frame := .rpc_chunk (Lean.Json.mkObj [
    ("type", Lean.Json.str "rpc_chunk"), ("chunkId", Lean.Json.str "env-1"),
    ("index", jNat 0), ("count", jNat 2), ("byteLength", jNat 1)])
  failures ← expectInvalidData failures "C7 missing data refused" (pushChunk start missingData)
  let nonIntCount := chunkFrameWith (Lean.Json.str "env-1") (jNat 0)
    (Lean.Json.str "2") (jNat 1) (Lean.Json.str "QQ==")
  failures ← expectInvalidMetadata failures "C7 non-integer count refused" (pushChunk start nonIntCount)
  let nonIntLength := chunkFrameWith (Lean.Json.str "env-1") (jNat 0) (jNat 2)
    (jNumber 15 1) (Lean.Json.str "QQ==")
  failures ← expectInvalidMetadata failures "C7 non-integer byteLength refused" (pushChunk start nonIntLength)
  let negativeCount := chunkFrameWith (Lean.Json.str "env-1") (jNat 0) (jInt (-1))
    (jNat 1) (Lean.Json.str "QQ==")
  failures ← expectInvalidMetadata failures "C7 negative count refused" (pushChunk start negativeCount)
  let indexAboveCount := chunkFrameWith (Lean.Json.str "env-1") (jNat 5) (jNat 2)
    (jNat 1) (Lean.Json.str "QQ==")
  failures ← expectInvalidMetadata failures "C7 index above count refused" (pushChunk start indexAboveCount)
  let badBase64Cases : List (String × String) := [
    ("length not multiple of four", "QQ="),
    ("one-character quantum", "A"),
    ("all padding", "===="),
    ("padding in middle", "AB=C"),
    ("non-canonical one-padding", "QUJ=")
  ]
  for (label, dataStr) in badBase64Cases do
    let frame := chunkFrameWith (Lean.Json.str "env-1") (jNat 0) (jNat 2)
      (jNat 1) (Lean.Json.str dataStr)
    failures ← expectInvalidData failures s!"C7 base64 {label} refused" (pushChunk start frame)

  -- C8: length accounting.
  let len0 := textChunk "seq-len" 0 3 5 "abc"
  let len1 := textChunk "seq-len" 1 3 5 "def"
  let r ← pushPendingOr failures "C8 exceeds-declared first chunk pending" start len0
  failures := r.1
  let lenPending := r.2
  failures ← expectExceedsDeclared failures "C8 payload above declared refused mid-sequence"
    (pushChunk lenPending len1) 6 5
  let immediateOver := textChunk "seq-immediate" 0 2 2 "abc"
  failures ← expectExceedsDeclared failures "C8 first chunk above declared refused"
    (pushChunk start immediateOver) 3 2
  let finalOver0 := textChunk "seq-over" 0 2 4 "abc"
  let finalOver1 := textChunk "seq-over" 1 2 4 "def"
  let r ← pushPendingOr failures "C8 final overrun first chunk pending" start finalOver0
  failures := r.1
  let finalOverPending := r.2
  failures ← expectExceedsDeclared failures "C8 final chunk above declared refused as exceedsDeclared"
    (pushChunk finalOverPending finalOver1) 6 4
  let short0 := textChunk "seq-short" 0 2 5 "abc"
  let short1 := textChunk "seq-short" 1 2 5 "d"
  let r ← pushPendingOr failures "C8 final mismatch first chunk pending" start short0
  failures := r.1
  let shortPending := r.2
  failures ← expectLengthMismatch failures "C8 accumulated size below declared refused at count-th chunk"
    (pushChunk shortPending short1) 4 5
  let exact0 := textChunk "seq-exact" 0 2 4 "ab"
  let exact1 := textChunk "seq-exact" 1 2 4 "cd"
  let r ← pushPendingOr failures "C8 exact-match control first chunk pending" start exact0
  failures := r.1
  let exactPending := r.2
  let exactBytesExpected := String.toUTF8 "abcd"
  let r ← pushCompleteOr failures "C8 exact-match control completes" exactPending exact1
  failures := r.1
  let exactBytes := r.2.1
  let exactNext := r.2.2
  failures ← check failures "C8 exact-match control bytes and idle state"
    (exactBytes == exactBytesExpected && exactNext == start) "exact-match mismatch"

  if failures == 0 then
    IO.println "chunk checks: all passed"
    pure 0
  else
    IO.println s!"chunk checks: {failures} failure(s)"
    pure 1

def main : IO UInt32 := run
