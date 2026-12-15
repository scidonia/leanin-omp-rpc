# Wire codec checks

The behavior checks under `tests/wire/` drive the public `decodeFrame` and `encodeFrame`
entry points of `OmpRpc.Wire` (re-exported by `OmpRpc`). They are deterministic, call no
network or model, and read hand-written sanitized fixtures from `tests/wire/fixtures/`.
`tests/wire/run.sh` builds the library and check executable and exits nonzero on any
mismatch.

### W1 — Round-trip census

- **Actor:** A protocol client exchanging one tier-1 frame with an omp server.
- **Boundary:** `encodeFrame` renders a `Frame` as one JSON line; `decodeFrame` reads that
  line back to a `Frame`.
- **Given:** A value for every tier-1 frame constructor — ready, response (every typed
  `ResponseData` shape), prompt_result, agent lifecycle events, every census command
  request, `rpc_chunk`, and the unknown-frame envelope — plus the tier-2 message frames
  (`message_start`, `message_update`, `message_end`), the `get_messages` and
  `get_messages_page` command requests and their response data (`getMessages` and
  `messagesPage`), v1-shaped and v2-shaped ready values, and a `set_event_filter`
  request/response pair.
- **When:** Each frame is encoded, its bytes are decoded under the default limit, and the
  decoded value is encoded again. Wire fixtures are decoded, re-encoded, and compared to
  their source JSON.
- **Then:** Every frame round-trips to the original value; the encoded line has no
  newline; distinct census frames encode to distinct lines; and in the
  ready/response/prompt-result family no encoded frame A decodes to a different frame B.
- **Why:** The codec preserves every typed value across one JSONL line without losing
  fields or confounding similar frames.

### W2 — Malformed JSON refusal

- **Actor:** A protocol client reading a corrupted JSONL line.
- **Boundary:** `decodeFrame` with the advertised limit.
- **Given:** `fixtures/malformed.jsonl`, a syntactically incomplete JSON object.
- **When:** The fixture's bytes are decoded; the same call simultaneously decodes
  `fixtures/ready.jsonl`.
- **Then:** The malformed fixture is refused with `WireError.malformedJson` carrying a
  nonempty detail, while the valid fixture is accepted (affirmative control for the same
  detector).
- **Why:** Broken JSON is reported as malformed input, not silently dropped or typed as a
  frame.

### W3 — Non-UTF-8 refusal

- **Actor:** A protocol client reading a line containing invalid bytes.
- **Boundary:** `decodeFrame` with the advertised limit.
- **Given:** `fixtures/invalid_utf8.jsonl`, a raw byte sequence with an invalid UTF-8 lead
  byte, and `fixtures/ready.jsonl` as the control.
- **When:** The invalid bytes are decoded, and the valid UTF-8 fixture is decoded by the
  same call shape.
- **Then:** The invalid bytes are refused with `WireError.invalidUtf8`, while the valid
  fixture decodes to its typed ready frame.
- **Why:** Non-UTF-8 input has its own typed refusal before JSON parsing is attempted.

### W4 — Oversized frame refusal

- **Actor:** A protocol client reading a line longer than the negotiated frame limit.
- **Boundary:** `decodeFrame limit bytes` with the limit passed by the caller.
- **Given:** `fixtures/ready.jsonl` (valid-shaped), `fixtures/garbage.jsonl`
  (unparseable), and a 2 MiB non-JSON byte sequence.
- **When:** A valid-shaped line is decoded with `limit = size - 1`; the garbage line is
  decoded below its size; the 2 MiB line is decoded under the default 1 MiB limit. Controls
  decode the same lines under raised limits.
- **Then:** Each over-limit input is refused with `WireError.frameTooLarge` carrying its
  observed size and the passed limit. The valid-shaped line decodes under the raised limit;
  the garbage lines reach JSON parsing (`malformedJson`) under a raised limit, never
  `frameTooLarge`. The default limit constant is 1048576, and a line exactly at the limit
  is accepted.
- **Why:** Length is checked first and deterministically, so an oversized garbage line
  refuses as too large rather than as malformed JSON.

### W5 — badFrameShape: known type with wrong fields

- **Actor:** A protocol client reading a frame whose `type` is known but whose payload is
  incomplete.
- **Boundary:** `decodeFrame` with the advertised limit.
- **Given:** `fixtures/bad_response_missing_success.jsonl`, a `response` frame without its
  required `success` member, and a valid `set_event_filter` fixture as control.
- **When:** The incomplete response is decoded, and the valid request is decoded by the
  same call shape.
- **Then:** The incomplete response is refused with `WireError.badFrameShape` carrying a
  nonempty detail; the valid request is accepted.
- **Why:** A known frame type does not decode with missing required fields.

### W6 — badFrameShape: missing type field

- **Actor:** A protocol client reading a JSON object that carries no frame discriminator.
- **Boundary:** `decodeFrame` with the advertised limit.
- **Given:** `fixtures/missing_type.jsonl`, a JSON object with no `type` member.
- **When:** The fixture's bytes are decoded.
- **Then:** It is refused with `WireError.badFrameShape` carrying a nonempty detail.
- **Why:** A frame without a type cannot be classified as a known or unknown frame.

### W7 — badFrameShape: response-side-only member in a request

- **Actor:** A protocol client receiving a `set_event_filter` request that carries
  `messageUpdates`.
- **Boundary:** `decodeFrame` with the advertised limit.
- **Given:** `fixtures/set_event_filter_rejected.jsonl` carrying
  `"messageUpdates":"delta"`, and `fixtures/set_event_filter_request.jsonl` as control.
- **When:** The request carrying `messageUpdates` is decoded, and the valid request is
  decoded by the same call shape.
- **Then:** The request with `messageUpdates` is refused with `WireError.badFrameShape`;
  the valid request decodes with its `events` member (null or a list).
- **Why:** `messageUpdates` is response-side only in the schema; request decoding enforces
  that boundary.

### W8 — Additivity: unknown type envelope

- **Actor:** A protocol client receiving a well-formed frame whose type is outside tier 1.
- **Boundary:** `decodeFrame` and `encodeFrame`.
- **Given:** `fixtures/unknown_frame.jsonl`, a `future_frame` frame outside both tier 1 and tier 2.
- **When:** Its bytes are decoded, then the decoded value is encoded.
- **Then:** It decodes to `Frame.unknown_frame` carrying the exact raw JSON object (never
  an error), and encoding that envelope preserves the raw JSON.
- **Why:** Newer protocol frames remain forward-compatible as raw envelopes that can widen
  later.

### W9 — Additivity: rpc_chunk envelope

- **Actor:** A protocol client receiving an oversized-frame chunk envelope.
- **Boundary:** `decodeFrame` and `encodeFrame`.
- **Given:** `fixtures/rpc_chunk.jsonl`, a synthetic `rpc_chunk` object.
- **When:** Its bytes are decoded, then the decoded value is encoded.
- **Then:** It decodes to `Frame.rpc_chunk` carrying the exact raw JSON object, and
  encoding that envelope preserves the raw JSON. No reassembly occurs in the codec.
- **Why:** Chunk envelopes are recognized and preserved for the reassembler without making
  the codec stateful.

### W10 — Ready-frame parsing and absent optional fields

- **Actor:** A protocol client reading the server's first frame.
- **Boundary:** `decodeFrame` with the advertised limit.
- **Given:** `fixtures/ready_absent.jsonl` (`{"type":"ready"}`),
  `fixtures/ready_v1.jsonl` (only `protocolVersion`), and `fixtures/ready.jsonl` (the live
  v2 shape with all fields).
- **When:** Each fixture is decoded.
- **Then:** Absent optional ready fields decode to `none`; in particular an absent
  `maxFrameBytes` stays `none` rather than being normalized inside the frame (the caller
  applies the 1 MiB default when deriving the effective decode limit). The v1 fixture
  yields `protocolVersion := some 1` and `none` for the other four; the live fixture
  yields all five values.
- **Why:** The ready frame preserves the difference between a server that sends no
  transport fields and one advertising explicit transport limits.
