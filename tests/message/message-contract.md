# Message codec checks

The behavior checks under `tests/message/` drive the public `decodeFrame` and
`encodeFrame` entry points of `OmpRpc.Wire` and the pure `AssistantMessageAccumulator`
of `OmpRpc.Message`. They are deterministic, call no network or model, and read
hand-written sanitized fixtures from `tests/message/fixtures/`. `tests/message/run.sh`
builds the library and check executable and exits nonzero on any mismatch.

### M1 — Content blocks decode and round-trip

- **Actor:** A protocol client reading `agent_end` frames whose messages carry
  conversation content.
- **Boundary:** `decodeFrame` and `encodeFrame` over two `agent_end` frames with typed
  `AgentMessage` values.
- **Given:** `fixtures/content_blocks.jsonl`, an `agent_end` frame whose `messages`
  list holds three messages: a `user` message whose content blocks are `text`, `image`
  (with `detail` set to `auto`) and `audio` (with `format` set to `wav`); an `assistant`
  message carrying all seven `AssistantContent` variants (`text`, `thinking`,
  `redactedThinking`, `fallback`, `anthropicServerTool`, `image`, and `toolCall` with
  JSON `arguments`); and a `toolResult` message carrying a text content block and its
  tool-call fields. `fixtures/message_roles.jsonl`, an `agent_end` frame whose
  `messages` list carries all eleven `AgentMessage` roles — `user`, `developer`,
  `assistant`, `toolResult`, `bashExecution`, `pythonExecution`, `custom` (plain-text
  content, `display` true), `hookMessage` (plain-text content, `display` true),
  `branchSummary`, `compactionSummary`, and `fileMention` (files with `path` and
  `content`); the `user`, `developer`, `custom`, and `hookMessage` messages carry the
  plain-text `MessageContent` form (`"content":"plain text"`).
- **When:** Each fixture line is decoded with `decodeFrame defaultMaxFrameBytes`; each
  decoded frame is encoded with `encodeFrame` and the encoded bytes are decoded again.
- **Then:** Each first decode succeeds and yields its expected `Frame.agent_end`
  constructed from the named typed messages, and each decode after re-encoding equals
  that same expected frame.
- **Why:** Content blocks and every message role decode to typed values and keep their
  fields across a JSONL encode-decode round-trip.

### M2 — Fragmented delta reassembly

- **Actor:** A protocol client consuming a scripted message stream of `message_start`,
  `message_update`, and `message_end` frames.
- **Boundary:** `decodeFrame` and `encodeFrame` on each stream line, and
  `AssistantMessageAccumulator.apply` and `AssistantMessageAccumulator.assemble?` over
  decoded events keyed by `messageId`.
- **Given:** `fixtures/stream.jsonl`, 13 frames sharing `messageId` `msg-1`: one
  `message_start`; eleven `message_update` frames (`text_start`, two `text_delta`
  frames splitting `hello world`, `text_end`, `thinking_start`, two `thinking_delta`
  frames, `thinking_end`, `toolcall_start`, `toolcall_delta`, and `toolcall_end`); and
  one `message_end` delivering the final assistant message.
- **When:** Each line is decoded, re-encoded, and decoded again; the `message_update`
  events are applied in order to a fresh `AssistantMessageAccumulator` under their
  `messageId`; and at `message_end` the accumulator is assembled under the delivered
  `messageId` and compared with the delivered assistant message.
- **Then:** Every line decodes as a typed frame and its encode-decode round-trip is
  equal to the original decoded frame; the stream has 13 frames, one `message_start`,
  one `message_end`, the shared `messageId` `msg-1`, and two `text_delta` frames; the
  assembled `AssistantMessage` equals the `message_end`-delivered assistant message and
  equals the expected final message (text `hello world` with signature `sig-text`,
  thinking `reason` with signature `sig-thinking`, item id `item-1` and narration
  `true`, and tool call `call1` named `bash` with JSON arguments
  `{"command":"ls"}`, with usage input `10`, output `20`, cache read `0`, cache write
  `0`, total tokens `30`, cost input `0.25`, output `0.5`, cache read `0.0`, cache
  write `0.0` and total `0.75`, stop reason `toolUse`, and timestamp `10`).
- **Why:** Message deltas split across frames reassemble to the delivered message with
  every typed field preserved.

### M3 — get_messages payload decodes typed

- **Actor:** A protocol client reading a `response` frame for `get_messages`.
- **Boundary:** `decodeFrame` and `encodeFrame` response-data dispatch for the
  `get_messages` command.
- **Given:** `fixtures/get_messages_response.jsonl`, a `response` frame with id
  `m1`, command `get_messages`, success `true`, and a `data.messages` list containing
  the user, assistant, and tool-result messages of M1's content plus a `developer`
  message with plain-text content `plain text`.
- **When:** The fixture line is decoded with `decodeFrame defaultMaxFrameBytes`; the
  decoded frame is encoded with `encodeFrame` and the encoded bytes are decoded again.
- **Then:** The first decode succeeds and yields a `Frame.response` with id `m1`,
  command `get_messages`, success `true`, and data
  `ResponseData.getMessages` carrying the four typed `AgentMessage` values, including
  the developer message's plain-text `MessageContent`, with no error or code; the
  decode after re-encoding equals that same expected frame. The `get_messages_page`
  response round-trip and the `get_messages`/`get_messages_page` request frames are
  pinned by the wire area's census check.
- **Why:** `get_messages` payloads decode to typed messages rather than raw JSON and
  round-trip.

### M4 — Strict discriminator refusals with affirmative controls

- **Actor:** A protocol client reading a frame carrying an unrecognized role,
  content-block type, or assistant-event type.
- **Boundary:** `decodeFrame defaultMaxFrameBytes`.
- **Given:** Three JSON lines: a `message_end` whose message has role `futureRole`; a
  `message_end` whose user message has a content block of type `futureBlock`; and a
  `message_update` whose message is a valid assistant message and whose
  `assistantMessageEvent` has type `future_delta` with a valid assistant `partial`;
  plus the valid fixtures read by M1–M3.
- **When:** Each of the three lines is decoded with `decodeFrame defaultMaxFrameBytes`;
  in the same run the valid fixtures are decoded and round-tripped through the same
  call shape.
- **Then:** Each of the three lines is refused with `WireError.badFrameShape` carrying
  a nonempty detail that names its discriminator: `role` for the unknown role,
  `content block type` for the unknown block type, and `AssistantMessageEvent` for the
  unknown event type. The same-run valid fixtures decode and round-trip through the
  same call shape, so the refusals are not a detector matching nothing.
- **Why:** Unrecognized discriminator values inside a known frame are refused with a
  typed shape error instead of decoding as another variant.

### M5 — Engine reduction of a fragmented message stream

- **Actor:** The session engine consuming a scripted message frame stream.
- **Boundary:** `Engine.step` over the decoded frames of `fixtures/stream.jsonl`,
  starting from `EngineState.new`, plus orphan `message_end` and `message_update`
  frames stepped from fresh states.
- **Given:** `fixtures/stream.jsonl`, the 13-frame sequence sharing `messageId` `msg-1`
  (one `message_start`, eleven `message_update` frames including two `text_delta`
  fragments, and one `message_end` delivering the final assistant message); an orphan
  `message_end` whose message is the expected final assistant message and whose
  `messageId` is `orphan`; and an orphan `message_update` whose `message` and event
  `partial` are the expected final assistant message, carrying a `text_delta` at
  content index `0` with delta `x` and no `messageId`.
- **When:** Each line of `fixtures/stream.jsonl` is decoded with
  `decodeFrame defaultMaxFrameBytes` and passed in order to `Engine.step` from
  `EngineState.new`, collecting each step's outcomes and replies and the engine state;
  then the orphan `message_end` is stepped from a fresh `EngineState.new`, and the
  orphan `message_update` is stepped from another fresh `EngineState.new`.
- **Then:** Every stream frame decodes and every `Engine.step` succeeds, consuming all
  13 frames; no stream step emits a reply; after the `message_end` step the in-flight
  assembly queried under the frame's `messageId` is absent, and after the stream the
  state equals `EngineState.new`; the collected outcomes are exactly one
  `EngineOutcome.messageDelta` for each of the stream's eleven `message_update` frames,
  in order, each carrying that frame's `messageId` and typed `AssistantMessageEvent`,
  followed by one `EngineOutcome.messageDelivered` whose `messageId` and message equal
  the `message_end` frame's; the delivered message equals the typed expected assistant
  message (text `hello world` with signature `sig-text`, thinking `reason` with
  signature `sig-thinking`, item id `item-1` and narration `true`, and tool call
  `call1` named `bash` with JSON arguments `{"command":"ls"}`, with usage input `10`,
  output `20`, cache read `0`, cache write `0`, total tokens `30`, cost input `0.25`,
  output `0.5`, cache read `0.0`, cache write `0.0` and total `0.75`, stop reason
  `toolUse`, and timestamp `10`), and separately equals the pure
  `AssistantMessageAccumulator` assembly of the stream's `message_update` events keyed
  by their `messageId`; the orphan `message_end` produces no outcomes and no replies
  and leaves the state equal to `EngineState.new`; the orphan `message_update` produces
  exactly one `EngineOutcome.messageDelta` carrying `messageId` `none` and its typed
  `text_delta` event (content index `0`, delta `x`, the expected final assistant
  message as `partial`), no replies, and its seeded assembly is present under `none`.
  No reassembly-mismatch observation is emitted on this conforming stream;
  `fixtures/stream_divergent.jsonl` (M6) is the same-run affirmative control for that
  detector.
- **Why:** The engine reduces a fragmented `message_start`/`message_update`/
  `message_end` stream to one delivered message, passes each `message_update`'s typed
  event through as a raw delta outcome, drops the in-flight assembly at `message_end`,
  and handles orphan assistant end and update frames without emitting spurious outcomes
  or leaving state behind. A `toolResult` end needs no assembly; the engine area's
  EN29–EN31 pin its delivery.

### M6 — Reassembly divergence is observed, not silent

- **Actor:** The session engine consuming a scripted message frame stream whose delta
  accumulation diverges from the end frame.
- **Boundary:** `Engine.step` over the decoded frames of
  `fixtures/stream_divergent.jsonl`, starting from `EngineState.new`.
- **Given:** `fixtures/stream_divergent.jsonl`, 13 frames identical to
  `fixtures/stream.jsonl` except that the final `message_end` frame's assistant message
  carries text `goodbye world` with signature `sig-text` where the deltas accumulate
  `hello world`; messageId `msg-1`, every delta and partial, and all other frames are
  unchanged.
- **When:** Each line of `fixtures/stream_divergent.jsonl` is decoded with
  `decodeFrame defaultMaxFrameBytes` and passed in order to `Engine.step` from
  `EngineState.new`, collecting each step's outcomes, replies and the engine state.
- **Then:** Every stream frame decodes and every `Engine.step` succeeds, consuming all
  13 frames; no stream step emits a reply; after the stream the state equals
  `EngineState.new`. The collected outcomes are exactly one
  `EngineOutcome.messageDelta` for each of the stream's eleven `message_update` frames,
  in order, each carrying that frame's `messageId` and typed `AssistantMessageEvent`,
  followed by
  `[EngineOutcome.messageDelivered frameMessageId frameMessage, EngineOutcome.messageMismatch frameMessageId assembled]`,
  where `frameMessageId` and `frameMessage` are the `message_end` frame's own
  `messageId` and message (the authoritative `goodbye world` assistant message), and
  `assembled` is the pure `AssistantMessageAccumulator` assembly of the stream's
  `message_update` events keyed by their `messageId`. That assembled value equals the
  expected `hello world` assistant message (text `hello world` with signature
  `sig-text`, thinking `reason` with signature `sig-thinking`, item id `item-1` and
  narration `true`, and tool call `call1` named `bash` with JSON arguments
  `{"command":"ls"}`, with usage input `10`, output `20`, cache read `0`, cache write
  `0`, total tokens `30`, cost input `0.25`, output `0.5`, cache read `0.0`, cache
  write `0.0` and total `0.75`, stop reason `toolUse`, and timestamp `10`), asserted as
  its own check; the mismatch outcome's assembled value equals that assembly and its
  `messageId` equals the frame's. No step is refused, no reply is emitted, and the
  state returns to fresh.
- **Why:** A stream whose delta accumulation diverges from the end frame is observed at
  the engine boundary rather than silently delivering the frame payload and discarding
  the assembly.
