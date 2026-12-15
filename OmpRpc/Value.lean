import Lean.Data.Json
import OmpRpc.Message

/-!
# Tier-1 protocol values

Pure data values for the omp session RPC protocol's tier 1: session-out frame kinds,
the typed protocol commands, and their response payloads. Field shapes follow the wire
schema sections `frameDefs2`, `eventDefs2`, `rpcCommands2`, `stateDefs2`, `modelDefs2`,
and `messageDefs2`.

The schema's `string` maps to `String`, `boolean` to `Bool`, `number` to `Float`,
`number.integer` to `Int`, and arrays to `List`. Fields marked optional (`?`) are
`Option`; fields with an absent-as default (`absentAs2`) carry the default value's type,
with the codec supplying the missing-field default on decode and omitting a field equal
to that default on encode. Conversation content values live in `OmpRpc.Message`, which
this module imports: `agent_end`, `turn_end`, and the `message_start`/`message_update`/
`message_end` frames carry typed message values. Responses outside the tier-1 command
set stay raw `Lean.Json`.
-/

/-! ## Modes and state enums -/

/-- How queued steering or follow-up messages are delivered (`stateDefs2`). -/
inductive QueueMode where
  | all
  | oneAtATime
  deriving BEq, DecidableEq, Inhabited

/-- How steering interrupts a running tool (`stateDefs2`). -/
inductive InterruptMode where
  | immediate
  | wait
  deriving BEq, DecidableEq, Inhabited

/-- Where a prompt submitted while streaming is placed (`stateDefs2`). -/
inductive StreamingBehavior where
  | steer
  | followUp
  deriving BEq, DecidableEq, Inhabited

/-- Which queue `remove_queued_message` targets (`stateDefs2`). -/
inductive QueuedMessageQueue where
  | steering
  | followUp
  deriving BEq, DecidableEq, Inhabited

/-- Session cache-warming override (`stateDefs2`, `rpcCommands2`). -/
inductive CacheWarmingMode where
  | off
  | streaming
  | idle
  deriving BEq, DecidableEq, Inhabited

/-- Lifecycle status of one todo item (`stateDefs2`). -/
inductive TodoStatus where
  | pending
  | inProgress
  | completed
  | abandoned
  deriving BEq, DecidableEq, Inhabited

/-- Lifecycle status of a tracked goal (`stateDefs2`). -/
inductive GoalStatus where
  | active
  | paused
  | budgetLimited
  | complete
  | dropped
  deriving BEq, DecidableEq, Inhabited

/-- Goal-mode phase carried by `SessionState.goal` (`stateDefs2`). -/
inductive GoalMode where
  | active
  | exiting
  deriving BEq, DecidableEq, Inhabited

/-- Why goal mode is exiting (`stateDefs2`). -/
inductive GoalModeReason where
  | completed
  deriving BEq, DecidableEq, Inhabited

/-- Where `/slow` lives for the active model (`stateDefs2`). -/
inductive SlowModeScope where
  | session
  | global
  deriving BEq, DecidableEq, Inhabited

/-- Operation of the `goal` command (`stateDefs2`). -/
inductive GoalOp where
  | get
  | create
  | resume
  | pause
  | drop
  deriving BEq, DecidableEq, Inhabited

/-- Projection of session event types (`stateDefs2`). `delta` replaces the accumulated
snapshots with the block a start/end event touches. -/
inductive MessageUpdates where
  | full
  | delta
  deriving BEq, DecidableEq, Inhabited

/-- Which subagent frames are forwarded (`stateDefs2`). -/
inductive SubagentSubscriptionLevel where
  | off
  | progress
  | events
  deriving BEq, DecidableEq, Inhabited

/-- Where a subagent definition came from (`stateDefs2`). -/
inductive AgentSource where
  | bundled
  | user
  | project
  deriving BEq, DecidableEq, Inhabited

/-- Lifecycle status of a listed subagent (`stateDefs2`). -/
inductive SubagentStatus where
  | pending
  | running
  | completed
  | failed
  | aborted
  deriving BEq, DecidableEq, Inhabited

/-! ## Model and thinking types -/

/-- A model's thinking effort (`modelDefs2`; omp's `THINKING_EFFORTS2` values). -/
inductive Effort where
  | minimal
  | low
  | medium
  | high
  | xhigh
  | max
  | persistent
  deriving BEq, DecidableEq, Inhabited

/-- A thinking selector; `inherit` defers to a higher-level selector (`modelDefs2`). -/
inductive ThinkingLevel where
  | inherit
  | off
  | effort (level : Effort)
  deriving BEq, DecidableEq, Inhabited

/-- A user-configured thinking selector, including `auto` (`modelDefs2`). -/
inductive ConfiguredThinkingLevel where
  | auto
  | inherit
  | off
  | effort (level : Effort)
  deriving BEq, DecidableEq, Inhabited

/-- Per-million-token USD rates of a model (`modelDefs2`). -/
structure ModelCost where
  input : Float
  output : Float
  cacheRead : Float
  cacheWrite : Float
  deriving BEq, Inhabited

/-- A model's thinking configuration (`modelDefs2`). -/
structure ThinkingConfig where
  mode : String
  efforts : List Effort
  defaultLevel : Option Effort
  effortMap : Option (List (String × String))
  supportsDisplay : Option Bool
  prefixBinding : Option Bool
  effortRouting : Option (List (String × String))
  effortBudgets : Option (List (String × Float))
  suppressWhenOff : Option Bool
  requiresEffort : Option Bool
  deriving BEq, Inhabited

/-- The client-relevant subset of a model record (`modelDefs2`, `stateDefs2`). -/
structure ModelInfo where
  id : String
  name : String
  api : String
  provider : String
  baseUrl : String
  reasoning : Bool
  input : List String
  cost : ModelCost
  contextWindow : Option Int
  maxTokens : Option Int
  headers : Option (List (String × String))
  premiumMultiplier : Option Float
  preferWebsockets : Option Bool
  contextPromotionTarget : Option String
  priority : Option Int
  thinking : Option ThinkingConfig
  compat : Option Lean.Json
  deriving BEq, Inhabited

/-- Result of `cycle_model` when a model was selected (`modelDefs2`,
`rpcCommands2`). The command's result is nullable and modelled as
`Option ModelCycleResult`. -/
structure ModelCycleResult where
  model : ModelInfo
  thinkingLevel : Option ThinkingLevel
  isScoped : Bool
  deriving BEq, Inhabited

/-- A role a model holds, as model-picker rows chip it (`modelDefs2`). -/
structure ModelPickerRole where
  role : String
  label : String
  auto : Option Bool
  deriving BEq, Inhabited

/-- One row of omp's session model picker (`modelDefs2`). -/
structure ModelPickerRow where
  provider : String
  id : String
  name : String
  role : Option String
  roles : Option (List ModelPickerRole)
  thinking : Option (List ConfiguredThinkingLevel)
  thinkingLevel : Option ConfiguredThinkingLevel
  overContext : Option Bool
  current : Option Bool
  deriving BEq, Inhabited

/-- Result of `get_model_picker` (`modelDefs2`, `rpcCommands2`). -/
structure ModelPickerResult where
  rows : List ModelPickerRow
  recent : Int
  total : Int
  deriving BEq, Inhabited

/-! ## Session state types -/

/-- One todo item in a phase (`stateDefs2`). -/
structure TodoItem where
  content : String
  status : TodoStatus
  details : Option String
  notes : Option (List String)
  deriving BEq, Inhabited

/-- One named todo phase of the session (`stateDefs2`). -/
structure TodoPhase where
  name : String
  tasks : List TodoItem
  deriving BEq, Inhabited

/-- Token and percentage context usage of the active model (`stateDefs2`). -/
structure ContextUsage where
  tokens : Int
  contextWindow : Int
  percent : Float
  deriving BEq, Inhabited

/-- Displayable queue-chip state of pending user-authored messages
(`stateDefs2`). `liveSteered` is the leading `steering` entries the agent already took;
`remove_queued_message` cannot reach them. Its absent-as default is `0`. -/
structure QueuedMessagesState where
  steering : List String
  followUp : List String
  liveSteered : Int
  deriving BEq, Inhabited

/-- A host-owned tool descriptor listed in a session dump (`stateDefs2`). -/
structure ToolDescriptor where
  name : String
  description : String
  parameters : Option Lean.Json
  examples : Option (List Lean.Json)
  deriving BEq, Inhabited

/-- A tracked goal: its objective, lifecycle status, and resource accounting
(`stateDefs2`). -/
structure Goal where
  id : String
  objective : String
  status : GoalStatus
  tokenBudget : Option Int
  tokensUsed : Int
  timeUsedSeconds : Float
  createdAt : Int
  updatedAt : Int
  deriving BEq, Inhabited

/-- Session goal mode (`stateDefs2`). `mode` is `exiting` while a completed goal
unwinds. -/
structure GoalModeState where
  enabled : Bool
  mode : GoalMode
  reason : Option GoalModeReason
  goal : Goal
  deriving BEq, Inhabited

/-- Result of the `goal` command (`stateDefs2`). Both members are nullable
(`Goal | null`, `GoalModeState | null`), not optional: a present JSON `null` is
distinct from an absent member. Both are null when the session has no goal. -/
structure GoalResult where
  goal : Option Goal
  state : Option GoalModeState
  deriving BEq, Inhabited

/-- Provider-neutral state of an account past its usage limit, discriminated on the
wire by `stage` (`stateDefs2`). -/
inductive UsageLimitState where
  /-- Requests are served on the provider's low-priority (slow) lane (`stage:
  "low_priority"`). -/
  | lowPriority (resetsAtSec : Float) (allowanceLeftPercent : Option Int)
  /-- Requests run on a short wrap-up allowance past the limit (`stage: "wrap_up"`). -/
  | wrapUp (resetsAtSec : Option Float) (extraUsage : Bool)
  deriving BEq, Inhabited

/-- Snapshot of the session state returned by `get_state` (`stateDefs2`). The
absent-as fields carry their schema defaults here: booleans default to `false`, the
mode fields to `oneAtATime` and `immediate`, counts to `0`, list fields to `[]`, and
`queuedMessages` to empty queues with `liveSteered := 0`. `tokensPerSecond` and `goal`
are nullable and default to `none`. -/
structure SessionState where
  model : Option ModelInfo
  thinkingLevel : Option ThinkingLevel
  configuredThinkingLevel : Option ConfiguredThinkingLevel
  thinkingLevels : Option (List ConfiguredThinkingLevel)
  isStreaming : Bool
  isCompacting : Bool
  steeringMode : QueueMode
  followUpMode : QueueMode
  interruptMode : InterruptMode
  continueShortcuts : Option (List String)
  sessionFile : Option String
  sessionId : String
  sessionName : Option String
  autoCompactionEnabled : Bool
  fastModeEnabled : Bool
  fastModeActive : Bool
  slowModeSupported : Bool
  slowModeEnabled : Bool
  slowModeScope : Option SlowModeScope
  usageLimit : Option UsageLimitState
  tokensPerSecond : Option Float
  messageCount : Int
  queuedMessageCount : Int
  hasPendingAsyncWork : Bool
  isSettled : Bool
  queuedMessages : QueuedMessagesState
  todoPhases : List TodoPhase
  systemPrompt : List String
  dumpTools : List ToolDescriptor
  contextUsage : Option ContextUsage
  goal : Option GoalModeState
  deriving BEq, Inhabited

/-! ## Session statistics types -/

/-- Token usage of a session (`stateDefs2`). `reasoning` has absent-as default `0`. -/
structure TokenUsage where
  input : Int
  output : Int
  reasoning : Int
  cacheRead : Int
  cacheWrite : Int
  total : Int
  deriving BEq, Inhabited

/-- Credit cost accounting of a session (`stateDefs2`). -/
structure SessionCredits where
  cost : Float
  committedCost : Float
  acuCost : Float
  deriving BEq, Inhabited

/-- Server-reported AI credit charge of a session (`stateDefs2`). `unknownCalls`
counts calls whose billing frame never arrived; positive makes `nano` a lower bound. -/
structure SessionAiu where
  nano : Float
  unknownCalls : Int
  deriving BEq, Inhabited

/-- Session statistics returned by `get_session_stats` (`stateDefs2`). -/
structure SessionStats where
  sessionFile : Option String
  sessionId : String
  userMessages : Int
  assistantMessages : Int
  toolCalls : Int
  toolResults : Int
  totalMessages : Int
  tokens : TokenUsage
  premiumRequests : Float
  cost : Float
  credits : Option SessionCredits
  tokensMissingCalls : Option Int
  aiu : Option SessionAiu
  routedModels : Option (List (String × Float))
  editRejections : Option (List (String × Int))
  contextUsage : Option ContextUsage
  deriving BEq, Inhabited

/-! ## Slash command types -/

/-- Source category of a slash command (`stateDefs2`). -/
inductive SlashCommandSource where
  | builtin
  | skill
  | extension
  | custom
  | mcpPrompt
  | file
  deriving BEq, DecidableEq, Inhabited

/-- Input hint of a slash command (`stateDefs2`). -/
structure SlashCommandInput where
  hint : Option String
  deriving BEq, Inhabited

/-- One subcommand of a slash command (`stateDefs2`). -/
structure SlashSubcommand where
  name : String
  description : Option String
  usage : Option String
  deriving BEq, Inhabited

/-- One slash-command catalog entry (`stateDefs2`). -/
structure AvailableSlashCommand where
  name : String
  aliases : Option (List String)
  description : Option String
  input : Option SlashCommandInput
  subcommands : Option (List SlashSubcommand)
  source : SlashCommandSource
  deriving BEq, Inhabited

/-! ## Host bridge definition types -/

/-- When a host-owned tool is loaded (`frameDefs2`). -/
inductive ToolLoadMode where
  | essential
  | discoverable
  deriving BEq, DecidableEq, Inhabited

/-- A host-owned tool the server may call back into (`frameDefs2`). -/
structure HostToolDefinition where
  name : String
  label : Option String
  description : String
  parameters : Lean.Json
  hidden : Option Bool
  loadMode : Option ToolLoadMode
  readsSkillUris : Option Bool
  deriving BEq, Inhabited

/-- A host-owned URI scheme the server may call back into (`frameDefs2`). -/
structure HostUriSchemeDefinition where
  scheme : String
  description : Option String
  writable : Option Bool
  immutable : Option Bool
  deriving BEq, Inhabited

/-! ## Shell and subagent result types -/

/-- A background shell job published by `bash` (`stateDefs2`). -/
structure PublishedShellJob where
  id : String
  token : Int
  label : String
  pid : Option Int
  deadlineAt : Option Float
  observeOnly : Bool
  streams : Bool
  deriving BEq, Inhabited

/-- What a forked shell command carried back into the session's shell (`stateDefs2`). -/
structure ShellForkOutcome where
  carried : Bool
  jobs : Bool
  deriving BEq, Inhabited

/-- Inclusive line range numbered as in a shell-output artifact (`stateDefs2`). -/
structure LineRange where
  first : Int
  last : Int
  deriving BEq, Inhabited

/-- Result of `bash` (`stateDefs2`). The `images` field reuses the attachment
`ImageContent` shape. -/
structure BashResult where
  backgroundJobs : Option (List PublishedShellJob)
  output : String
  exitCode : Option Int
  cancelled : Bool
  timedOut : Option Bool
  outputIncomplete : Option Bool
  truncated : Bool
  totalLines : Int
  totalBytes : Int
  outputLines : Int
  outputBytes : Int
  artifactId : Option String
  artifactElidedBytes : Option Int
  elidedBytes : Option Int
  elidedLines : Option Int
  columnDroppedBytes : Option Int
  columnTruncatedLines : Option Int
  columnTruncatedRange : Option LineRange
  columnMax : Option Int
  artifactError : Option Lean.Json
  minimized : Option Lean.Json
  workingDir : Option String
  movedCwd : Option Bool
  errexit : Option Bool
  exited : Option Bool
  images : Option (List ImageContent)
  trace : Option Lean.Json
  fork : Option ShellForkOutcome
  deriving BEq, Inhabited

/-- Snapshot of one subagent listed by `get_subagents` (`stateDefs2`). -/
structure SubagentSnapshot where
  id : String
  index : Int
  agent : String
  agentSource : AgentSource
  description : Option String
  status : SubagentStatus
  task : Option String
  assignment : Option String
  sessionFile : Option String
  lastUpdate : Int
  progress : Option Lean.Json
  parentToolCallId : Option String
  deriving BEq, Inhabited

/-! ## Response result types -/

/-- One page of transcript messages returned by `get_messages_page` (`stateDefs2`).
`nextCursor` is absent on the last page. -/
structure MessagesPage where
  messages : List AgentMessage
  totalMessages : Int
  nextCursor : Option String
  deriving BEq, Inhabited

/-- Acknowledgement returned by `prompt` (`rpcCommands2`). `agentInvoked := some false`
means the prompt completed locally and no `prompt_result` follows. -/
structure PromptAck where
  agentInvoked : Option Bool
  deriving BEq, Inhabited

/-- Result of `set_fast_mode` (`rpcCommands2`). -/
structure FastModeResult where
  enabled : Bool
  active : Bool
  deriving BEq, Inhabited

/-- Result of `new_session` and `switch_session` (`rpcCommands2`). -/
structure CancellationResult where
  cancelled : Bool
  deriving BEq, Inhabited

/-- Result of `open_session` (`rpcCommands2`). `resumed` is `false` when a fresh
session was started. -/
structure OpenSessionResult where
  cancelled : Bool
  resumed : Bool
  sessionId : String
  sessionFile : Option String
  deriving BEq, Inhabited

/-- Result of `remove_queued_message` (`rpcCommands2`). `imagesDropped` is only ever
`true`: the images exceeded the transport limit and were omitted while the removal
still happened. -/
structure RemoveQueuedMessageResult where
  removed : Bool
  images : Option (List ImageContent)
  imagesDropped : Option Bool
  deriving BEq, Inhabited

/-- Result of `promote_queued_message` (`rpcCommands2`). -/
structure PromoteQueuedMessageResult where
  promoted : Bool
  deriving BEq, Inhabited

/-- Queued user content withdrawn from the queue, as an editor would restore it
(`stateDefs2`). -/
structure RestoredQueuedMessage where
  text : String
  richText : Option Lean.Json
  images : Option (List ImageContent)
  audios : Option (List AudioContent)
  deriving BEq, Inhabited

/-- Result of `abort_and_restore_queue` (`rpcCommands2`, `stateDefs2`). Steering and
follow-up entries are oldest first. `imagesDropped` and `truncated` are only ever
`true`: the result exceeded the transport limit and dropped images, or listed only an
oldest-first text prefix. -/
structure AbortAndRestoreQueueResult where
  steering : List RestoredQueuedMessage
  followUp : List RestoredQueuedMessage
  imagesDropped : Option Bool
  truncated : Option Bool
  deriving BEq, Inhabited

/-- Result of `cycle_thinking_level` when a level was selected (`rpcCommands2`,
`stateDefs2`). The command's result is nullable and modelled as
`Option ThinkingLevelCycleResult`. -/
structure ThinkingLevelCycleResult where
  level : Effort
  deriving BEq, Inhabited

/-! ## Typed command parameter structures -/

/-- Parameters of `negotiate_protocol` (`rpcCommands2`). -/
structure NegotiateProtocolParams where
  protocolVersion : Int
  deriving BEq, Inhabited

/-- Parameters of `prompt` (`rpcCommands2`). -/
structure PromptParams where
  message : String
  images : Option (List ImageContent)
  streamingBehavior : Option StreamingBehavior
  deriving BEq, Inhabited

/-- Parameters of `steer` (`rpcCommands2`). -/
structure SteerParams where
  message : String
  images : Option (List ImageContent)
  deriving BEq, Inhabited

/-- Parameters of `follow_up` (`rpcCommands2`). -/
structure FollowUpParams where
  message : String
  images : Option (List ImageContent)
  deriving BEq, Inhabited

/-- Parameters of `remove_queued_message` (`rpcCommands2`). -/
structure RemoveQueuedMessageParams where
  message : String
  queue : QueuedMessageQueue
  deriving BEq, Inhabited

/-- Parameters of `promote_queued_message` (`rpcCommands2`). -/
structure PromoteQueuedMessageParams where
  message : String
  deriving BEq, Inhabited

/-- Parameters of `abort_and_prompt` (`rpcCommands2`). -/
structure AbortAndPromptParams where
  message : String
  images : Option (List ImageContent)
  deriving BEq, Inhabited

/-- Parameters of `set_fast_mode` (`rpcCommands2`). -/
structure SetFastModeParams where
  enabled : Bool
  deriving BEq, Inhabited

/-- Parameters of `set_slow_mode` (`rpcCommands2`). -/
structure SetSlowModeParams where
  enabled : Bool
  deriving BEq, Inhabited

/-- Parameters of `set_steering_mode` (`rpcCommands2`). -/
structure SetSteeringModeParams where
  mode : QueueMode
  deriving BEq, Inhabited

/-- Parameters of `set_follow_up_mode` (`rpcCommands2`). -/
structure SetFollowUpModeParams where
  mode : QueueMode
  deriving BEq, Inhabited

/-- Parameters of `set_interrupt_mode` (`rpcCommands2`). -/
structure SetInterruptModeParams where
  mode : InterruptMode
  deriving BEq, Inhabited

/-- Parameters of `set_auto_compaction` (`rpcCommands2`). -/
structure SetAutoCompactionParams where
  enabled : Bool
  deriving BEq, Inhabited

/-- Parameters of `set_cache_warming` (`rpcCommands2`). -/
structure SetCacheWarmingParams where
  mode : CacheWarmingMode
  deriving BEq, Inhabited

/-- Parameters of `set_auto_retry` (`rpcCommands2`). -/
structure SetAutoRetryParams where
  enabled : Bool
  deriving BEq, Inhabited

/-- Parameters of `set_thinking_level` (`rpcCommands2`). -/
structure SetThinkingLevelParams where
  level : ConfiguredThinkingLevel
  deriving BEq, Inhabited

/-- Parameters of `set_ask_dialog` (`rpcCommands2`). -/
structure SetAskDialogParams where
  enabled : Bool
  deriving BEq, Inhabited

/-- Parameters of `new_session` (`rpcCommands2`). -/
structure NewSessionParams where
  parentSession : Option String
  sessionId : Option String
  deriving BEq, Inhabited

/-- Parameters of `open_session` (`rpcCommands2`). -/
structure OpenSessionParams where
  sessionDir : Option String
  sessionId : Option String
  provider : Option String
  modelId : Option String
  deriving BEq, Inhabited

/-- Parameters of `switch_session` (`rpcCommands2`). -/
structure SwitchSessionParams where
  sessionPath : Option String
  sessionId : Option String
  provider : Option String
  modelId : Option String
  deriving BEq, Inhabited

/-- Parameters of `set_session_name` (`rpcCommands2`). -/
structure SetSessionNameParams where
  name : String
  deriving BEq, Inhabited

/-- Parameters of `get_session_lease` (`rpcCommands2`). -/
structure GetSessionLeaseParams where
  sessionIds : List String
  deriving BEq, Inhabited

/-- Parameters of `goal` (`rpcCommands2`). The wire member `token_budget` maps to
`tokenBudget`. -/
structure GoalParams where
  op : GoalOp
  objective : Option String
  tokenBudget : Option Int
  deriving BEq, Inhabited

/-- Parameters of `set_todos` (`rpcCommands2`). -/
structure SetTodosParams where
  phases : List TodoPhase
  deriving BEq, Inhabited

/-- Parameters of `set_label` (`rpcCommands2`). -/
structure SetLabelParams where
  entryId : String
  label : Option String
  deriving BEq, Inhabited

/-- Parameters of `set_event_filter` (`rpcCommands2`). `events` is nullable
(`string[] | null`): `none` is JSON `null`. The response's `messageUpdates` member is
response-side only (`clientOmit` in the schema) and is not a request parameter.
-/
structure SetEventFilterParams where
  events : Option (List String)
  deriving BEq, Inhabited

/-- Parameters of `set_host_tools` (`rpcCommands2`). -/
structure SetHostToolsParams where
  tools : List HostToolDefinition
  deriving BEq, Inhabited

/-- Parameters of `set_host_uri_schemes` (`rpcCommands2`). -/
structure SetHostUriSchemesParams where
  schemes : List HostUriSchemeDefinition
  deriving BEq, Inhabited

/-- Parameters of `set_subagent_subscription` (`rpcCommands2`). -/
structure SetSubagentSubscriptionParams where
  level : SubagentSubscriptionLevel
  deriving BEq, Inhabited

/-- Parameters of `set_model` (`rpcCommands2`). -/
structure SetModelParams where
  provider : String
  modelId : String
  thinkingLevel : Option ConfiguredThinkingLevel
  role : Option String
  deriving BEq, Inhabited

/-- Parameters of `get_model_picker` (`rpcCommands2`). -/
structure GetModelPickerParams where
  query : Option String
  limit : Option Int
  deriving BEq, Inhabited

/-- Parameters of `get_messages_page` (`rpcCommands2`). `cursor` is opaque and
`limit` is the maximum page size. -/
structure GetMessagesPageParams where
  cursor : Option String
  limit : Option Int
  deriving BEq, Inhabited

/-- Parameters of `bash` (`rpcCommands2`). Before excluding output, require
`ready.supportsBashExcludeFromContext` to be true. -/
structure BashParams where
  command : String
  excludeFromContext : Option Bool
  deriving BEq, Inhabited

/-- Parameters of `steer_subagent` (`rpcCommands2`). -/
structure SteerSubagentParams where
  subagentId : String
  message : String
  deriving BEq, Inhabited

/-- Parameters of `cancel_subagent` (`rpcCommands2`). -/
structure CancelSubagentParams where
  subagentId : String
  deriving BEq, Inhabited

/-! ## Response data -/

/-- Payload of a `response` frame's `data` member (`rpcCommands2`, `stateDefs2`,
`modelDefs2`, `messageDefs2`, `frameDefs2`). Each typed constructor carries the result
shape its command declares; `noData` encodes by omitting `data` on a data-less success
or failure, and `raw` preserves the result object of a command outside the tier-1
command set. `thinkingLevelCycle` and `modelCycle` carry `none` for
`cycle_thinking_level`'s and `cycle_model`'s nullable `null` results. `bashResult`,
`subagents`, `getMessages`, and `messagesPage` carry the shell, subagent, and message
listings. -/
inductive ResponseData where
  /-- A success or failure with no `data` member. -/
  | noData
  /-- An untyped result object for a command outside the tier-1 set. -/
  | raw (json : Lean.Json)
  /-- Result of `negotiate_protocol`. -/
  | negotiateProtocol (protocolVersion : Int)
  /-- Result of `prompt`. -/
  | promptAck (ack : PromptAck)
  /-- Result of `remove_queued_message`. -/
  | removeQueuedMessage (result : RemoveQueuedMessageResult)
  /-- Result of `promote_queued_message`. -/
  | promoteQueuedMessage (result : PromoteQueuedMessageResult)
  /-- Result of `abort_and_deliver_queue`. -/
  | abortAndDeliverQueue (aborted : Bool)
  /-- Result of `abort_and_restore_queue`. -/
  | abortAndRestoreQueue (result : AbortAndRestoreQueueResult)
  /-- Result of `new_session`, `switch_session`, or `cancel_subagent`. -/
  | cancellation (result : CancellationResult)
  /-- Result of `clear_context`. -/
  | clearContext (droppedCount : Float)
  /-- Result of `open_session`. -/
  | openSession (result : OpenSessionResult)
  /-- Result of `get_state`. -/
  | sessionState (state : SessionState)
  /-- Result of `set_fast_mode`. -/
  | fastMode (result : FastModeResult)
  /-- Result of `set_slow_mode` or `set_ask_dialog`. -/
  | enabled (enabled : Bool)
  /-- Result of `cycle_thinking_level`; `none` is the nullable `null` result. -/
  | thinkingLevelCycle (result : Option ThinkingLevelCycleResult)
  /-- Result of `get_available_thinking_levels`. -/
  | availableThinkingLevels (levels : List ThinkingLevel)
  /-- Result of `set_cache_warming`. -/
  | cacheWarmingMode (mode : CacheWarmingMode)
  /-- Result of `get_session_lease`. -/
  | sessionLease (held : List String) (unknown : List String)
  /-- Result of `goal`. -/
  | goal (result : GoalResult)
  /-- Result of `set_todos`. -/
  | todos (phases : List TodoPhase)
  /-- Result of `set_event_filter`; `events` is nullable (`none` is JSON `null`). -/
  | eventFilter (events : Option (List String)) (messageUpdates : Option MessageUpdates)
  /-- Result of `set_host_tools`. -/
  | hostTools (toolNames : List String)
  /-- Result of `set_host_uri_schemes`. -/
  | uriSchemes (schemes : List String)
  /-- Result of `set_subagent_subscription`. -/
  | subagentSubscription (level : SubagentSubscriptionLevel)
  /-- Result of `set_model`. -/
  | model (result : ModelInfo)
  /-- Result of `cycle_model`; `none` is the nullable `null` result. -/
  | modelCycle (result : Option ModelCycleResult)
  /-- Result of `get_available_models`. -/
  | models (models : List ModelInfo)
  /-- Result of `get_model_picker`. -/
  | modelPicker (result : ModelPickerResult)
  /-- Result of `get_available_commands`. -/
  | slashCommands (commands : List AvailableSlashCommand)
  /-- Result of `get_session_stats`. -/
  | sessionStats (stats : SessionStats)
  /-- Result of `bash`. -/
  | bashResult (result : BashResult)
  /-- Result of `get_subagents`. -/
  | subagents (subagents : List SubagentSnapshot)
  /-- Result of `get_messages`; the response's `messages` member is unwrapped. -/
  | getMessages (messages : List AgentMessage)
  /-- Result of `get_messages_page`. -/
  | messagesPage (page : MessagesPage)
  deriving BEq, Inhabited

/-! ## Frames -/

/-- Terminal status of a `prompt_result` frame (`frameDefs2`). -/
inductive PromptStatus where
  | completed
  | aborted
  | error
  deriving BEq, DecidableEq, Inhabited

/-- Machine-readable failure code of a `PromptError` (`frameDefs2`). -/
inductive PromptErrorCode where
  /-- The session reached `session.maxCost` and omp did not send the next request. -/
  | costCap
  deriving BEq, DecidableEq, Inhabited

/-- Failure detail of a `prompt_result` with `status: error` (`frameDefs2`). -/
structure PromptError where
  message : String
  provider : Option String
  model : Option String
  httpStatus : Option Int
  retryable : Bool
  code : Option PromptErrorCode
  deriving BEq, Inhabited

/-- One JSONL frame of the omp session RPC protocol (`frameDefs2`, `eventDefs2`,
`rpcCommands2`).

The first eleven constructors are the `ready`, `response`, `prompt_result`, agent
lifecycle event frames (`agent_start`, `agent_end`, `turn_start`, `turn_end`), the
streaming message event frames (`message_start`, `message_update`, `message_end`), and
the session-settled event frame. The next fifty-one are the typed command request
frames, each carrying its optional correlation `id` and, where `rpcCommands2` declares
parameters, its typed parameter structure. Command frames with no declared parameters
carry only `id`. `rpc_chunk` keeps an oversized frame's chunk envelope as raw JSON;
`unknown_frame` keeps any frame whose `type` is outside the known frame set as raw
JSON. -/
inductive Frame where
  /-- The first frame after server startup (`frameDefs2`). The transport fields are
  absent on servers without protocol v2. -/
  | ready
      (protocolVersion : Option Int)
      (supportedProtocolVersions : Option (List Int))
      (maxFrameBytes : Option Int)
      (maxReassembledFrameBytes : Option Int)
      (supportsBashExcludeFromContext : Option Bool)
  /-- Response to a command, correlated by `id` (`frameDefs2`). `id` is absent for
  failures the server could not correlate; `data` is `noData` when the member is
  omitted. -/
  | response
      (id : Option String)
      (command : String)
      (success : Bool)
      (data : ResponseData)
      (error : Option String)
      (code : Option String)
  /-- Terminal outcome of one accepted `prompt` or `abort_and_prompt`, keyed by request
  `id` (`frameDefs2`). -/
  | prompt_result
      (id : Option String)
      (agentInvoked : Bool)
      (status : PromptStatus)
      (error : Option PromptError)
      (sessionSettled : Bool)
  /-- A run started (`eventDefs2`). `resumedToolCallIds` lists unpaired assistant-tail
  calls a continued run executes before its first model request. -/
  | agent_start (resumedToolCallIds : Option (List String))
  /-- A run ended (`eventDefs2`). An oversized frame drops a prefix already delivered
  by `message_end` (see `messageCount`); `telemetry` and `coverage` stay raw JSON. -/
  | agent_end
      (messages : List AgentMessage)
      (messageCount : Option Int)
      (isTerminal : Option Bool)
      (yielded : Option Bool)
      (awaitingAsyncWork : Option Bool)
      (telemetry : Option Lean.Json)
      (coverage : Option Lean.Json)
  /-- A turn started (`eventDefs2`). -/
  | turn_start
  /-- A turn ended (`eventDefs2`). -/
  | turn_end (message : AgentMessage) (toolResults : List ToolResultMessage)
  /-- A message started streaming (`eventDefs2`). `messageId` is shared by the start,
  updates, and end of one message and unique per process. -/
  | message_start (message : AgentMessage) (messageId : Option String)
  /-- A streaming update for one message (`eventDefs2`). `assistantMessageEvent`
  carries the typed streaming event; `messageId` is shared by the start, updates, and
  end of one message. -/
  | message_update
      (message : AgentMessage)
      (assistantMessageEvent : AssistantMessageEvent)
      (messageId : Option String)
  /-- A message finished streaming (`eventDefs2`). `messageId` is shared by the start,
  updates, and end of one message and unique per process. -/
  | message_end (message : AgentMessage) (messageId : Option String)
  /-- The session settled: nothing will wake it again (`frameDefs2`). Counterpart of
  `prompt_result`'s `sessionSettled`. -/
  | session_settled
  /-- `negotiate_protocol` command request (`rpcCommands2`). -/
  | negotiate_protocol (id : Option String) (params : NegotiateProtocolParams)
  /-- `prompt` command request (`rpcCommands2`). -/
  | prompt (id : Option String) (params : PromptParams)
  /-- `steer` command request (`rpcCommands2`). -/
  | steer (id : Option String) (params : SteerParams)
  /-- `follow_up` command request (`rpcCommands2`). -/
  | follow_up (id : Option String) (params : FollowUpParams)
  /-- `remove_queued_message` command request (`rpcCommands2`). -/
  | remove_queued_message (id : Option String) (params : RemoveQueuedMessageParams)
  /-- `promote_queued_message` command request (`rpcCommands2`). -/
  | promote_queued_message (id : Option String) (params : PromoteQueuedMessageParams)
  /-- `abort` command request (`rpcCommands2`). -/
  | abort (id : Option String)
  /-- `abort_and_prompt` command request (`rpcCommands2`). -/
  | abort_and_prompt (id : Option String) (params : AbortAndPromptParams)
  /-- `abort_and_restore_queue` command request (`rpcCommands2`). -/
  | abort_and_restore_queue (id : Option String)
  /-- `abort_and_deliver_queue` command request (`rpcCommands2`). -/
  | abort_and_deliver_queue (id : Option String)
  /-- `resume` command request (`rpcCommands2`). -/
  | resume (id : Option String)
  /-- `bash` command request (`rpcCommands2`). Before excluding output, require
  `ready.supportsBashExcludeFromContext` to be true. -/
  | bash (id : Option String) (params : BashParams)
  /-- `abort_bash` command request (`rpcCommands2`). -/
  | abort_bash (id : Option String)
  /-- `get_state` command request (`rpcCommands2`). -/
  | get_state (id : Option String)
  /-- `set_fast_mode` command request (`rpcCommands2`). -/
  | set_fast_mode (id : Option String) (params : SetFastModeParams)
  /-- `set_slow_mode` command request (`rpcCommands2`). -/
  | set_slow_mode (id : Option String) (params : SetSlowModeParams)
  /-- `set_steering_mode` command request (`rpcCommands2`). -/
  | set_steering_mode (id : Option String) (params : SetSteeringModeParams)
  /-- `set_follow_up_mode` command request (`rpcCommands2`). -/
  | set_follow_up_mode (id : Option String) (params : SetFollowUpModeParams)
  /-- `set_interrupt_mode` command request (`rpcCommands2`). -/
  | set_interrupt_mode (id : Option String) (params : SetInterruptModeParams)
  /-- `set_auto_compaction` command request (`rpcCommands2`). -/
  | set_auto_compaction (id : Option String) (params : SetAutoCompactionParams)
  /-- `set_cache_warming` command request (`rpcCommands2`). -/
  | set_cache_warming (id : Option String) (params : SetCacheWarmingParams)
  /-- `set_auto_retry` command request (`rpcCommands2`). -/
  | set_auto_retry (id : Option String) (params : SetAutoRetryParams)
  /-- `abort_retry` command request (`rpcCommands2`). -/
  | abort_retry (id : Option String)
  /-- `set_thinking_level` command request (`rpcCommands2`). -/
  | set_thinking_level (id : Option String) (params : SetThinkingLevelParams)
  /-- `cycle_thinking_level` command request (`rpcCommands2`). -/
  | cycle_thinking_level (id : Option String)
  /-- `get_available_thinking_levels` command request (`rpcCommands2`). -/
  | get_available_thinking_levels (id : Option String)
  /-- `set_ask_dialog` command request (`rpcCommands2`). -/
  | set_ask_dialog (id : Option String) (params : SetAskDialogParams)
  /-- `new_session` command request (`rpcCommands2`). -/
  | new_session (id : Option String) (params : NewSessionParams)
  /-- `open_session` command request (`rpcCommands2`). -/
  | open_session (id : Option String) (params : OpenSessionParams)
  /-- `switch_session` command request (`rpcCommands2`). -/
  | switch_session (id : Option String) (params : SwitchSessionParams)
  /-- `clear_context` command request (`rpcCommands2`). -/
  | clear_context (id : Option String)
  /-- `set_session_name` command request (`rpcCommands2`). -/
  | set_session_name (id : Option String) (params : SetSessionNameParams)
  /-- `get_session_lease` command request (`rpcCommands2`). -/
  | get_session_lease (id : Option String) (params : GetSessionLeaseParams)
  /-- `get_subagents` command request (`rpcCommands2`). -/
  | get_subagents (id : Option String)
  /-- `steer_subagent` command request (`rpcCommands2`). -/
  | steer_subagent (id : Option String) (params : SteerSubagentParams)
  /-- `cancel_subagent` command request (`rpcCommands2`). -/
  | cancel_subagent (id : Option String) (params : CancelSubagentParams)
  /-- `goal` command request (`rpcCommands2`). -/
  | goal (id : Option String) (params : GoalParams)
  /-- `set_todos` command request (`rpcCommands2`). -/
  | set_todos (id : Option String) (params : SetTodosParams)
  /-- `set_label` command request (`rpcCommands2`). -/
  | set_label (id : Option String) (params : SetLabelParams)
  /-- `set_event_filter` command request (`rpcCommands2`). -/
  | set_event_filter (id : Option String) (params : SetEventFilterParams)
  /-- `set_host_tools` command request (`rpcCommands2`). -/
  | set_host_tools (id : Option String) (params : SetHostToolsParams)
  /-- `set_host_uri_schemes` command request (`rpcCommands2`). -/
  | set_host_uri_schemes (id : Option String) (params : SetHostUriSchemesParams)
  /-- `set_subagent_subscription` command request (`rpcCommands2`). -/
  | set_subagent_subscription (id : Option String) (params : SetSubagentSubscriptionParams)
  /-- `set_model` command request (`rpcCommands2`). -/
  | set_model (id : Option String) (params : SetModelParams)
  /-- `cycle_model` command request (`rpcCommands2`). -/
  | cycle_model (id : Option String)
  /-- `get_available_models` command request (`rpcCommands2`). -/
  | get_available_models (id : Option String)
  /-- `get_model_picker` command request (`rpcCommands2`). -/
  | get_model_picker (id : Option String) (params : GetModelPickerParams)
  /-- `get_available_commands` command request (`rpcCommands2`). -/
  | get_available_commands (id : Option String)
  /-- `get_session_stats` command request (`rpcCommands2`). -/
  | get_session_stats (id : Option String)
  /-- `get_messages` command request (`rpcCommands2`). -/
  | get_messages (id : Option String)
  /-- `get_messages_page` command request (`rpcCommands2`). -/
  | get_messages_page (id : Option String) (params : GetMessagesPageParams)
  /-- An oversized-frame chunk envelope, kept as raw JSON (`rpc_chunk`). -/
  | rpc_chunk (raw : Lean.Json)
  /-- A frame whose `type` is outside the known frame set, kept as raw JSON for
  forward compatibility. -/
  | unknown_frame (raw : Lean.Json)
  deriving BEq, Inhabited
