# v2 chunk reassembly checks

The behavior checks under `tests/chunk/` drive the public `ChunkAssembler.new`,
`pushChunk`, `ChunkOutcome`, and `ChunkError` surface of `OmpRpc.Chunk`. They are
deterministic, call no network or model, use hand-written sanitized JSONL fixtures from
`tests/chunk/fixtures/`, and build programmatically varied envelopes in Lean from typed
field values. `tests/chunk/run.sh` builds the library and check executable and exits
nonzero on any mismatch.

## Decision record

Fields shared by scenarios C1–C8; each scenario's own section states its actor,
boundary, and observable outcome.

- **Reachability: `new surface` for each of C1–C8.** Base observation: at revision
  `7c56fe3209b94e8743b786ef8debb608f8086510`, the tree before `OmpRpc/Chunk.lean`
  existed, no chunk-reassembly boundary exists under any name — `OmpRpc/` contains only
  `Value.lean` and `Wire.lean`, and `rpc_chunk` reaches the codec only as a raw JSON
  envelope preserved verbatim (`Frame.rpc_chunk (raw : Lean.Json)`), with no reassembly
  code anywhere. Affirmative control for the same detector: wire scenario W9
  (`tests/wire/wire-contract.md ### W9`) shows the detector — what the codec does with
  an `rpc_chunk` frame — finding the existing envelope-preservation route while finding
  no reassembly behavior, so the absence claim is not a detector matching nothing. No
  staged cut produces these checks: each runs green against the current tree bytes.
- **Mock shape:** none required. Every scenario drives pure library functions
  (`ChunkAssembler.new`, `pushChunk`, `ChunkOutcome`, `ChunkError`) over hand-written
  sanitized JSONL fixtures from `tests/chunk/fixtures/` and envelopes built in Lean from
  typed field values. No scenario reaches a network, model, clock, or other external
  system; the only filesystem input is the suite's own fixtures.
- **Repository paths:** subject `OmpRpc/Chunk.lean`; check source
  `tests/chunk/ChunkCheck.lean`; fixtures `tests/chunk/fixtures/` (17 sanitized JSONL
  files); runner `tests/chunk/run.sh`; scenario sections `### C1`–`### C8` in this file.
- **Focused command (runs all of C1–C8 in one suite):** `nix develop "path:$PWD" -c
  bash tests/chunk/run.sh` from the worktree root; exits nonzero on any scenario's
  mismatch.

### C1 — Valid reassembly in index order and assembler reuse

- **Actor:** A protocol client reading a v2 server's `rpc_chunk` sequence after parsing
  each JSONL line into a `Frame`.
- **Boundary:** `ChunkAssembler.new`, `pushChunk` with `ChunkOutcome`, and
  `defaultMaxReassembledBytes`.
- **Given:** A fresh idle assembler with the default cap, a valid two-chunk sequence
  `valid_chunk0.jsonl` / `valid_chunk1.jsonl` whose decoded payloads are `"hello "` and
  `"world"` with declared `byteLength` 11, and `ready.jsonl` as a non-chunk frame.
- **When:** The ready frame is pushed while idle; then the two chunks are pushed in
  order; then the completed assembler is driven through the same sequence again.
- **Then:** The idle ready frame returns `passthrough` carrying the same frame and keeps
  the assembler idle. The first chunk yields `pending`; the second yields `complete`
  carrying the decoded bytes `"hello world"` in index order and returns the assembler to
  idle. Reusing that assembler for a fresh sequence yields the same bytes and idle state.
  `defaultMaxReassembledBytes` is 67108864 and a default assembler carries that cap.
- **Why:** Chunk payloads reassemble in index order into the original bytes, and the
  pure assembler returns to idle so a later sequence is accepted.

### C2 — Wrong chunkId and interleaved sequence

- **Actor:** A protocol client receiving a chunk from a different sequence while one
  sequence is pending.
- **Boundary:** `pushChunk` on a pending `ChunkAssembler`.
- **Given:** A pending sequence `seq-1` after `valid_chunk0.jsonl` (next expected index
  1), `interleaved_other.jsonl` carrying chunkId `seq-2` at index 0, and a chunk with
  chunkId `seq-2` at index 1.
- **When:** Each mismatched chunk is pushed to the pending assembler; then the matching
  `valid_chunk1.jsonl` is pushed to the same pending assembler.
- **Then:** Both mismatched chunks are refused with `ChunkError.sequenceMismatch` whose
  detail names `chunkId`. The matching control chunk is accepted and completes the
  sequence with `"hello world"` and an idle assembler.
- **Why:** A second sequence cannot interleave with a pending one, while the expected
  chunk continues to be accepted by the same call shape.

### C3 — Wrong index

- **Actor:** A protocol client receiving a chunk whose index does not match the
  sequence's next expected index.
- **Boundary:** `pushChunk` on an idle or pending `ChunkAssembler`.
- **Given:** A fresh assembler and a chunk starting at index 1; a three-chunk sequence
  with declared `byteLength` 9 whose first chunk `abc` is pending, followed by a skipped
  index 2 (`ghi`) and a repeated index 0 (`abc`); then the expected index 1 (`def`) and
  index 2 (`ghi`).
- **When:** The nonzero start, skipped, and repeated chunks are pushed; then the expected
  chunks are pushed in order.
- **Then:** Each wrong-index push is refused with `ChunkError.sequenceMismatch` carrying
  the expected and received index: nonzero start as expected 0 / received 1, skip as
  expected 1 / received 2, repeat as expected 1 / received 0. The detail names `index`.
  The expected-index control is accepted and completes with `"abcdefghi"` and an idle
  assembler.
- **Why:** Chunks must arrive with contiguous indices starting at 0, and the refusal
  names both indices of the mismatch.

### C4 — Wrong count or byteLength

- **Actor:** A protocol client receiving a chunk whose sequence metadata disagrees with
  the pending sequence.
- **Boundary:** `pushChunk` on a pending `ChunkAssembler`.
- **Given:** A pending `seq-1` sequence from `valid_chunk0.jsonl` (count 2, byteLength
  11), a chunk with count 3, a chunk with byteLength 12, and the matching
  `valid_chunk1.jsonl`.
- **When:** The count-mismatched chunk and the byteLength-mismatched chunk are pushed to
  the pending assembler; then the matching chunk is pushed.
- **Then:** The wrong-count chunk is refused with `ChunkError.sequenceMismatch` whose
  detail names `count`; the wrong-byteLength chunk is refused with
  `ChunkError.sequenceMismatch` whose detail names `byteLength`. The matching control is
  accepted and completes with `"hello world"` and an idle assembler.
- **Why:** A sequence's count and declared length are fixed by its first chunk, and a
  disagreeing chunk cannot join it.

### C5 — Interrupted sequence

- **Actor:** A protocol client receiving a non-chunk frame while a chunk sequence is
  pending.
- **Boundary:** `pushChunk` on an idle and on a pending `ChunkAssembler`.
- **Given:** `ready.jsonl` as a non-chunk `ready` frame, a fresh idle assembler, and a
  pending assembler after `valid_chunk0.jsonl`.
- **When:** The ready frame is pushed while idle (control); then the same ready frame is
  pushed while the sequence is pending; then the matching `valid_chunk1.jsonl` is pushed
  to the pending assembler.
- **Then:** While idle the frame returns `passthrough` carrying the same frame and keeps
  the assembler idle. While pending it is refused with
  `ChunkError.sequenceInterrupted` carrying a nonempty detail. The pending sequence still
  completes with the matching chunk.
- **Why:** A non-chunk frame cannot split a pending sequence, and the same detector lets
  an idle non-chunk frame through untouched.

### C6 — Reassembly cap

- **Actor:** A protocol client applying the server-advertised reassembly cap to a chunk
  envelope.
- **Boundary:** `ChunkAssembler.new` with a caller-supplied cap and `pushChunk`.
- **Given:** A default assembler (cap 67108864), a chunk declaring `byteLength`
  67108865, a chunk declaring that length with invalid base64 data, and a reduced
  assembler with cap 16 driven by a chunk declaring 17 bytes and by a two-chunk sequence
  declaring exactly 16 bytes with payloads totaling 16 bytes.
- **When:** Each over-cap chunk is pushed; then the exactly-at-cap sequence is pushed in
  order.
- **Then:** Each over-cap chunk is refused with `ChunkError.overCap` carrying the
  declared length and the cap (67108865 and 67108864; 17 and 16), including the invalid
  data case, showing the cap check precedes payload decoding. The at-cap control is
  accepted and completes with the 16 decoded bytes and an idle assembler.
- **Why:** A declared length above the advertised cap is refused before any payload is
  accepted, while a sequence declared exactly at the cap is accepted.

### C7 — Envelope sanity

- **Actor:** A protocol client receiving a malformed `rpc_chunk` envelope.
- **Boundary:** `pushChunk` with `ChunkError.invalidMetadata` and
  `ChunkError.invalidData`.
- **Given:** A fresh assembler, hand-written fixtures covering empty and non-string
  `chunkId`; non-integer, negative, and missing numeric fields; `index ≥ count`; bad
  base64 alphabet, wrong padding, non-canonical padded base64, empty or non-string
  `data`; Lean-built missing-field, non-object, overlong and 128-character `chunkId`,
  base64 padding outside the final quantum (mid-sequence and in both quanta), and
  further malformed base64 variants (one-character quantum, all padding, padding in
  the middle, non-canonical one-padding); and valid-chunk controls including
  `envelope_valid.jsonl`, canonical two-padding and one-padding base64, a
  multi-quantum canonical one-padding payload completing with its decoded bytes, and a
  128-character `chunkId`.
- **When:** Each malformed envelope is pushed to a fresh assembler; each valid control is
  pushed to a fresh assembler.
- **Then:** Malformed metadata is refused with `ChunkError.invalidMetadata` and a
  nonempty detail; malformed `data` is refused with `ChunkError.invalidData` and a
  nonempty detail, including padding outside the final base64 quantum. Each valid
  control is accepted by the same detectors: controls that do not complete their
  sequence are accepted as `pending`, and the multi-quantum one-padding control
  completes the sequence with its decoded bytes (`ABCD`) and returns the assembler to
  idle.
- **Why:** The envelope shape and canonical base64 encoding are validated before a
  payload enters a sequence, with controls showing the detectors accept valid chunks.

### C8 — Length accounting

- **Actor:** A protocol client receiving chunks whose decoded payload sizes disagree
  with the declared `byteLength`.
- **Boundary:** `pushChunk` with `ChunkError.exceedsDeclared` and
  `ChunkError.lengthMismatch`.
- **Given:** A fresh assembler; a three-chunk sequence declared `byteLength` 5 whose
  first chunk is 3 bytes and second chunk is 3 bytes (6 total); a first chunk of 3 bytes
  declared `byteLength` 2; a two-chunk sequence declared `byteLength` 4 whose chunks are
  3 bytes each; a two-chunk sequence declared `byteLength` 5 whose chunks are 3 and 1
  bytes; and an exact-match two-chunk sequence declared `byteLength` 4 with 2-byte
  payloads.
- **When:** Each mismatched sequence is pushed up to the offending chunk; the exact
  sequence is pushed in order.
- **Then:** Accumulated bytes above the declared length are refused with
  `ChunkError.exceedsDeclared` carrying received and declared sizes (6 and 5; 3 and 2;
  6 and 4). Delivering all count chunks below the declared length is refused with
  `ChunkError.lengthMismatch` carrying received 4 and declared 5. The exact-match control
  completes with the four decoded bytes and an idle assembler.
- **Why:** Accumulated decoded bytes are bounded by the declared length and must match
  it at the final chunk, while an exact match completes normally.
