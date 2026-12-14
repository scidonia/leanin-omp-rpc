import OmpRpc.Value

/-!
# v2 chunk reassembly

The protocol v2 chunk reassembler as a pure model. `pushChunk` accepts one parsed
`Frame` at a time in stream order and returns a `ChunkOutcome` together with the next
`ChunkAssembler` state, or a typed `ChunkError`. A non-chunk frame while idle passes
through untouched; a non-chunk frame while a sequence is pending is refused as
interrupted. At most one chunk sequence may be pending at a time.

A chunk envelope is validated in a fixed order before its payload is accepted: JSON
object shape, `chunkId` (nonempty string of at most 128 characters), `index`, `count`,
and `byteLength` (nonnegative integers with `index < count`), the reassembly cap on
declared `byteLength`, then canonical base64 `data`. The cap is supplied at assembler
construction; `defaultMaxReassembledBytes` is the reference decoder's 64 MiB default.
Only declared `byteLength` is bounded by the cap; per-chunk and sequence policy constants
used by the sender are not enforced on reassembly.

Chunk payloads are accumulated as a list of decoded `ByteArray` values and concatenated
once, in index order, when the final chunk completes the sequence. Completion returns
the reassembled bytes; UTF-8 decoding and JSON parsing of the reassembled frame belong
to the caller.
-/

/-- Default maximum reassembled frame size in bytes (64 MiB), used when a `ready` frame
omits `maxReassembledFrameBytes` or no smaller cap is requested. -/
def defaultMaxReassembledBytes : Nat := 67108864

/-- A typed refusal from `pushChunk`. -/
inductive ChunkError where
  /-- Chunk envelope metadata is malformed: not an object, invalid `chunkId`, missing or
  non-integer or negative `index`/`count`/`byteLength`, or `index ≥ count`. -/
  | invalidMetadata (detail : String)
  /-- The chunk's `data` member is missing, not a string, empty, or not canonical
  standard base64 with correct padding. -/
  | invalidData (detail : String)
  /-- A chunk disagrees with the pending sequence's `chunkId`, `count`, `byteLength`, or
  expected index, or a sequence starts at a nonzero index. `expectedIndex` and
  `receivedIndex` carry both indices of the comparison. -/
  | sequenceMismatch (detail : String) (expectedIndex : Nat) (receivedIndex : Nat)
  /-- A non-chunk frame arrived while a chunk sequence is pending. -/
  | sequenceInterrupted (detail : String)
  /-- Accumulated decoded payload bytes exceed the sequence's declared `byteLength`. -/
  | exceedsDeclared (receivedBytes : Nat) (declaredBytes : Nat)
  /-- All `count` chunks arrived but the accumulated decoded size differs from the
  declared `byteLength`. -/
  | lengthMismatch (receivedBytes : Nat) (declaredBytes : Nat)
  /-- The chunk's declared `byteLength` exceeds the reassembly cap. -/
  | overCap (declaredBytes : Nat) (cap : Nat)
  deriving BEq, Repr, Inhabited

private structure PendingChunks where
  chunkId : String
  count : Nat
  byteLength : Nat
  nextIndex : Nat
  /-- Decoded payloads in reverse arrival order; reversed when concatenated. -/
  chunks : List ByteArray
  receivedBytes : Nat
  deriving BEq, Inhabited

/-- Pure reassembler state: the caller-supplied reassembly cap and at most one pending
chunk sequence. -/
structure ChunkAssembler where
  /-- Advertised maximum reassembled frame size in bytes. -/
  maxReassembledBytes : Nat := defaultMaxReassembledBytes
  /-- The pending sequence, or `none` when idle. -/
  private pending : Option PendingChunks := none
  deriving BEq, Inhabited

/-- A fresh idle assembler whose reassembly cap is `maxReassembledBytes`. -/
def ChunkAssembler.new (maxReassembledBytes : Nat := defaultMaxReassembledBytes) :
    ChunkAssembler :=
  { maxReassembledBytes := maxReassembledBytes }

/-- The observable result of one accepted `pushChunk` call. -/
inductive ChunkOutcome where
  /-- The frame was not a chunk and no sequence was pending; the frame is returned
  untouched. -/
  | passthrough (frame : Frame)
  /-- The chunk was accepted and the sequence is incomplete. -/
  | pending
  /-- The final chunk completed the sequence; `bytes` is the concatenated decoded payload
  in index order. -/
  | complete (bytes : ByteArray)
  deriving BEq, Inhabited

private abbrev JObject := Std.TreeMap.Raw String Lean.Json compare

private def jsonNumberToNat? (n : Lean.JsonNumber) : Option Nat :=
  let rec strip (m : Int) (e : Nat) : Option Nat :=
    if m < 0 then
      none
    else
      match e with
      | 0 => some m.toNat
      | e + 1 =>
          if m % 10 == 0 then strip (m / 10) e else none
  strip n.mantissa n.exponent

private def base64Value? (c : Char) : Option Nat :=
  let n := c.toNat
  if n ≥ 65 && n ≤ 90 then
    some (n - 65)
  else if n ≥ 97 && n ≤ 122 then
    some (n - 71)
  else if n ≥ 48 && n ≤ 57 then
    some (n + 4)
  else if n == 43 then
    some 62
  else if n == 47 then
    some 63
  else
    none

/-- Decode one four-character base64 quantum. Padding must appear only in the final
positions, and the unused low bits of a padded quantum must be zero, which is exactly
the condition that re-encoding the decoded bytes reproduces the input. -/
private def decodeBase64Quantum (c0 c1 c2 c3 : Char) : Option (List UInt8) :=
  if c3 == '=' then
    if c2 == '=' then
      match base64Value? c0, base64Value? c1 with
      | some a, some b =>
          if b % 16 != 0 then
            none
          else
            some [UInt8.ofNat (a * 4 + b / 16)]
      | _, _ => none
    else
      match base64Value? c0, base64Value? c1, base64Value? c2 with
      | some a, some b, some c =>
          if c % 4 != 0 then
            none
          else
            let b0 := UInt8.ofNat (a * 4 + b / 16)
            let b1 := UInt8.ofNat ((b % 16) * 16 + c / 4)
            some [b0, b1]
      | _, _, _ => none
  else
    match base64Value? c0, base64Value? c1, base64Value? c2, base64Value? c3 with
    | some a, some b, some c, some d =>
        let b0 := UInt8.ofNat (a * 4 + b / 16)
        let b1 := UInt8.ofNat ((b % 16) * 16 + c / 4)
        let b2 := UInt8.ofNat ((c % 4) * 64 + d)
        some [b0, b1, b2]
    | _, _, _, _ => none

private def decodeCanonicalBase64 (s : String) : Option ByteArray :=
  let chars := s.toList
  if chars.isEmpty || chars.length % 4 != 0 then
    none
  else
    let rec go (cs : List Char) (acc : ByteArray) : Option ByteArray :=
      match cs with
      | [] => some acc
      | c0 :: c1 :: c2 :: c3 :: rest =>
          if (c0 == '=' || c1 == '=' || c2 == '=' || c3 == '=') && !rest.isEmpty then
            none
          else
            match decodeBase64Quantum c0 c1 c2 c3 with
            | some bytes => go rest (bytes.foldl (fun out b => out.push b) acc)
            | none => none
      | _ => none
    go chars ByteArray.empty

private structure ChunkEnvelope where
  chunkId : String
  index : Nat
  count : Nat
  byteLength : Nat
  payload : ByteArray

private def parseChunkId (o : JObject) : Except ChunkError String := do
  let j ← match o.get? "chunkId" with
    | some j => pure j
    | none => throw (.invalidMetadata "chunkId: missing field")
  match j with
  | .str s =>
      if s.isEmpty then
        throw (.invalidMetadata "chunkId: must not be empty")
      else if s.length > 128 then
        throw (.invalidMetadata s!"chunkId: length {s.length} exceeds 128 characters")
      else
        pure s
  | _ => throw (.invalidMetadata "chunkId: expected a string")

private def parseNonnegativeInt (o : JObject) (key : String) : Except ChunkError Nat := do
  let j ← match o.get? key with
    | some j => pure j
    | none => throw (.invalidMetadata s!"{key}: missing field")
  match j with
  | .num n =>
      match jsonNumberToNat? n with
      | some v => pure v
      | none => throw (.invalidMetadata s!"{key}: expected a nonnegative integer")
  | _ => throw (.invalidMetadata s!"{key}: expected a nonnegative integer")

private def parseChunkPayload (o : JObject) : Except ChunkError ByteArray := do
  let j ← match o.get? "data" with
    | some j => pure j
    | none => throw (.invalidData "data: missing field")
  match j with
  | .str s =>
      match decodeCanonicalBase64 s with
      | some bytes => pure bytes
      | none => throw (.invalidData "data: expected a nonempty canonical base64 string")
  | _ => throw (.invalidData "data: expected a string")

private def decodeChunkEnvelope (cap : Nat) (raw : Lean.Json) :
    Except ChunkError ChunkEnvelope := do
  let o ← match raw with
    | .obj o => pure o
    | _ => throw (.invalidMetadata "rpc_chunk envelope must be a JSON object")
  let chunkId ← parseChunkId o
  let index ← parseNonnegativeInt o "index"
  let count ← parseNonnegativeInt o "count"
  let byteLength ← parseNonnegativeInt o "byteLength"
  if index ≥ count then
    throw (.invalidMetadata s!"index {index} must be less than count {count}")
  if byteLength > cap then
    throw (.overCap byteLength cap)
  let payload ← parseChunkPayload o
  pure { chunkId, index, count, byteLength, payload }

private def checkPendingMatch (pending : PendingChunks) (chunk : ChunkEnvelope) :
    Except ChunkError Unit :=
  if pending.chunkId != chunk.chunkId then
    .error (.sequenceMismatch
      s!"chunkId mismatch: expected '{pending.chunkId}', received '{chunk.chunkId}'"
      pending.nextIndex chunk.index)
  else if pending.count != chunk.count then
    .error (.sequenceMismatch
      s!"count mismatch: expected {pending.count}, received {chunk.count}"
      pending.nextIndex chunk.index)
  else if pending.byteLength != chunk.byteLength then
    .error (.sequenceMismatch
      s!"byteLength mismatch: expected {pending.byteLength}, received {chunk.byteLength}"
      pending.nextIndex chunk.index)
  else if pending.nextIndex != chunk.index then
    .error (.sequenceMismatch
      s!"index mismatch: expected {pending.nextIndex}, received {chunk.index}"
      pending.nextIndex chunk.index)
  else
    .ok ()

/-- Concatenate decoded payloads once, in index order. `reversedChunks` is the pending
list stored newest-first. -/
private def concatChunks (reversedChunks : List ByteArray) : ByteArray :=
  reversedChunks.reverse.foldl
    (fun out chunk => chunk.copySlice 0 out out.size chunk.size false)
    ByteArray.empty

/-- Feed one parsed frame to the reassembler in stream order.

On success returns the observable `ChunkOutcome` and the next `ChunkAssembler`. On a
refusal returns `ChunkError`; the caller keeps the assembler it passed, so a refused
chunk does not advance the pending sequence. A sequence completes and returns the
assembler to idle; a fresh sequence may start immediately. -/
def pushChunk (assembler : ChunkAssembler) (frame : Frame) :
    Except ChunkError (ChunkOutcome × ChunkAssembler) :=
  match frame with
  | .rpc_chunk raw =>
      match decodeChunkEnvelope assembler.maxReassembledBytes raw with
      | .error err => .error err
      | .ok chunk =>
          let start : Except ChunkError PendingChunks :=
            match assembler.pending with
            | none =>
                if chunk.index != 0 then
                  .error (.sequenceMismatch
                    s!"index mismatch: expected 0, received {chunk.index}" 0 chunk.index)
                else
                  .ok {
                    chunkId := chunk.chunkId
                    count := chunk.count
                    byteLength := chunk.byteLength
                    nextIndex := 0
                    chunks := []
                    receivedBytes := 0
                  }
            | some pending =>
                match checkPendingMatch pending chunk with
                | .error err => .error err
                | .ok () => .ok pending
          match start with
          | .error err => .error err
          | .ok pending =>
              let received := pending.receivedBytes + chunk.payload.size
              if received > pending.byteLength then
                .error (.exceedsDeclared received pending.byteLength)
              else
                let updated := { pending with
                  nextIndex := pending.nextIndex + 1
                  chunks := chunk.payload :: pending.chunks
                  receivedBytes := received }
                if updated.nextIndex < updated.count then
                  .ok (.pending, { assembler with pending := some updated })
                else if received != updated.byteLength then
                  .error (.lengthMismatch received updated.byteLength)
                else
                  .ok (.complete (concatChunks updated.chunks),
                    { assembler with pending := none })
  | other =>
      match assembler.pending with
      | none => .ok (.passthrough other, assembler)
      | some pending =>
          .error (.sequenceInterrupted
            s!"sequence interrupted: chunkId '{pending.chunkId}' pending at index {pending.nextIndex} of {pending.count}")
