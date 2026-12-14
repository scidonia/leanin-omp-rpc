import OmpRpc.Value

/-!
# Wire codec

The JSONL wire codec for the omp session RPC protocol's tier 1. `decodeFrame` is the
checked entry point from one frame's bytes to a typed `Frame` or a typed `WireError`;
`encodeFrame` renders a `Frame` as one compact JSON line without its trailing newline.

Decode checks run in a fixed order: byte length against the advertised limit, UTF-8
validity, JSON parsing, then frame shape. A frame over the limit is refused as
`frameTooLarge` before any byte is decoded, so an oversized malformed line refuses as
`frameTooLarge`, not `malformedJson`.

Fields marked optional in the protocol schema are omitted on encode when absent and
accepted as absent on decode; fields with an absent-as default are supplied their default
on decode and omitted when equal to it on encode. Required nullable fields (ModelInfo's
numeric limits, GoalResult's members, set_event_filter's `events`, and the nullable
`cycle_model`/`cycle_thinking_level` results) encode as JSON `null` rather than being
omitted.
-/

/-- Default maximum frame size in bytes (1 MiB), used when a `ready` frame omits
`maxFrameBytes`. -/
def defaultMaxFrameBytes : Nat := 1048576

/-- A typed refusal from `decodeFrame` or the frame decoder. -/
inductive WireError where
  /-- The frame's byte length exceeds the advertised limit. -/
  | frameTooLarge (size : Nat) (limit : Nat)
  /-- The frame's bytes are not valid UTF-8. -/
  | invalidUtf8
  /-- The decoded UTF-8 text is not valid JSON. -/
  | malformedJson (detail : String)
  /-- The JSON value is not a frame of the expected shape. -/
  | badFrameShape (detail : String)
  deriving BEq, Repr, Inhabited

/-! ## JSON decoding helpers -/

private abbrev JObject := Std.TreeMap.Raw String Lean.Json compare

private def jsonError (ctx : String) (j : Lean.Json) (expected : String) : Except String α :=
  .error s!"{ctx}: expected {expected}, got {Lean.Json.compress j}"

private def decodeObj (ctx : String) : Lean.Json → Except String JObject
  | .obj o => .ok o
  | j => jsonError ctx j "object"

private def reqJson (ctx : String) (o : JObject) (k : String) : Except String Lean.Json :=
  match o.get? k with
  | some v => .ok v
  | none => .error s!"{ctx}: missing field '{k}'"

private def decJson (_ctx : String) (j : Lean.Json) : Except String Lean.Json := .ok j

private def decStr (ctx : String) : Lean.Json → Except String String
  | .str s => .ok s
  | j => jsonError ctx j "string"

private def decBool (ctx : String) : Lean.Json → Except String Bool
  | .bool b => .ok b
  | j => jsonError ctx j "boolean"

private def decInt (ctx : String) (j : Lean.Json) : Except String Int :=
  match j.getInt? with
  | .ok n => .ok n
  | .error e => .error s!"{ctx}: {e}"

private def decFloat (ctx : String) : Lean.Json → Except String Float
  | .num n => .ok n.toFloat
  | j => jsonError ctx j "number"

private def decList {α} (f : String → Lean.Json → Except String α) (ctx : String) :
    Lean.Json → Except String (List α)
  | .arr a => a.toList.mapM (f ctx)
  | j => jsonError ctx j "array"

private def reqField {α} (ctx : String) (o : JObject) (k : String)
    (f : String → Lean.Json → Except String α) : Except String α := do
  let j ← reqJson ctx o k
  f s!"{ctx}.{k}" j

private def optField {α} (ctx : String) (o : JObject) (k : String)
    (f : String → Lean.Json → Except String α) : Except String (Option α) := do
  match o.get? k with
  | none => pure none
  | some j => pure (some (← f s!"{ctx}.{k}" j))

private def defaultField {α} (ctx : String) (o : JObject) (k : String) (d : α)
    (f : String → Lean.Json → Except String α) : Except String α := do
  match o.get? k with
  | none => pure d
  | some j => f s!"{ctx}.{k}" j

private def nullableReqField {α} (ctx : String) (o : JObject) (k : String)
    (f : String → Lean.Json → Except String α) : Except String (Option α) := do
  let j ← reqJson ctx o k
  match j with
  | .null => pure none
  | _ => pure (some (← f s!"{ctx}.{k}" j))

private def absentNullableField {α} (ctx : String) (o : JObject) (k : String)
    (f : String → Lean.Json → Except String α) : Except String (Option α) := do
  match o.get? k with
  | none => pure none
  | some .null => pure none
  | some j => pure (some (← f s!"{ctx}.{k}" j))

private def decodeWith {α} (ctx : String) (f : Lean.Json → Except String α)
    (j : Lean.Json) : Except String α :=
  match f j with
  | .ok a => .ok a
  | .error e => .error s!"{ctx}: {e}"

/-! ## JSON encoding helpers -/

private def jsonStr (s : String) : Lean.Json := .str s

private def jsonBool (b : Bool) : Lean.Json := .bool b

private def jsonInt (n : Int) : Lean.Json := Lean.Json.num (Lean.JsonNumber.fromInt n)

private def jsonFloat (x : Float) : Lean.Json :=
  match Lean.JsonNumber.fromFloat? x with
  | Sum.inr n => Lean.Json.num n
  | Sum.inl s => Lean.Json.str s

private def jsonList {α} (enc : α → Lean.Json) (xs : List α) : Lean.Json :=
  Lean.Json.arr (xs.map enc).toArray

private def jsonNullable {α} (enc : α → Lean.Json) : Option α → Lean.Json
  | none => .null
  | some a => enc a

private def optEntry (k : String) (v : Option Lean.Json) : List (String × Lean.Json) :=
  match v with
  | some j => [(k, j)]
  | none => []

private def defaultEntry (k : String) (v : Lean.Json) (isDefault : Bool) :
    List (String × Lean.Json) :=
  if isDefault then [] else [(k, v)]

private def jsonObj (entries : List (List (String × Lean.Json))) : Lean.Json :=
  Lean.Json.mkObj entries.flatten

/-! ## Enumerations -/

private def encodeQueueMode : QueueMode → Lean.Json
  | .all => jsonStr "all"
  | .oneAtATime => jsonStr "one-at-a-time"

private def decodeQueueMode (ctx : String) : Lean.Json → Except String QueueMode
  | .str "all" => .ok .all
  | .str "one-at-a-time" => .ok .oneAtATime
  | j => jsonError ctx j "QueueMode"

private def encodeInterruptMode : InterruptMode → Lean.Json
  | .immediate => jsonStr "immediate"
  | .wait => jsonStr "wait"

private def decodeInterruptMode (ctx : String) : Lean.Json → Except String InterruptMode
  | .str "immediate" => .ok .immediate
  | .str "wait" => .ok .wait
  | j => jsonError ctx j "InterruptMode"

private def encodeStreamingBehavior : StreamingBehavior → Lean.Json
  | .steer => jsonStr "steer"
  | .followUp => jsonStr "followUp"

private def decodeStreamingBehavior (ctx : String) : Lean.Json → Except String StreamingBehavior
  | .str "steer" => .ok .steer
  | .str "followUp" => .ok .followUp
  | j => jsonError ctx j "StreamingBehavior"

private def encodeQueuedMessageQueue : QueuedMessageQueue → Lean.Json
  | .steering => jsonStr "steering"
  | .followUp => jsonStr "followUp"

private def decodeQueuedMessageQueue (ctx : String) : Lean.Json → Except String QueuedMessageQueue
  | .str "steering" => .ok .steering
  | .str "followUp" => .ok .followUp
  | j => jsonError ctx j "QueuedMessageQueue"

private def encodeCacheWarmingMode : CacheWarmingMode → Lean.Json
  | .off => jsonStr "off"
  | .streaming => jsonStr "streaming"
  | .idle => jsonStr "idle"

private def decodeCacheWarmingMode (ctx : String) : Lean.Json → Except String CacheWarmingMode
  | .str "off" => .ok .off
  | .str "streaming" => .ok .streaming
  | .str "idle" => .ok .idle
  | j => jsonError ctx j "CacheWarmingMode"

private def encodeTodoStatus : TodoStatus → Lean.Json
  | .pending => jsonStr "pending"
  | .inProgress => jsonStr "in_progress"
  | .completed => jsonStr "completed"
  | .abandoned => jsonStr "abandoned"

private def decodeTodoStatus (ctx : String) : Lean.Json → Except String TodoStatus
  | .str "pending" => .ok .pending
  | .str "in_progress" => .ok .inProgress
  | .str "completed" => .ok .completed
  | .str "abandoned" => .ok .abandoned
  | j => jsonError ctx j "TodoStatus"

private def encodeGoalStatus : GoalStatus → Lean.Json
  | .active => jsonStr "active"
  | .paused => jsonStr "paused"
  | .budgetLimited => jsonStr "budget-limited"
  | .complete => jsonStr "complete"
  | .dropped => jsonStr "dropped"

private def decodeGoalStatus (ctx : String) : Lean.Json → Except String GoalStatus
  | .str "active" => .ok .active
  | .str "paused" => .ok .paused
  | .str "budget-limited" => .ok .budgetLimited
  | .str "complete" => .ok .complete
  | .str "dropped" => .ok .dropped
  | j => jsonError ctx j "GoalStatus"

private def encodeGoalMode : GoalMode → Lean.Json
  | .active => jsonStr "active"
  | .exiting => jsonStr "exiting"

private def decodeGoalMode (ctx : String) : Lean.Json → Except String GoalMode
  | .str "active" => .ok .active
  | .str "exiting" => .ok .exiting
  | j => jsonError ctx j "GoalMode"

private def encodeGoalModeReason : GoalModeReason → Lean.Json
  | .completed => jsonStr "completed"

private def decodeGoalModeReason (ctx : String) : Lean.Json → Except String GoalModeReason
  | .str "completed" => .ok .completed
  | j => jsonError ctx j "GoalModeReason"

private def encodeSlowModeScope : SlowModeScope → Lean.Json
  | .session => jsonStr "session"
  | .global => jsonStr "global"

private def decodeSlowModeScope (ctx : String) : Lean.Json → Except String SlowModeScope
  | .str "session" => .ok .session
  | .str "global" => .ok .global
  | j => jsonError ctx j "SlowModeScope"

private def encodeGoalOp : GoalOp → Lean.Json
  | .get => jsonStr "get"
  | .create => jsonStr "create"
  | .resume => jsonStr "resume"
  | .pause => jsonStr "pause"
  | .drop => jsonStr "drop"

private def decodeGoalOp (ctx : String) : Lean.Json → Except String GoalOp
  | .str "get" => .ok .get
  | .str "create" => .ok .create
  | .str "resume" => .ok .resume
  | .str "pause" => .ok .pause
  | .str "drop" => .ok .drop
  | j => jsonError ctx j "GoalOp"

private def encodeMessageUpdates : MessageUpdates → Lean.Json
  | .full => jsonStr "full"
  | .delta => jsonStr "delta"

private def decodeMessageUpdates (ctx : String) : Lean.Json → Except String MessageUpdates
  | .str "full" => .ok .full
  | .str "delta" => .ok .delta
  | j => jsonError ctx j "MessageUpdates"

private def encodeSubagentSubscriptionLevel : SubagentSubscriptionLevel → Lean.Json
  | .off => jsonStr "off"
  | .progress => jsonStr "progress"
  | .events => jsonStr "events"

private def decodeSubagentSubscriptionLevel (ctx : String) :
    Lean.Json → Except String SubagentSubscriptionLevel
  | .str "off" => .ok .off
  | .str "progress" => .ok .progress
  | .str "events" => .ok .events
  | j => jsonError ctx j "SubagentSubscriptionLevel"

private def encodeAgentSource : AgentSource → Lean.Json
  | .bundled => jsonStr "bundled"
  | .user => jsonStr "user"
  | .project => jsonStr "project"

private def decodeAgentSource (ctx : String) : Lean.Json → Except String AgentSource
  | .str "bundled" => .ok .bundled
  | .str "user" => .ok .user
  | .str "project" => .ok .project
  | j => jsonError ctx j "AgentSource"

private def encodeSubagentStatus : SubagentStatus → Lean.Json
  | .pending => jsonStr "pending"
  | .running => jsonStr "running"
  | .completed => jsonStr "completed"
  | .failed => jsonStr "failed"
  | .aborted => jsonStr "aborted"

private def decodeSubagentStatus (ctx : String) : Lean.Json → Except String SubagentStatus
  | .str "pending" => .ok .pending
  | .str "running" => .ok .running
  | .str "completed" => .ok .completed
  | .str "failed" => .ok .failed
  | .str "aborted" => .ok .aborted
  | j => jsonError ctx j "SubagentStatus"

private def encodeEffort : Effort → Lean.Json
  | .minimal => jsonStr "minimal"
  | .low => jsonStr "low"
  | .medium => jsonStr "medium"
  | .high => jsonStr "high"
  | .xhigh => jsonStr "xhigh"
  | .max => jsonStr "max"
  | .persistent => jsonStr "persistent"

private def decodeEffort (ctx : String) : Lean.Json → Except String Effort
  | .str "minimal" => .ok .minimal
  | .str "low" => .ok .low
  | .str "medium" => .ok .medium
  | .str "high" => .ok .high
  | .str "xhigh" => .ok .xhigh
  | .str "max" => .ok .max
  | .str "persistent" => .ok .persistent
  | j => jsonError ctx j "Effort"

private def encodeThinkingLevel : ThinkingLevel → Lean.Json
  | .inherit => jsonStr "inherit"
  | .off => jsonStr "off"
  | .effort e => encodeEffort e

private def decodeThinkingLevel (ctx : String) : Lean.Json → Except String ThinkingLevel
  | .str "inherit" => .ok .inherit
  | .str "off" => .ok .off
  | j => .effort <$> decodeEffort ctx j

private def encodeConfiguredThinkingLevel : ConfiguredThinkingLevel → Lean.Json
  | .auto => jsonStr "auto"
  | .inherit => jsonStr "inherit"
  | .off => jsonStr "off"
  | .effort e => encodeEffort e

private def decodeConfiguredThinkingLevel (ctx : String) :
    Lean.Json → Except String ConfiguredThinkingLevel
  | .str "auto" => .ok .auto
  | .str "inherit" => .ok .inherit
  | .str "off" => .ok .off
  | j => .effort <$> decodeEffort ctx j

private def encodeImageDetail : ImageDetail → Lean.Json
  | .auto => jsonStr "auto"
  | .low => jsonStr "low"
  | .high => jsonStr "high"
  | .original => jsonStr "original"

private def decodeImageDetail (ctx : String) : Lean.Json → Except String ImageDetail
  | .str "auto" => .ok .auto
  | .str "low" => .ok .low
  | .str "high" => .ok .high
  | .str "original" => .ok .original
  | j => jsonError ctx j "ImageDetail"

private def encodeSlashCommandSource : SlashCommandSource → Lean.Json
  | .builtin => jsonStr "builtin"
  | .skill => jsonStr "skill"
  | .extension => jsonStr "extension"
  | .custom => jsonStr "custom"
  | .mcpPrompt => jsonStr "mcp_prompt"
  | .file => jsonStr "file"

private def decodeSlashCommandSource (ctx : String) :
    Lean.Json → Except String SlashCommandSource
  | .str "builtin" => .ok .builtin
  | .str "skill" => .ok .skill
  | .str "extension" => .ok .extension
  | .str "custom" => .ok .custom
  | .str "mcp_prompt" => .ok .mcpPrompt
  | .str "file" => .ok .file
  | j => jsonError ctx j "SlashCommandSource"

private def encodeToolLoadMode : ToolLoadMode → Lean.Json
  | .essential => jsonStr "essential"
  | .discoverable => jsonStr "discoverable"

private def decodeToolLoadMode (ctx : String) : Lean.Json → Except String ToolLoadMode
  | .str "essential" => .ok .essential
  | .str "discoverable" => .ok .discoverable
  | j => jsonError ctx j "ToolLoadMode"

private def encodePromptStatus : PromptStatus → Lean.Json
  | .completed => jsonStr "completed"
  | .aborted => jsonStr "aborted"
  | .error => jsonStr "error"

private def decodePromptStatus (ctx : String) : Lean.Json → Except String PromptStatus
  | .str "completed" => .ok .completed
  | .str "aborted" => .ok .aborted
  | .str "error" => .ok .error
  | j => jsonError ctx j "PromptStatus"

private def encodePromptErrorCode : PromptErrorCode → Lean.Json
  | .costCap => jsonStr "cost_cap"

private def decodePromptErrorCode (ctx : String) : Lean.Json → Except String PromptErrorCode
  | .str "cost_cap" => .ok .costCap
  | j => jsonError ctx j "PromptErrorCode"

/-! ## Record maps -/

private def encodeStringMap (pairs : List (String × String)) : Lean.Json :=
  Lean.Json.mkObj (pairs.map fun (k, v) => (k, jsonStr v))

private def decodeStringMap (ctx : String) : Lean.Json → Except String (List (String × String))
  | .obj o => o.toList.mapM fun (k, v) => do
      pure (k, ← decStr s!"{ctx}.{k}" v)
  | j => jsonError ctx j "string map"

private def encodeFloatMap (pairs : List (String × Float)) : Lean.Json :=
  Lean.Json.mkObj (pairs.map fun (k, v) => (k, jsonFloat v))

private def decodeFloatMap (ctx : String) : Lean.Json → Except String (List (String × Float))
  | .obj o => o.toList.mapM fun (k, v) => do
      pure (k, ← decFloat s!"{ctx}.{k}" v)
  | j => jsonError ctx j "number map"

private def encodeIntMap (pairs : List (String × Int)) : Lean.Json :=
  Lean.Json.mkObj (pairs.map fun (k, v) => (k, jsonInt v))

private def decodeIntMap (ctx : String) : Lean.Json → Except String (List (String × Int))
  | .obj o => o.toList.mapM fun (k, v) => do
      pure (k, ← decInt s!"{ctx}.{k}" v)
  | j => jsonError ctx j "integer map"

/-! ## Model and thinking types -/

private def encodeModelCost (x : ModelCost) : Lean.Json :=
  Lean.Json.mkObj [
    ("input", jsonFloat x.input),
    ("output", jsonFloat x.output),
    ("cacheRead", jsonFloat x.cacheRead),
    ("cacheWrite", jsonFloat x.cacheWrite)
  ]

private def decodeModelCost (ctx : String) (j : Lean.Json) : Except String ModelCost := do
  let o ← decodeObj ctx j
  let input ← reqField ctx o "input" decFloat
  let output ← reqField ctx o "output" decFloat
  let cacheRead ← reqField ctx o "cacheRead" decFloat
  let cacheWrite ← reqField ctx o "cacheWrite" decFloat
  pure { input, output, cacheRead, cacheWrite }

private def encodeThinkingConfig (x : ThinkingConfig) : Lean.Json :=
  jsonObj [
    [("mode", jsonStr x.mode), ("efforts", jsonList encodeEffort x.efforts)],
    optEntry "defaultLevel" (x.defaultLevel.map encodeEffort),
    optEntry "effortMap" (x.effortMap.map encodeStringMap),
    optEntry "supportsDisplay" (x.supportsDisplay.map jsonBool),
    optEntry "prefixBinding" (x.prefixBinding.map jsonBool),
    optEntry "effortRouting" (x.effortRouting.map encodeStringMap),
    optEntry "effortBudgets" (x.effortBudgets.map encodeFloatMap),
    optEntry "suppressWhenOff" (x.suppressWhenOff.map jsonBool),
    optEntry "requiresEffort" (x.requiresEffort.map jsonBool)
  ]

private def decodeThinkingConfig (ctx : String) (j : Lean.Json) : Except String ThinkingConfig := do
  let o ← decodeObj ctx j
  let mode ← reqField ctx o "mode" decStr
  let efforts ← reqField ctx o "efforts" (decList decodeEffort)
  let defaultLevel ← optField ctx o "defaultLevel" decodeEffort
  let effortMap ← optField ctx o "effortMap" decodeStringMap
  let supportsDisplay ← optField ctx o "supportsDisplay" decBool
  let prefixBinding ← optField ctx o "prefixBinding" decBool
  let effortRouting ← optField ctx o "effortRouting" decodeStringMap
  let effortBudgets ← optField ctx o "effortBudgets" decodeFloatMap
  let suppressWhenOff ← optField ctx o "suppressWhenOff" decBool
  let requiresEffort ← optField ctx o "requiresEffort" decBool
  pure {
    mode, efforts, defaultLevel, effortMap, supportsDisplay, prefixBinding,
    effortRouting, effortBudgets, suppressWhenOff, requiresEffort
  }

private def encodeModelInfo (x : ModelInfo) : Lean.Json :=
  jsonObj [
    [
      ("id", jsonStr x.id),
      ("name", jsonStr x.name),
      ("api", jsonStr x.api),
      ("provider", jsonStr x.provider),
      ("baseUrl", jsonStr x.baseUrl),
      ("reasoning", jsonBool x.reasoning),
      ("input", jsonList jsonStr x.input),
      ("cost", encodeModelCost x.cost),
      ("contextWindow", jsonNullable jsonInt x.contextWindow),
      ("maxTokens", jsonNullable jsonInt x.maxTokens)
    ],
    optEntry "headers" (x.headers.map encodeStringMap),
    optEntry "premiumMultiplier" (x.premiumMultiplier.map jsonFloat),
    optEntry "preferWebsockets" (x.preferWebsockets.map jsonBool),
    optEntry "contextPromotionTarget" (x.contextPromotionTarget.map jsonStr),
    optEntry "priority" (x.priority.map jsonInt),
    optEntry "thinking" (x.thinking.map encodeThinkingConfig),
    optEntry "compat" x.compat
  ]

private def decodeModelInfo (ctx : String) (j : Lean.Json) : Except String ModelInfo := do
  let o ← decodeObj ctx j
  let id ← reqField ctx o "id" decStr
  let name ← reqField ctx o "name" decStr
  let api ← reqField ctx o "api" decStr
  let provider ← reqField ctx o "provider" decStr
  let baseUrl ← reqField ctx o "baseUrl" decStr
  let reasoning ← reqField ctx o "reasoning" decBool
  let input ← reqField ctx o "input" (decList decStr)
  let cost ← reqField ctx o "cost" decodeModelCost
  let contextWindow ← nullableReqField ctx o "contextWindow" decInt
  let maxTokens ← nullableReqField ctx o "maxTokens" decInt
  let headers ← optField ctx o "headers" decodeStringMap
  let premiumMultiplier ← optField ctx o "premiumMultiplier" decFloat
  let preferWebsockets ← optField ctx o "preferWebsockets" decBool
  let contextPromotionTarget ← optField ctx o "contextPromotionTarget" decStr
  let priority ← optField ctx o "priority" decInt
  let thinking ← optField ctx o "thinking" decodeThinkingConfig
  let compat ← optField ctx o "compat" decJson
  pure {
    id, name, api, provider, baseUrl, reasoning, input, cost, contextWindow, maxTokens,
    headers, premiumMultiplier, preferWebsockets, contextPromotionTarget, priority,
    thinking, compat
  }

private def encodeModelCycleResult (x : ModelCycleResult) : Lean.Json :=
  jsonObj [
    [("model", encodeModelInfo x.model), ("isScoped", jsonBool x.isScoped)],
    optEntry "thinkingLevel" (x.thinkingLevel.map encodeThinkingLevel)
  ]

private def decodeModelCycleResult (ctx : String) (j : Lean.Json) : Except String ModelCycleResult := do
  let o ← decodeObj ctx j
  let model ← reqField ctx o "model" decodeModelInfo
  let thinkingLevel ← optField ctx o "thinkingLevel" decodeThinkingLevel
  let isScoped ← reqField ctx o "isScoped" decBool
  pure { model, thinkingLevel, isScoped }

private def encodeModelPickerRole (x : ModelPickerRole) : Lean.Json :=
  jsonObj [
    [("role", jsonStr x.role), ("label", jsonStr x.label)],
    optEntry "auto" (x.auto.map jsonBool)
  ]

private def decodeModelPickerRole (ctx : String) (j : Lean.Json) : Except String ModelPickerRole := do
  let o ← decodeObj ctx j
  let role ← reqField ctx o "role" decStr
  let label ← reqField ctx o "label" decStr
  let auto ← optField ctx o "auto" decBool
  pure { role, label, auto }

private def encodeModelPickerRow (x : ModelPickerRow) : Lean.Json :=
  jsonObj [
    [("provider", jsonStr x.provider), ("id", jsonStr x.id), ("name", jsonStr x.name)],
    optEntry "role" (x.role.map jsonStr),
    optEntry "roles" (x.roles.map (jsonList encodeModelPickerRole)),
    optEntry "thinking" (x.thinking.map (jsonList encodeConfiguredThinkingLevel)),
    optEntry "thinkingLevel" (x.thinkingLevel.map encodeConfiguredThinkingLevel),
    optEntry "overContext" (x.overContext.map jsonBool),
    optEntry "current" (x.current.map jsonBool)
  ]

private def decodeModelPickerRow (ctx : String) (j : Lean.Json) : Except String ModelPickerRow := do
  let o ← decodeObj ctx j
  let provider ← reqField ctx o "provider" decStr
  let id ← reqField ctx o "id" decStr
  let name ← reqField ctx o "name" decStr
  let role ← optField ctx o "role" decStr
  let roles ← optField ctx o "roles" (decList decodeModelPickerRole)
  let thinking ← optField ctx o "thinking" (decList decodeConfiguredThinkingLevel)
  let thinkingLevel ← optField ctx o "thinkingLevel" decodeConfiguredThinkingLevel
  let overContext ← optField ctx o "overContext" decBool
  let current ← optField ctx o "current" decBool
  pure { provider, id, name, role, roles, thinking, thinkingLevel, overContext, current }

private def encodeModelPickerResult (x : ModelPickerResult) : Lean.Json :=
  Lean.Json.mkObj [
    ("rows", jsonList encodeModelPickerRow x.rows),
    ("recent", jsonInt x.recent),
    ("total", jsonInt x.total)
  ]

private def decodeModelPickerResult (ctx : String) (j : Lean.Json) : Except String ModelPickerResult := do
  let o ← decodeObj ctx j
  let rows ← reqField ctx o "rows" (decList decodeModelPickerRow)
  let recent ← reqField ctx o "recent" decInt
  let total ← reqField ctx o "total" decInt
  pure { rows, recent, total }

/-! ## Message attachment types -/

private def encodeImageContent (x : ImageContent) : Lean.Json :=
  jsonObj [
    [
      ("type", jsonStr "image"),
      ("data", jsonStr x.data),
      ("mimeType", jsonStr x.mimeType)
    ],
    optEntry "detail" (x.detail.map encodeImageDetail),
    optEntry "url" (x.url.map jsonStr),
    optEntry "providerFile" x.providerFile
  ]

private def decodeImageContent (ctx : String) (j : Lean.Json) : Except String ImageContent := do
  let o ← decodeObj ctx j
  let typ ← reqField ctx o "type" decStr
  if typ != "image" then
    throw s!"{ctx}.type: expected \"image\", got {typ}"
  let data ← reqField ctx o "data" decStr
  let mimeType ← reqField ctx o "mimeType" decStr
  let detail ← optField ctx o "detail" decodeImageDetail
  let url ← optField ctx o "url" decStr
  let providerFile ← optField ctx o "providerFile" decJson
  pure { data, mimeType, detail, url, providerFile }

private def encodeAudioContent (x : AudioContent) : Lean.Json :=
  jsonObj [
    [
      ("type", jsonStr "audio"),
      ("data", jsonStr x.data),
      ("mimeType", jsonStr x.mimeType)
    ],
    optEntry "format" (x.format.map jsonStr),
    optEntry "sampleRate" (x.sampleRate.map jsonFloat),
    optEntry "durationSeconds" (x.durationSeconds.map jsonFloat),
    optEntry "sourcePath" (x.sourcePath.map jsonStr)
  ]

private def decodeAudioContent (ctx : String) (j : Lean.Json) : Except String AudioContent := do
  let o ← decodeObj ctx j
  let typ ← reqField ctx o "type" decStr
  if typ != "audio" then
    throw s!"{ctx}.type: expected \"audio\", got {typ}"
  let data ← reqField ctx o "data" decStr
  let mimeType ← reqField ctx o "mimeType" decStr
  let format ← optField ctx o "format" decStr
  let sampleRate ← optField ctx o "sampleRate" decFloat
  let durationSeconds ← optField ctx o "durationSeconds" decFloat
  let sourcePath ← optField ctx o "sourcePath" decStr
  pure { data, mimeType, format, sampleRate, durationSeconds, sourcePath }

/-! ## Session state types -/

private def encodeTodoItem (x : TodoItem) : Lean.Json :=
  jsonObj [
    [("content", jsonStr x.content), ("status", encodeTodoStatus x.status)],
    optEntry "details" (x.details.map jsonStr),
    optEntry "notes" (x.notes.map (jsonList jsonStr))
  ]

private def decodeTodoItem (ctx : String) (j : Lean.Json) : Except String TodoItem := do
  let o ← decodeObj ctx j
  let content ← reqField ctx o "content" decStr
  let status ← reqField ctx o "status" decodeTodoStatus
  let details ← optField ctx o "details" decStr
  let notes ← optField ctx o "notes" (decList decStr)
  pure { content, status, details, notes }

private def encodeTodoPhase (x : TodoPhase) : Lean.Json :=
  Lean.Json.mkObj [
    ("name", jsonStr x.name),
    ("tasks", jsonList encodeTodoItem x.tasks)
  ]

private def decodeTodoPhase (ctx : String) (j : Lean.Json) : Except String TodoPhase := do
  let o ← decodeObj ctx j
  let name ← reqField ctx o "name" decStr
  let tasks ← reqField ctx o "tasks" (decList decodeTodoItem)
  pure { name, tasks }

private def encodeContextUsage (x : ContextUsage) : Lean.Json :=
  Lean.Json.mkObj [
    ("tokens", jsonInt x.tokens),
    ("contextWindow", jsonInt x.contextWindow),
    ("percent", jsonFloat x.percent)
  ]

private def decodeContextUsage (ctx : String) (j : Lean.Json) : Except String ContextUsage := do
  let o ← decodeObj ctx j
  let tokens ← reqField ctx o "tokens" decInt
  let contextWindow ← reqField ctx o "contextWindow" decInt
  let percent ← reqField ctx o "percent" decFloat
  pure { tokens, contextWindow, percent }

private def encodeQueuedMessagesState (x : QueuedMessagesState) : Lean.Json :=
  jsonObj [
    [
      ("steering", jsonList jsonStr x.steering),
      ("followUp", jsonList jsonStr x.followUp)
    ],
    defaultEntry "liveSteered" (jsonInt x.liveSteered) (x.liveSteered == 0)
  ]

private def decodeQueuedMessagesState (ctx : String) (j : Lean.Json) :
    Except String QueuedMessagesState := do
  let o ← decodeObj ctx j
  let steering ← reqField ctx o "steering" (decList decStr)
  let followUp ← reqField ctx o "followUp" (decList decStr)
  let liveSteered ← defaultField ctx o "liveSteered" 0 decInt
  pure { steering, followUp, liveSteered }

private def encodeToolDescriptor (x : ToolDescriptor) : Lean.Json :=
  jsonObj [
    [("name", jsonStr x.name), ("description", jsonStr x.description)],
    optEntry "parameters" x.parameters,
    optEntry "examples" (x.examples.map (jsonList id))
  ]

private def decodeToolDescriptor (ctx : String) (j : Lean.Json) : Except String ToolDescriptor := do
  let o ← decodeObj ctx j
  let name ← reqField ctx o "name" decStr
  let description ← reqField ctx o "description" decStr
  let parameters ← optField ctx o "parameters" decJson
  let examples ← optField ctx o "examples" (decList decJson)
  pure { name, description, parameters, examples }

private def encodeGoal (x : Goal) : Lean.Json :=
  jsonObj [
    [
      ("id", jsonStr x.id),
      ("objective", jsonStr x.objective),
      ("status", encodeGoalStatus x.status),
      ("tokensUsed", jsonInt x.tokensUsed),
      ("timeUsedSeconds", jsonFloat x.timeUsedSeconds),
      ("createdAt", jsonInt x.createdAt),
      ("updatedAt", jsonInt x.updatedAt)
    ],
    optEntry "tokenBudget" (x.tokenBudget.map jsonInt)
  ]

private def decodeGoal (ctx : String) (j : Lean.Json) : Except String Goal := do
  let o ← decodeObj ctx j
  let id ← reqField ctx o "id" decStr
  let objective ← reqField ctx o "objective" decStr
  let status ← reqField ctx o "status" decodeGoalStatus
  let tokenBudget ← optField ctx o "tokenBudget" decInt
  let tokensUsed ← reqField ctx o "tokensUsed" decInt
  let timeUsedSeconds ← reqField ctx o "timeUsedSeconds" decFloat
  let createdAt ← reqField ctx o "createdAt" decInt
  let updatedAt ← reqField ctx o "updatedAt" decInt
  pure {
    id, objective, status, tokenBudget, tokensUsed, timeUsedSeconds, createdAt, updatedAt
  }

private def encodeGoalModeState (x : GoalModeState) : Lean.Json :=
  jsonObj [
    [
      ("enabled", jsonBool x.enabled),
      ("mode", encodeGoalMode x.mode),
      ("goal", encodeGoal x.goal)
    ],
    optEntry "reason" (x.reason.map encodeGoalModeReason)
  ]

private def decodeGoalModeState (ctx : String) (j : Lean.Json) : Except String GoalModeState := do
  let o ← decodeObj ctx j
  let enabled ← reqField ctx o "enabled" decBool
  let mode ← reqField ctx o "mode" decodeGoalMode
  let reason ← optField ctx o "reason" decodeGoalModeReason
  let goal ← reqField ctx o "goal" decodeGoal
  pure { enabled, mode, reason, goal }

private def encodeGoalResult (x : GoalResult) : Lean.Json :=
  Lean.Json.mkObj [
    ("goal", jsonNullable encodeGoal x.goal),
    ("state", jsonNullable encodeGoalModeState x.state)
  ]

private def decodeGoalResult (ctx : String) (j : Lean.Json) : Except String GoalResult := do
  let o ← decodeObj ctx j
  let goal ← nullableReqField ctx o "goal" decodeGoal
  let state ← nullableReqField ctx o "state" decodeGoalModeState
  pure { goal, state }

private def encodeUsageLimitState : UsageLimitState → Lean.Json
  | .lowPriority resetsAtSec allowanceLeftPercent =>
      jsonObj [
        [("stage", jsonStr "low_priority"), ("resetsAtSec", jsonFloat resetsAtSec)],
        optEntry "allowanceLeftPercent" (allowanceLeftPercent.map jsonInt)
      ]
  | .wrapUp resetsAtSec extraUsage =>
      jsonObj [
        [("stage", jsonStr "wrap_up"), ("extraUsage", jsonBool extraUsage)],
        optEntry "resetsAtSec" (resetsAtSec.map jsonFloat)
      ]

private def decodeUsageLimitState (ctx : String) (j : Lean.Json) :
    Except String UsageLimitState := do
  let o ← decodeObj ctx j
  let stage ← reqField ctx o "stage" decStr
  match stage with
  | "low_priority" => do
      let resetsAtSec ← reqField ctx o "resetsAtSec" decFloat
      let allowanceLeftPercent ← optField ctx o "allowanceLeftPercent" decInt
      pure (.lowPriority resetsAtSec allowanceLeftPercent)
  | "wrap_up" => do
      let resetsAtSec ← optField ctx o "resetsAtSec" decFloat
      let extraUsage ← reqField ctx o "extraUsage" decBool
      pure (.wrapUp resetsAtSec extraUsage)
  | _ => throw s!"{ctx}.stage: unknown stage {stage}"

private def encodeSessionState (x : SessionState) : Lean.Json :=
  jsonObj [
    optEntry "model" (x.model.map encodeModelInfo),
    optEntry "thinkingLevel" (x.thinkingLevel.map encodeThinkingLevel),
    optEntry "configuredThinkingLevel" (x.configuredThinkingLevel.map encodeConfiguredThinkingLevel),
    optEntry "thinkingLevels" (x.thinkingLevels.map (jsonList encodeConfiguredThinkingLevel)),
    defaultEntry "isStreaming" (jsonBool x.isStreaming) (x.isStreaming == false),
    defaultEntry "isCompacting" (jsonBool x.isCompacting) (x.isCompacting == false),
    defaultEntry "steeringMode" (encodeQueueMode x.steeringMode) (x.steeringMode == .oneAtATime),
    defaultEntry "followUpMode" (encodeQueueMode x.followUpMode) (x.followUpMode == .oneAtATime),
    defaultEntry "interruptMode" (encodeInterruptMode x.interruptMode) (x.interruptMode == .immediate),
    optEntry "continueShortcuts" (x.continueShortcuts.map (jsonList jsonStr)),
    optEntry "sessionFile" (x.sessionFile.map jsonStr),
    [("sessionId", jsonStr x.sessionId)],
    optEntry "sessionName" (x.sessionName.map jsonStr),
    defaultEntry "autoCompactionEnabled" (jsonBool x.autoCompactionEnabled)
      (x.autoCompactionEnabled == false),
    defaultEntry "fastModeEnabled" (jsonBool x.fastModeEnabled) (x.fastModeEnabled == false),
    defaultEntry "fastModeActive" (jsonBool x.fastModeActive) (x.fastModeActive == false),
    defaultEntry "slowModeSupported" (jsonBool x.slowModeSupported)
      (x.slowModeSupported == false),
    defaultEntry "slowModeEnabled" (jsonBool x.slowModeEnabled) (x.slowModeEnabled == false),
    optEntry "slowModeScope" (x.slowModeScope.map encodeSlowModeScope),
    optEntry "usageLimit" (x.usageLimit.map encodeUsageLimitState),
    defaultEntry "tokensPerSecond" (jsonNullable jsonFloat x.tokensPerSecond)
      (x.tokensPerSecond.isNone),
    defaultEntry "messageCount" (jsonInt x.messageCount) (x.messageCount == 0),
    defaultEntry "queuedMessageCount" (jsonInt x.queuedMessageCount) (x.queuedMessageCount == 0),
    defaultEntry "hasPendingAsyncWork" (jsonBool x.hasPendingAsyncWork)
      (x.hasPendingAsyncWork == false),
    defaultEntry "isSettled" (jsonBool x.isSettled) (x.isSettled == false),
    defaultEntry "queuedMessages" (encodeQueuedMessagesState x.queuedMessages)
      (x.queuedMessages == { steering := [], followUp := [], liveSteered := 0 }),
    defaultEntry "todoPhases" (jsonList encodeTodoPhase x.todoPhases) (x.todoPhases.isEmpty),
    defaultEntry "systemPrompt" (jsonList jsonStr x.systemPrompt) (x.systemPrompt.isEmpty),
    defaultEntry "dumpTools" (jsonList encodeToolDescriptor x.dumpTools) (x.dumpTools.isEmpty),
    optEntry "contextUsage" (x.contextUsage.map encodeContextUsage),
    defaultEntry "goal" (jsonNullable encodeGoalModeState x.goal) (x.goal.isNone)
  ]

private def decodeSessionState (ctx : String) (j : Lean.Json) : Except String SessionState := do
  let o ← decodeObj ctx j
  let model ← optField ctx o "model" decodeModelInfo
  let thinkingLevel ← optField ctx o "thinkingLevel" decodeThinkingLevel
  let configuredThinkingLevel ← optField ctx o "configuredThinkingLevel"
    decodeConfiguredThinkingLevel
  let thinkingLevels ← optField ctx o "thinkingLevels" (decList decodeConfiguredThinkingLevel)
  let isStreaming ← defaultField ctx o "isStreaming" false decBool
  let isCompacting ← defaultField ctx o "isCompacting" false decBool
  let steeringMode ← defaultField ctx o "steeringMode" .oneAtATime decodeQueueMode
  let followUpMode ← defaultField ctx o "followUpMode" .oneAtATime decodeQueueMode
  let interruptMode ← defaultField ctx o "interruptMode" .immediate decodeInterruptMode
  let continueShortcuts ← optField ctx o "continueShortcuts" (decList decStr)
  let sessionFile ← optField ctx o "sessionFile" decStr
  let sessionId ← reqField ctx o "sessionId" decStr
  let sessionName ← optField ctx o "sessionName" decStr
  let autoCompactionEnabled ← defaultField ctx o "autoCompactionEnabled" false decBool
  let fastModeEnabled ← defaultField ctx o "fastModeEnabled" false decBool
  let fastModeActive ← defaultField ctx o "fastModeActive" false decBool
  let slowModeSupported ← defaultField ctx o "slowModeSupported" false decBool
  let slowModeEnabled ← defaultField ctx o "slowModeEnabled" false decBool
  let slowModeScope ← optField ctx o "slowModeScope" decodeSlowModeScope
  let usageLimit ← optField ctx o "usageLimit" decodeUsageLimitState
  let tokensPerSecond ← absentNullableField ctx o "tokensPerSecond" decFloat
  let messageCount ← defaultField ctx o "messageCount" 0 decInt
  let queuedMessageCount ← defaultField ctx o "queuedMessageCount" 0 decInt
  let hasPendingAsyncWork ← defaultField ctx o "hasPendingAsyncWork" false decBool
  let isSettled ← defaultField ctx o "isSettled" false decBool
  let queuedMessages ← defaultField ctx o "queuedMessages"
    { steering := [], followUp := [], liveSteered := 0 } decodeQueuedMessagesState
  let todoPhases ← defaultField ctx o "todoPhases" [] (decList decodeTodoPhase)
  let systemPrompt ← defaultField ctx o "systemPrompt" [] (decList decStr)
  let dumpTools ← defaultField ctx o "dumpTools" [] (decList decodeToolDescriptor)
  let contextUsage ← optField ctx o "contextUsage" decodeContextUsage
  let goal ← absentNullableField ctx o "goal" decodeGoalModeState
  pure {
    model, thinkingLevel, configuredThinkingLevel, thinkingLevels, isStreaming, isCompacting,
    steeringMode, followUpMode, interruptMode, continueShortcuts, sessionFile, sessionId,
    sessionName, autoCompactionEnabled, fastModeEnabled, fastModeActive, slowModeSupported,
    slowModeEnabled, slowModeScope, usageLimit, tokensPerSecond, messageCount,
    queuedMessageCount, hasPendingAsyncWork, isSettled, queuedMessages, todoPhases,
    systemPrompt, dumpTools, contextUsage, goal
  }

/-! ## Session statistics and slash command types -/

private def encodeTokenUsage (x : TokenUsage) : Lean.Json :=
  jsonObj [
    [
      ("input", jsonInt x.input),
      ("output", jsonInt x.output),
      ("cacheRead", jsonInt x.cacheRead),
      ("cacheWrite", jsonInt x.cacheWrite),
      ("total", jsonInt x.total)
    ],
    defaultEntry "reasoning" (jsonInt x.reasoning) (x.reasoning == 0)
  ]

private def decodeTokenUsage (ctx : String) (j : Lean.Json) : Except String TokenUsage := do
  let o ← decodeObj ctx j
  let input ← reqField ctx o "input" decInt
  let output ← reqField ctx o "output" decInt
  let reasoning ← defaultField ctx o "reasoning" 0 decInt
  let cacheRead ← reqField ctx o "cacheRead" decInt
  let cacheWrite ← reqField ctx o "cacheWrite" decInt
  let total ← reqField ctx o "total" decInt
  pure { input, output, reasoning, cacheRead, cacheWrite, total }

private def encodeSessionCredits (x : SessionCredits) : Lean.Json :=
  Lean.Json.mkObj [
    ("cost", jsonFloat x.cost),
    ("committedCost", jsonFloat x.committedCost),
    ("acuCost", jsonFloat x.acuCost)
  ]

private def decodeSessionCredits (ctx : String) (j : Lean.Json) : Except String SessionCredits := do
  let o ← decodeObj ctx j
  let cost ← reqField ctx o "cost" decFloat
  let committedCost ← reqField ctx o "committedCost" decFloat
  let acuCost ← reqField ctx o "acuCost" decFloat
  pure { cost, committedCost, acuCost }

private def encodeSessionAiu (x : SessionAiu) : Lean.Json :=
  Lean.Json.mkObj [
    ("nano", jsonFloat x.nano),
    ("unknownCalls", jsonInt x.unknownCalls)
  ]

private def decodeSessionAiu (ctx : String) (j : Lean.Json) : Except String SessionAiu := do
  let o ← decodeObj ctx j
  let nano ← reqField ctx o "nano" decFloat
  let unknownCalls ← reqField ctx o "unknownCalls" decInt
  pure { nano, unknownCalls }

private def encodeSessionStats (x : SessionStats) : Lean.Json :=
  jsonObj [
    [
      ("sessionId", jsonStr x.sessionId),
      ("userMessages", jsonInt x.userMessages),
      ("assistantMessages", jsonInt x.assistantMessages),
      ("toolCalls", jsonInt x.toolCalls),
      ("toolResults", jsonInt x.toolResults),
      ("totalMessages", jsonInt x.totalMessages),
      ("tokens", encodeTokenUsage x.tokens),
      ("premiumRequests", jsonFloat x.premiumRequests),
      ("cost", jsonFloat x.cost)
    ],
    optEntry "sessionFile" (x.sessionFile.map jsonStr),
    optEntry "credits" (x.credits.map encodeSessionCredits),
    optEntry "tokensMissingCalls" (x.tokensMissingCalls.map jsonInt),
    optEntry "aiu" (x.aiu.map encodeSessionAiu),
    optEntry "routedModels" (x.routedModels.map encodeFloatMap),
    optEntry "editRejections" (x.editRejections.map encodeIntMap),
    optEntry "contextUsage" (x.contextUsage.map encodeContextUsage)
  ]

private def decodeSessionStats (ctx : String) (j : Lean.Json) : Except String SessionStats := do
  let o ← decodeObj ctx j
  let sessionFile ← optField ctx o "sessionFile" decStr
  let sessionId ← reqField ctx o "sessionId" decStr
  let userMessages ← reqField ctx o "userMessages" decInt
  let assistantMessages ← reqField ctx o "assistantMessages" decInt
  let toolCalls ← reqField ctx o "toolCalls" decInt
  let toolResults ← reqField ctx o "toolResults" decInt
  let totalMessages ← reqField ctx o "totalMessages" decInt
  let tokens ← reqField ctx o "tokens" decodeTokenUsage
  let premiumRequests ← reqField ctx o "premiumRequests" decFloat
  let cost ← reqField ctx o "cost" decFloat
  let credits ← optField ctx o "credits" decodeSessionCredits
  let tokensMissingCalls ← optField ctx o "tokensMissingCalls" decInt
  let aiu ← optField ctx o "aiu" decodeSessionAiu
  let routedModels ← optField ctx o "routedModels" decodeFloatMap
  let editRejections ← optField ctx o "editRejections" decodeIntMap
  let contextUsage ← optField ctx o "contextUsage" decodeContextUsage
  pure {
    sessionFile, sessionId, userMessages, assistantMessages, toolCalls, toolResults,
    totalMessages, tokens, premiumRequests, cost, credits, tokensMissingCalls, aiu,
    routedModels, editRejections, contextUsage
  }

private def encodeSlashCommandInput (x : SlashCommandInput) : Lean.Json :=
  jsonObj [optEntry "hint" (x.hint.map jsonStr)]

private def decodeSlashCommandInput (ctx : String) (j : Lean.Json) :
    Except String SlashCommandInput := do
  let o ← decodeObj ctx j
  let hint ← optField ctx o "hint" decStr
  pure { hint }

private def encodeSlashSubcommand (x : SlashSubcommand) : Lean.Json :=
  jsonObj [
    [("name", jsonStr x.name)],
    optEntry "description" (x.description.map jsonStr),
    optEntry "usage" (x.usage.map jsonStr)
  ]

private def decodeSlashSubcommand (ctx : String) (j : Lean.Json) : Except String SlashSubcommand := do
  let o ← decodeObj ctx j
  let name ← reqField ctx o "name" decStr
  let description ← optField ctx o "description" decStr
  let usage ← optField ctx o "usage" decStr
  pure { name, description, usage }

private def encodeAvailableSlashCommand (x : AvailableSlashCommand) : Lean.Json :=
  jsonObj [
    [("name", jsonStr x.name), ("source", encodeSlashCommandSource x.source)],
    optEntry "aliases" (x.aliases.map (jsonList jsonStr)),
    optEntry "description" (x.description.map jsonStr),
    optEntry "input" (x.input.map encodeSlashCommandInput),
    optEntry "subcommands" (x.subcommands.map (jsonList encodeSlashSubcommand))
  ]

private def decodeAvailableSlashCommand (ctx : String) (j : Lean.Json) :
    Except String AvailableSlashCommand := do
  let o ← decodeObj ctx j
  let name ← reqField ctx o "name" decStr
  let aliases ← optField ctx o "aliases" (decList decStr)
  let description ← optField ctx o "description" decStr
  let input ← optField ctx o "input" decodeSlashCommandInput
  let subcommands ← optField ctx o "subcommands" (decList decodeSlashSubcommand)
  let source ← reqField ctx o "source" decodeSlashCommandSource
  pure { name, aliases, description, input, subcommands, source }

/-! ## Host bridge definition types -/

private def encodeHostToolDefinition (x : HostToolDefinition) : Lean.Json :=
  jsonObj [
    [
      ("name", jsonStr x.name),
      ("description", jsonStr x.description),
      ("parameters", x.parameters)
    ],
    optEntry "label" (x.label.map jsonStr),
    optEntry "hidden" (x.hidden.map jsonBool),
    optEntry "loadMode" (x.loadMode.map encodeToolLoadMode),
    optEntry "readsSkillUris" (x.readsSkillUris.map jsonBool)
  ]

private def decodeHostToolDefinition (ctx : String) (j : Lean.Json) :
    Except String HostToolDefinition := do
  let o ← decodeObj ctx j
  let name ← reqField ctx o "name" decStr
  let label ← optField ctx o "label" decStr
  let description ← reqField ctx o "description" decStr
  let parameters ← reqField ctx o "parameters" decJson
  let hidden ← optField ctx o "hidden" decBool
  let loadMode ← optField ctx o "loadMode" decodeToolLoadMode
  let readsSkillUris ← optField ctx o "readsSkillUris" decBool
  pure { name, label, description, parameters, hidden, loadMode, readsSkillUris }

private def encodeHostUriSchemeDefinition (x : HostUriSchemeDefinition) : Lean.Json :=
  jsonObj [
    [("scheme", jsonStr x.scheme)],
    optEntry "description" (x.description.map jsonStr),
    optEntry "writable" (x.writable.map jsonBool),
    optEntry "immutable" (x.immutable.map jsonBool)
  ]

private def decodeHostUriSchemeDefinition (ctx : String) (j : Lean.Json) :
    Except String HostUriSchemeDefinition := do
  let o ← decodeObj ctx j
  let scheme ← reqField ctx o "scheme" decStr
  let description ← optField ctx o "description" decStr
  let writable ← optField ctx o "writable" decBool
  let immutable ← optField ctx o "immutable" decBool
  pure { scheme, description, writable, immutable }

/-! ## Shell and subagent result types -/

private def encodePublishedShellJob (x : PublishedShellJob) : Lean.Json :=
  jsonObj [
    [
      ("id", jsonStr x.id),
      ("token", jsonInt x.token),
      ("label", jsonStr x.label),
      ("observeOnly", jsonBool x.observeOnly),
      ("streams", jsonBool x.streams)
    ],
    optEntry "pid" (x.pid.map jsonInt),
    optEntry "deadlineAt" (x.deadlineAt.map jsonFloat)
  ]

private def decodePublishedShellJob (ctx : String) (j : Lean.Json) :
    Except String PublishedShellJob := do
  let o ← decodeObj ctx j
  let id ← reqField ctx o "id" decStr
  let token ← reqField ctx o "token" decInt
  let label ← reqField ctx o "label" decStr
  let pid ← optField ctx o "pid" decInt
  let deadlineAt ← optField ctx o "deadlineAt" decFloat
  let observeOnly ← reqField ctx o "observeOnly" decBool
  let streams ← reqField ctx o "streams" decBool
  pure { id, token, label, pid, deadlineAt, observeOnly, streams }

private def encodeShellForkOutcome (x : ShellForkOutcome) : Lean.Json :=
  Lean.Json.mkObj [
    ("carried", jsonBool x.carried),
    ("jobs", jsonBool x.jobs)
  ]

private def decodeShellForkOutcome (ctx : String) (j : Lean.Json) :
    Except String ShellForkOutcome := do
  let o ← decodeObj ctx j
  let carried ← reqField ctx o "carried" decBool
  let jobs ← reqField ctx o "jobs" decBool
  pure { carried, jobs }

private def encodeLineRange (x : LineRange) : Lean.Json :=
  Lean.Json.mkObj [
    ("first", jsonInt x.first),
    ("last", jsonInt x.last)
  ]

private def decodeLineRange (ctx : String) (j : Lean.Json) : Except String LineRange := do
  let o ← decodeObj ctx j
  let first ← reqField ctx o "first" decInt
  let last ← reqField ctx o "last" decInt
  pure { first, last }

private def encodeBashResult (x : BashResult) : Lean.Json :=
  jsonObj [
    [
      ("output", jsonStr x.output),
      ("cancelled", jsonBool x.cancelled),
      ("truncated", jsonBool x.truncated),
      ("totalLines", jsonInt x.totalLines),
      ("totalBytes", jsonInt x.totalBytes),
      ("outputLines", jsonInt x.outputLines),
      ("outputBytes", jsonInt x.outputBytes)
    ],
    optEntry "backgroundJobs" (x.backgroundJobs.map (jsonList encodePublishedShellJob)),
    optEntry "exitCode" (x.exitCode.map jsonInt),
    optEntry "timedOut" (x.timedOut.map jsonBool),
    optEntry "outputIncomplete" (x.outputIncomplete.map jsonBool),
    optEntry "artifactId" (x.artifactId.map jsonStr),
    optEntry "artifactElidedBytes" (x.artifactElidedBytes.map jsonInt),
    optEntry "elidedBytes" (x.elidedBytes.map jsonInt),
    optEntry "elidedLines" (x.elidedLines.map jsonInt),
    optEntry "columnDroppedBytes" (x.columnDroppedBytes.map jsonInt),
    optEntry "columnTruncatedLines" (x.columnTruncatedLines.map jsonInt),
    optEntry "columnTruncatedRange" (x.columnTruncatedRange.map encodeLineRange),
    optEntry "columnMax" (x.columnMax.map jsonInt),
    optEntry "artifactError" x.artifactError,
    optEntry "minimized" x.minimized,
    optEntry "workingDir" (x.workingDir.map jsonStr),
    optEntry "movedCwd" (x.movedCwd.map jsonBool),
    optEntry "errexit" (x.errexit.map jsonBool),
    optEntry "exited" (x.exited.map jsonBool),
    optEntry "images" (x.images.map (jsonList encodeImageContent)),
    optEntry "trace" x.trace,
    optEntry "fork" (x.fork.map encodeShellForkOutcome)
  ]

private def decodeBashResult (ctx : String) (j : Lean.Json) : Except String BashResult := do
  let o ← decodeObj ctx j
  let backgroundJobs ← optField ctx o "backgroundJobs" (decList decodePublishedShellJob)
  let output ← reqField ctx o "output" decStr
  let exitCode ← optField ctx o "exitCode" decInt
  let cancelled ← reqField ctx o "cancelled" decBool
  let timedOut ← optField ctx o "timedOut" decBool
  let outputIncomplete ← optField ctx o "outputIncomplete" decBool
  let truncated ← reqField ctx o "truncated" decBool
  let totalLines ← reqField ctx o "totalLines" decInt
  let totalBytes ← reqField ctx o "totalBytes" decInt
  let outputLines ← reqField ctx o "outputLines" decInt
  let outputBytes ← reqField ctx o "outputBytes" decInt
  let artifactId ← optField ctx o "artifactId" decStr
  let artifactElidedBytes ← optField ctx o "artifactElidedBytes" decInt
  let elidedBytes ← optField ctx o "elidedBytes" decInt
  let elidedLines ← optField ctx o "elidedLines" decInt
  let columnDroppedBytes ← optField ctx o "columnDroppedBytes" decInt
  let columnTruncatedLines ← optField ctx o "columnTruncatedLines" decInt
  let columnTruncatedRange ← optField ctx o "columnTruncatedRange" decodeLineRange
  let columnMax ← optField ctx o "columnMax" decInt
  let artifactError ← optField ctx o "artifactError" decJson
  let minimized ← optField ctx o "minimized" decJson
  let workingDir ← optField ctx o "workingDir" decStr
  let movedCwd ← optField ctx o "movedCwd" decBool
  let errexit ← optField ctx o "errexit" decBool
  let exited ← optField ctx o "exited" decBool
  let images ← optField ctx o "images" (decList decodeImageContent)
  let trace ← optField ctx o "trace" decJson
  let fork ← optField ctx o "fork" decodeShellForkOutcome
  pure {
    backgroundJobs, output, exitCode, cancelled, timedOut, outputIncomplete, truncated,
    totalLines, totalBytes, outputLines, outputBytes, artifactId, artifactElidedBytes,
    elidedBytes, elidedLines, columnDroppedBytes, columnTruncatedLines,
    columnTruncatedRange, columnMax, artifactError, minimized, workingDir, movedCwd,
    errexit, exited, images, trace, fork
  }

private def encodeSubagentSnapshot (x : SubagentSnapshot) : Lean.Json :=
  jsonObj [
    [
      ("id", jsonStr x.id),
      ("index", jsonInt x.index),
      ("agent", jsonStr x.agent),
      ("agentSource", encodeAgentSource x.agentSource),
      ("status", encodeSubagentStatus x.status),
      ("lastUpdate", jsonInt x.lastUpdate)
    ],
    optEntry "description" (x.description.map jsonStr),
    optEntry "task" (x.task.map jsonStr),
    optEntry "assignment" (x.assignment.map jsonStr),
    optEntry "sessionFile" (x.sessionFile.map jsonStr),
    optEntry "progress" x.progress,
    optEntry "parentToolCallId" (x.parentToolCallId.map jsonStr)
  ]

private def decodeSubagentSnapshot (ctx : String) (j : Lean.Json) :
    Except String SubagentSnapshot := do
  let o ← decodeObj ctx j
  let id ← reqField ctx o "id" decStr
  let index ← reqField ctx o "index" decInt
  let agent ← reqField ctx o "agent" decStr
  let agentSource ← reqField ctx o "agentSource" decodeAgentSource
  let description ← optField ctx o "description" decStr
  let status ← reqField ctx o "status" decodeSubagentStatus
  let task ← optField ctx o "task" decStr
  let assignment ← optField ctx o "assignment" decStr
  let sessionFile ← optField ctx o "sessionFile" decStr
  let lastUpdate ← reqField ctx o "lastUpdate" decInt
  let progress ← optField ctx o "progress" decJson
  let parentToolCallId ← optField ctx o "parentToolCallId" decStr
  pure {
    id, index, agent, agentSource, description, status, task, assignment, sessionFile,
    lastUpdate, progress, parentToolCallId
  }

/-! ## Response result types -/

private def encodePromptAck (x : PromptAck) : Lean.Json :=
  jsonObj [optEntry "agentInvoked" (x.agentInvoked.map jsonBool)]

private def decodePromptAck (ctx : String) (j : Lean.Json) : Except String PromptAck := do
  let o ← decodeObj ctx j
  let agentInvoked ← optField ctx o "agentInvoked" decBool
  pure { agentInvoked }

private def encodeFastModeResult (x : FastModeResult) : Lean.Json :=
  Lean.Json.mkObj [
    ("enabled", jsonBool x.enabled),
    ("active", jsonBool x.active)
  ]

private def decodeFastModeResult (ctx : String) (j : Lean.Json) : Except String FastModeResult := do
  let o ← decodeObj ctx j
  let enabled ← reqField ctx o "enabled" decBool
  let active ← reqField ctx o "active" decBool
  pure { enabled, active }

private def encodeCancellationResult (x : CancellationResult) : Lean.Json :=
  Lean.Json.mkObj [("cancelled", jsonBool x.cancelled)]

private def decodeCancellationResult (ctx : String) (j : Lean.Json) :
    Except String CancellationResult := do
  let o ← decodeObj ctx j
  let cancelled ← reqField ctx o "cancelled" decBool
  pure { cancelled }

private def encodeOpenSessionResult (x : OpenSessionResult) : Lean.Json :=
  jsonObj [
    [
      ("cancelled", jsonBool x.cancelled),
      ("resumed", jsonBool x.resumed),
      ("sessionId", jsonStr x.sessionId)
    ],
    optEntry "sessionFile" (x.sessionFile.map jsonStr)
  ]

private def decodeOpenSessionResult (ctx : String) (j : Lean.Json) :
    Except String OpenSessionResult := do
  let o ← decodeObj ctx j
  let cancelled ← reqField ctx o "cancelled" decBool
  let resumed ← reqField ctx o "resumed" decBool
  let sessionId ← reqField ctx o "sessionId" decStr
  let sessionFile ← optField ctx o "sessionFile" decStr
  pure { cancelled, resumed, sessionId, sessionFile }

private def encodeRemoveQueuedMessageResult (x : RemoveQueuedMessageResult) : Lean.Json :=
  jsonObj [
    [("removed", jsonBool x.removed)],
    optEntry "images" (x.images.map (jsonList encodeImageContent)),
    optEntry "imagesDropped" (x.imagesDropped.map jsonBool)
  ]

private def decodeRemoveQueuedMessageResult (ctx : String) (j : Lean.Json) :
    Except String RemoveQueuedMessageResult := do
  let o ← decodeObj ctx j
  let removed ← reqField ctx o "removed" decBool
  let images ← optField ctx o "images" (decList decodeImageContent)
  let imagesDropped ← optField ctx o "imagesDropped" decBool
  pure { removed, images, imagesDropped }

private def encodePromoteQueuedMessageResult (x : PromoteQueuedMessageResult) : Lean.Json :=
  Lean.Json.mkObj [("promoted", jsonBool x.promoted)]

private def decodePromoteQueuedMessageResult (ctx : String) (j : Lean.Json) :
    Except String PromoteQueuedMessageResult := do
  let o ← decodeObj ctx j
  let promoted ← reqField ctx o "promoted" decBool
  pure { promoted }

private def encodeRestoredQueuedMessage (x : RestoredQueuedMessage) : Lean.Json :=
  jsonObj [
    [("text", jsonStr x.text)],
    optEntry "richText" x.richText,
    optEntry "images" (x.images.map (jsonList encodeImageContent)),
    optEntry "audios" (x.audios.map (jsonList encodeAudioContent))
  ]

private def decodeRestoredQueuedMessage (ctx : String) (j : Lean.Json) :
    Except String RestoredQueuedMessage := do
  let o ← decodeObj ctx j
  let text ← reqField ctx o "text" decStr
  let richText ← optField ctx o "richText" decJson
  let images ← optField ctx o "images" (decList decodeImageContent)
  let audios ← optField ctx o "audios" (decList decodeAudioContent)
  pure { text, richText, images, audios }

private def encodeAbortAndRestoreQueueResult (x : AbortAndRestoreQueueResult) : Lean.Json :=
  jsonObj [
    [
      ("steering", jsonList encodeRestoredQueuedMessage x.steering),
      ("followUp", jsonList encodeRestoredQueuedMessage x.followUp)
    ],
    optEntry "imagesDropped" (x.imagesDropped.map jsonBool),
    optEntry "truncated" (x.truncated.map jsonBool)
  ]

private def decodeAbortAndRestoreQueueResult (ctx : String) (j : Lean.Json) :
    Except String AbortAndRestoreQueueResult := do
  let o ← decodeObj ctx j
  let steering ← reqField ctx o "steering" (decList decodeRestoredQueuedMessage)
  let followUp ← reqField ctx o "followUp" (decList decodeRestoredQueuedMessage)
  let imagesDropped ← optField ctx o "imagesDropped" decBool
  let truncated ← optField ctx o "truncated" decBool
  pure { steering, followUp, imagesDropped, truncated }

private def encodeThinkingLevelCycleResult (x : ThinkingLevelCycleResult) : Lean.Json :=
  Lean.Json.mkObj [("level", encodeEffort x.level)]

private def decodeThinkingLevelCycleResult (ctx : String) (j : Lean.Json) :
    Except String ThinkingLevelCycleResult := do
  let o ← decodeObj ctx j
  let level ← reqField ctx o "level" decodeEffort
  pure { level }

/-! ## Typed command parameters -/

private def encodeNegotiateProtocolParams (x : NegotiateProtocolParams) : List (String × Lean.Json) :=
  [("protocolVersion", jsonInt x.protocolVersion)]

private def decodeNegotiateProtocolParams (ctx : String) (o : JObject) :
    Except String NegotiateProtocolParams := do
  let protocolVersion ← reqField ctx o "protocolVersion" decInt
  pure { protocolVersion }

private def encodePromptParams (x : PromptParams) : List (String × Lean.Json) :=
  [("message", jsonStr x.message)]
  ++ optEntry "images" (x.images.map (jsonList encodeImageContent))
  ++ optEntry "streamingBehavior" (x.streamingBehavior.map encodeStreamingBehavior)

private def decodePromptParams (ctx : String) (o : JObject) : Except String PromptParams := do
  let message ← reqField ctx o "message" decStr
  let images ← optField ctx o "images" (decList decodeImageContent)
  let streamingBehavior ← optField ctx o "streamingBehavior" decodeStreamingBehavior
  pure { message, images, streamingBehavior }

private def encodeSteerParams (x : SteerParams) : List (String × Lean.Json) :=
  [("message", jsonStr x.message)]
  ++ optEntry "images" (x.images.map (jsonList encodeImageContent))

private def decodeSteerParams (ctx : String) (o : JObject) : Except String SteerParams := do
  let message ← reqField ctx o "message" decStr
  let images ← optField ctx o "images" (decList decodeImageContent)
  pure { message, images }

private def encodeFollowUpParams (x : FollowUpParams) : List (String × Lean.Json) :=
  [("message", jsonStr x.message)]
  ++ optEntry "images" (x.images.map (jsonList encodeImageContent))

private def decodeFollowUpParams (ctx : String) (o : JObject) : Except String FollowUpParams := do
  let message ← reqField ctx o "message" decStr
  let images ← optField ctx o "images" (decList decodeImageContent)
  pure { message, images }

private def encodeRemoveQueuedMessageParams (x : RemoveQueuedMessageParams) :
    List (String × Lean.Json) :=
  [("message", jsonStr x.message), ("queue", encodeQueuedMessageQueue x.queue)]

private def decodeRemoveQueuedMessageParams (ctx : String) (o : JObject) :
    Except String RemoveQueuedMessageParams := do
  let message ← reqField ctx o "message" decStr
  let queue ← reqField ctx o "queue" decodeQueuedMessageQueue
  pure { message, queue }

private def encodePromoteQueuedMessageParams (x : PromoteQueuedMessageParams) :
    List (String × Lean.Json) :=
  [("message", jsonStr x.message)]

private def decodePromoteQueuedMessageParams (ctx : String) (o : JObject) :
    Except String PromoteQueuedMessageParams := do
  let message ← reqField ctx o "message" decStr
  pure { message }

private def encodeAbortAndPromptParams (x : AbortAndPromptParams) : List (String × Lean.Json) :=
  [("message", jsonStr x.message)]
  ++ optEntry "images" (x.images.map (jsonList encodeImageContent))

private def decodeAbortAndPromptParams (ctx : String) (o : JObject) :
    Except String AbortAndPromptParams := do
  let message ← reqField ctx o "message" decStr
  let images ← optField ctx o "images" (decList decodeImageContent)
  pure { message, images }

private def encodeSetFastModeParams (x : SetFastModeParams) : List (String × Lean.Json) :=
  [("enabled", jsonBool x.enabled)]

private def decodeSetFastModeParams (ctx : String) (o : JObject) :
    Except String SetFastModeParams := do
  let enabled ← reqField ctx o "enabled" decBool
  pure { enabled }

private def encodeSetSlowModeParams (x : SetSlowModeParams) : List (String × Lean.Json) :=
  [("enabled", jsonBool x.enabled)]

private def decodeSetSlowModeParams (ctx : String) (o : JObject) :
    Except String SetSlowModeParams := do
  let enabled ← reqField ctx o "enabled" decBool
  pure { enabled }

private def encodeSetSteeringModeParams (x : SetSteeringModeParams) :
    List (String × Lean.Json) :=
  [("mode", encodeQueueMode x.mode)]

private def decodeSetSteeringModeParams (ctx : String) (o : JObject) :
    Except String SetSteeringModeParams := do
  let mode ← reqField ctx o "mode" decodeQueueMode
  pure { mode }

private def encodeSetFollowUpModeParams (x : SetFollowUpModeParams) :
    List (String × Lean.Json) :=
  [("mode", encodeQueueMode x.mode)]

private def decodeSetFollowUpModeParams (ctx : String) (o : JObject) :
    Except String SetFollowUpModeParams := do
  let mode ← reqField ctx o "mode" decodeQueueMode
  pure { mode }

private def encodeSetInterruptModeParams (x : SetInterruptModeParams) :
    List (String × Lean.Json) :=
  [("mode", encodeInterruptMode x.mode)]

private def decodeSetInterruptModeParams (ctx : String) (o : JObject) :
    Except String SetInterruptModeParams := do
  let mode ← reqField ctx o "mode" decodeInterruptMode
  pure { mode }

private def encodeSetAutoCompactionParams (x : SetAutoCompactionParams) :
    List (String × Lean.Json) :=
  [("enabled", jsonBool x.enabled)]

private def decodeSetAutoCompactionParams (ctx : String) (o : JObject) :
    Except String SetAutoCompactionParams := do
  let enabled ← reqField ctx o "enabled" decBool
  pure { enabled }

private def encodeSetCacheWarmingParams (x : SetCacheWarmingParams) :
    List (String × Lean.Json) :=
  [("mode", encodeCacheWarmingMode x.mode)]

private def decodeSetCacheWarmingParams (ctx : String) (o : JObject) :
    Except String SetCacheWarmingParams := do
  let mode ← reqField ctx o "mode" decodeCacheWarmingMode
  pure { mode }

private def encodeSetAutoRetryParams (x : SetAutoRetryParams) : List (String × Lean.Json) :=
  [("enabled", jsonBool x.enabled)]

private def decodeSetAutoRetryParams (ctx : String) (o : JObject) :
    Except String SetAutoRetryParams := do
  let enabled ← reqField ctx o "enabled" decBool
  pure { enabled }

private def encodeSetThinkingLevelParams (x : SetThinkingLevelParams) :
    List (String × Lean.Json) :=
  [("level", encodeConfiguredThinkingLevel x.level)]

private def decodeSetThinkingLevelParams (ctx : String) (o : JObject) :
    Except String SetThinkingLevelParams := do
  let level ← reqField ctx o "level" decodeConfiguredThinkingLevel
  pure { level }

private def encodeSetAskDialogParams (x : SetAskDialogParams) : List (String × Lean.Json) :=
  [("enabled", jsonBool x.enabled)]

private def decodeSetAskDialogParams (ctx : String) (o : JObject) :
    Except String SetAskDialogParams := do
  let enabled ← reqField ctx o "enabled" decBool
  pure { enabled }

private def encodeNewSessionParams (x : NewSessionParams) : List (String × Lean.Json) :=
  optEntry "parentSession" (x.parentSession.map jsonStr)
  ++ optEntry "sessionId" (x.sessionId.map jsonStr)

private def decodeNewSessionParams (ctx : String) (o : JObject) :
    Except String NewSessionParams := do
  let parentSession ← optField ctx o "parentSession" decStr
  let sessionId ← optField ctx o "sessionId" decStr
  pure { parentSession, sessionId }

private def encodeOpenSessionParams (x : OpenSessionParams) : List (String × Lean.Json) :=
  optEntry "sessionDir" (x.sessionDir.map jsonStr)
  ++ optEntry "sessionId" (x.sessionId.map jsonStr)
  ++ optEntry "provider" (x.provider.map jsonStr)
  ++ optEntry "modelId" (x.modelId.map jsonStr)

private def decodeOpenSessionParams (ctx : String) (o : JObject) :
    Except String OpenSessionParams := do
  let sessionDir ← optField ctx o "sessionDir" decStr
  let sessionId ← optField ctx o "sessionId" decStr
  let provider ← optField ctx o "provider" decStr
  let modelId ← optField ctx o "modelId" decStr
  pure { sessionDir, sessionId, provider, modelId }

private def encodeSwitchSessionParams (x : SwitchSessionParams) :
    List (String × Lean.Json) :=
  optEntry "sessionPath" (x.sessionPath.map jsonStr)
  ++ optEntry "sessionId" (x.sessionId.map jsonStr)
  ++ optEntry "provider" (x.provider.map jsonStr)
  ++ optEntry "modelId" (x.modelId.map jsonStr)

private def decodeSwitchSessionParams (ctx : String) (o : JObject) :
    Except String SwitchSessionParams := do
  let sessionPath ← optField ctx o "sessionPath" decStr
  let sessionId ← optField ctx o "sessionId" decStr
  let provider ← optField ctx o "provider" decStr
  let modelId ← optField ctx o "modelId" decStr
  pure { sessionPath, sessionId, provider, modelId }

private def encodeSetSessionNameParams (x : SetSessionNameParams) :
    List (String × Lean.Json) :=
  [("name", jsonStr x.name)]

private def decodeSetSessionNameParams (ctx : String) (o : JObject) :
    Except String SetSessionNameParams := do
  let name ← reqField ctx o "name" decStr
  pure { name }

private def encodeGetSessionLeaseParams (x : GetSessionLeaseParams) :
    List (String × Lean.Json) :=
  [("sessionIds", jsonList jsonStr x.sessionIds)]

private def decodeGetSessionLeaseParams (ctx : String) (o : JObject) :
    Except String GetSessionLeaseParams := do
  let sessionIds ← reqField ctx o "sessionIds" (decList decStr)
  pure { sessionIds }

private def encodeGoalParams (x : GoalParams) : List (String × Lean.Json) :=
  [("op", encodeGoalOp x.op)]
  ++ optEntry "objective" (x.objective.map jsonStr)
  ++ optEntry "token_budget" (x.tokenBudget.map jsonInt)

private def decodeGoalParams (ctx : String) (o : JObject) : Except String GoalParams := do
  let op ← reqField ctx o "op" decodeGoalOp
  let objective ← optField ctx o "objective" decStr
  let tokenBudget ← optField ctx o "token_budget" decInt
  pure { op, objective, tokenBudget }

private def encodeSetTodosParams (x : SetTodosParams) : List (String × Lean.Json) :=
  [("phases", jsonList encodeTodoPhase x.phases)]

private def decodeSetTodosParams (ctx : String) (o : JObject) : Except String SetTodosParams := do
  let phases ← reqField ctx o "phases" (decList decodeTodoPhase)
  pure { phases }

private def encodeSetLabelParams (x : SetLabelParams) : List (String × Lean.Json) :=
  [("entryId", jsonStr x.entryId)] ++ optEntry "label" (x.label.map jsonStr)

private def decodeSetLabelParams (ctx : String) (o : JObject) : Except String SetLabelParams := do
  let entryId ← reqField ctx o "entryId" decStr
  let label ← optField ctx o "label" decStr
  pure { entryId, label }

private def encodeSetEventFilterParams (x : SetEventFilterParams) :
    List (String × Lean.Json) :=
  [("events", jsonNullable (jsonList jsonStr) x.events)]

private def decodeSetEventFilterParams (ctx : String) (o : JObject) :
    Except String SetEventFilterParams := do
  match o.get? "messageUpdates" with
  | some _ => throw s!"{ctx}.messageUpdates: response-side-only member is not accepted in a request"
  | none => pure ()
  let events ← nullableReqField ctx o "events" (decList decStr)
  pure { events }

private def encodeSetHostToolsParams (x : SetHostToolsParams) :
    List (String × Lean.Json) :=
  [("tools", jsonList encodeHostToolDefinition x.tools)]

private def decodeSetHostToolsParams (ctx : String) (o : JObject) :
    Except String SetHostToolsParams := do
  let tools ← reqField ctx o "tools" (decList decodeHostToolDefinition)
  pure { tools }

private def encodeSetHostUriSchemesParams (x : SetHostUriSchemesParams) :
    List (String × Lean.Json) :=
  [("schemes", jsonList encodeHostUriSchemeDefinition x.schemes)]

private def decodeSetHostUriSchemesParams (ctx : String) (o : JObject) :
    Except String SetHostUriSchemesParams := do
  let schemes ← reqField ctx o "schemes" (decList decodeHostUriSchemeDefinition)
  pure { schemes }

private def encodeSetSubagentSubscriptionParams (x : SetSubagentSubscriptionParams) :
    List (String × Lean.Json) :=
  [("level", encodeSubagentSubscriptionLevel x.level)]

private def decodeSetSubagentSubscriptionParams (ctx : String) (o : JObject) :
    Except String SetSubagentSubscriptionParams := do
  let level ← reqField ctx o "level" decodeSubagentSubscriptionLevel
  pure { level }

private def encodeSetModelParams (x : SetModelParams) : List (String × Lean.Json) :=
  [
    ("provider", jsonStr x.provider),
    ("modelId", jsonStr x.modelId)
  ]
  ++ optEntry "thinkingLevel" (x.thinkingLevel.map encodeConfiguredThinkingLevel)
  ++ optEntry "role" (x.role.map jsonStr)

private def decodeSetModelParams (ctx : String) (o : JObject) : Except String SetModelParams := do
  let provider ← reqField ctx o "provider" decStr
  let modelId ← reqField ctx o "modelId" decStr
  let thinkingLevel ← optField ctx o "thinkingLevel" decodeConfiguredThinkingLevel
  let role ← optField ctx o "role" decStr
  pure { provider, modelId, thinkingLevel, role }

private def encodeGetModelPickerParams (x : GetModelPickerParams) :
    List (String × Lean.Json) :=
  optEntry "query" (x.query.map jsonStr) ++ optEntry "limit" (x.limit.map jsonInt)

private def decodeGetModelPickerParams (ctx : String) (o : JObject) :
    Except String GetModelPickerParams := do
  let query ← optField ctx o "query" decStr
  let limit ← optField ctx o "limit" decInt
  pure { query, limit }

private def encodeBashParams (x : BashParams) : List (String × Lean.Json) :=
  [("command", jsonStr x.command)]
  ++ optEntry "excludeFromContext" (x.excludeFromContext.map jsonBool)

private def decodeBashParams (ctx : String) (o : JObject) : Except String BashParams := do
  let command ← reqField ctx o "command" decStr
  let excludeFromContext ← optField ctx o "excludeFromContext" decBool
  pure { command, excludeFromContext }

private def encodeSteerSubagentParams (x : SteerSubagentParams) :
    List (String × Lean.Json) :=
  [("subagentId", jsonStr x.subagentId), ("message", jsonStr x.message)]

private def decodeSteerSubagentParams (ctx : String) (o : JObject) :
    Except String SteerSubagentParams := do
  let subagentId ← reqField ctx o "subagentId" decStr
  let message ← reqField ctx o "message" decStr
  pure { subagentId, message }

private def encodeCancelSubagentParams (x : CancelSubagentParams) :
    List (String × Lean.Json) :=
  [("subagentId", jsonStr x.subagentId)]

private def decodeCancelSubagentParams (ctx : String) (o : JObject) :
    Except String CancelSubagentParams := do
  let subagentId ← reqField ctx o "subagentId" decStr
  pure { subagentId }

/-! ## Frames -/

private def encodeCommandFrame (typ : String) (id : Option String)
    (params : List (String × Lean.Json)) : Lean.Json :=
  jsonObj [
    [("type", jsonStr typ)],
    optEntry "id" (id.map jsonStr),
    params
  ]

private def encodePromptError (x : PromptError) : Lean.Json :=
  jsonObj [
    [("message", jsonStr x.message), ("retryable", jsonBool x.retryable)],
    optEntry "provider" (x.provider.map jsonStr),
    optEntry "model" (x.model.map jsonStr),
    optEntry "httpStatus" (x.httpStatus.map jsonInt),
    optEntry "code" (x.code.map encodePromptErrorCode)
  ]

private def decodePromptError (ctx : String) (j : Lean.Json) : Except String PromptError := do
  let o ← decodeObj ctx j
  let message ← reqField ctx o "message" decStr
  let provider ← optField ctx o "provider" decStr
  let model ← optField ctx o "model" decStr
  let httpStatus ← optField ctx o "httpStatus" decInt
  let retryable ← reqField ctx o "retryable" decBool
  let code ← optField ctx o "code" decodePromptErrorCode
  pure { message, provider, model, httpStatus, retryable, code }

private def encodePromptResultStatus (s : PromptStatus) : Lean.Json := encodePromptStatus s

private def encodeResponseData : ResponseData → Option Lean.Json
  | .noData => none
  | .raw j => some j
  | .negotiateProtocol v => some (Lean.Json.mkObj [("protocolVersion", jsonInt v)])
  | .promptAck ack => some (encodePromptAck ack)
  | .removeQueuedMessage result => some (encodeRemoveQueuedMessageResult result)
  | .promoteQueuedMessage result => some (encodePromoteQueuedMessageResult result)
  | .abortAndDeliverQueue aborted => some (Lean.Json.mkObj [("aborted", jsonBool aborted)])
  | .abortAndRestoreQueue result => some (encodeAbortAndRestoreQueueResult result)
  | .cancellation result => some (encodeCancellationResult result)
  | .clearContext droppedCount =>
      some (Lean.Json.mkObj [("droppedCount", jsonFloat droppedCount)])
  | .openSession result => some (encodeOpenSessionResult result)
  | .sessionState state => some (encodeSessionState state)
  | .fastMode result => some (encodeFastModeResult result)
  | .enabled enabled => some (Lean.Json.mkObj [("enabled", jsonBool enabled)])
  | .thinkingLevelCycle result =>
      some (jsonNullable encodeThinkingLevelCycleResult result)
  | .availableThinkingLevels levels =>
      some (Lean.Json.mkObj [("levels", jsonList encodeThinkingLevel levels)])
  | .cacheWarmingMode mode =>
      some (Lean.Json.mkObj [("mode", encodeCacheWarmingMode mode)])
  | .sessionLease held unknown =>
      some (Lean.Json.mkObj [
        ("held", jsonList jsonStr held),
        ("unknown", jsonList jsonStr unknown)
      ])
  | .goal result => some (encodeGoalResult result)
  | .todos phases =>
      some (Lean.Json.mkObj [("todoPhases", jsonList encodeTodoPhase phases)])
  | .eventFilter events messageUpdates =>
      some (jsonObj [
        [("events", jsonNullable (jsonList jsonStr) events)],
        optEntry "messageUpdates" (messageUpdates.map encodeMessageUpdates)
      ])
  | .hostTools toolNames =>
      some (Lean.Json.mkObj [("toolNames", jsonList jsonStr toolNames)])
  | .uriSchemes schemes =>
      some (Lean.Json.mkObj [("schemes", jsonList jsonStr schemes)])
  | .subagentSubscription level =>
      some (Lean.Json.mkObj [("level", encodeSubagentSubscriptionLevel level)])
  | .model result => some (encodeModelInfo result)
  | .modelCycle result => some (jsonNullable encodeModelCycleResult result)
  | .models models => some (Lean.Json.mkObj [("models", jsonList encodeModelInfo models)])
  | .modelPicker result => some (encodeModelPickerResult result)
  | .slashCommands commands =>
      some (Lean.Json.mkObj [
        ("commands", jsonList encodeAvailableSlashCommand commands)
      ])
  | .sessionStats stats => some (encodeSessionStats stats)
  | .bashResult result => some (encodeBashResult result)
  | .subagents subagents =>
      some (Lean.Json.mkObj [("subagents", jsonList encodeSubagentSnapshot subagents)])

private def encodeFrameJson : Frame → Lean.Json
  | .ready protocolVersion supportedProtocolVersions maxFrameBytes maxReassembledFrameBytes
      supportsBashExcludeFromContext =>
      jsonObj [
        [("type", jsonStr "ready")],
        optEntry "protocolVersion" (protocolVersion.map jsonInt),
        optEntry "supportedProtocolVersions"
          (supportedProtocolVersions.map (jsonList jsonInt)),
        optEntry "maxFrameBytes" (maxFrameBytes.map jsonInt),
        optEntry "maxReassembledFrameBytes" (maxReassembledFrameBytes.map jsonInt),
        optEntry "supportsBashExcludeFromContext" (supportsBashExcludeFromContext.map jsonBool)
      ]
  | .response id command success data error code =>
      jsonObj [
        [("type", jsonStr "response")],
        optEntry "id" (id.map jsonStr),
        [
          ("command", jsonStr command),
          ("success", jsonBool success)
        ],
        match encodeResponseData data with
        | none => []
        | some j => [("data", j)],
        optEntry "error" (error.map jsonStr),
        optEntry "code" (code.map jsonStr)
      ]
  | .prompt_result id agentInvoked status error sessionSettled =>
      jsonObj [
        [("type", jsonStr "prompt_result")],
        optEntry "id" (id.map jsonStr),
        [
          ("agentInvoked", jsonBool agentInvoked),
          ("status", encodePromptResultStatus status),
          ("sessionSettled", jsonBool sessionSettled)
        ],
        optEntry "error" (error.map encodePromptError)
      ]
  | .agent_start resumedToolCallIds =>
      jsonObj [
        [("type", jsonStr "agent_start")],
        optEntry "resumedToolCallIds" (resumedToolCallIds.map (jsonList jsonStr))
      ]
  | .agent_end messages messageCount isTerminal yielded awaitingAsyncWork telemetry coverage =>
      jsonObj [
        [("type", jsonStr "agent_end"), ("messages", messages)],
        optEntry "messageCount" (messageCount.map jsonInt),
        optEntry "isTerminal" (isTerminal.map jsonBool),
        optEntry "yielded" (yielded.map jsonBool),
        optEntry "awaitingAsyncWork" (awaitingAsyncWork.map jsonBool),
        optEntry "telemetry" telemetry,
        optEntry "coverage" coverage
      ]
  | .turn_start =>
      jsonObj [[("type", jsonStr "turn_start")]]
  | .turn_end message toolResults =>
      jsonObj [
        [
          ("type", jsonStr "turn_end"),
          ("message", message),
          ("toolResults", toolResults)
        ]
      ]
  | .session_settled =>
      jsonObj [[("type", jsonStr "session_settled")]]
  | .negotiate_protocol id params =>
      encodeCommandFrame "negotiate_protocol" id (encodeNegotiateProtocolParams params)
  | .prompt id params =>
      encodeCommandFrame "prompt" id (encodePromptParams params)
  | .steer id params =>
      encodeCommandFrame "steer" id (encodeSteerParams params)
  | .follow_up id params =>
      encodeCommandFrame "follow_up" id (encodeFollowUpParams params)
  | .remove_queued_message id params =>
      encodeCommandFrame "remove_queued_message" id (encodeRemoveQueuedMessageParams params)
  | .promote_queued_message id params =>
      encodeCommandFrame "promote_queued_message" id (encodePromoteQueuedMessageParams params)
  | .abort id => encodeCommandFrame "abort" id []
  | .abort_and_prompt id params =>
      encodeCommandFrame "abort_and_prompt" id (encodeAbortAndPromptParams params)
  | .abort_and_restore_queue id => encodeCommandFrame "abort_and_restore_queue" id []
  | .abort_and_deliver_queue id => encodeCommandFrame "abort_and_deliver_queue" id []
  | .resume id => encodeCommandFrame "resume" id []
  | .bash id params => encodeCommandFrame "bash" id (encodeBashParams params)
  | .abort_bash id => encodeCommandFrame "abort_bash" id []
  | .get_state id => encodeCommandFrame "get_state" id []
  | .set_fast_mode id params =>
      encodeCommandFrame "set_fast_mode" id (encodeSetFastModeParams params)
  | .set_slow_mode id params =>
      encodeCommandFrame "set_slow_mode" id (encodeSetSlowModeParams params)
  | .set_steering_mode id params =>
      encodeCommandFrame "set_steering_mode" id (encodeSetSteeringModeParams params)
  | .set_follow_up_mode id params =>
      encodeCommandFrame "set_follow_up_mode" id (encodeSetFollowUpModeParams params)
  | .set_interrupt_mode id params =>
      encodeCommandFrame "set_interrupt_mode" id (encodeSetInterruptModeParams params)
  | .set_auto_compaction id params =>
      encodeCommandFrame "set_auto_compaction" id (encodeSetAutoCompactionParams params)
  | .set_cache_warming id params =>
      encodeCommandFrame "set_cache_warming" id (encodeSetCacheWarmingParams params)
  | .set_auto_retry id params =>
      encodeCommandFrame "set_auto_retry" id (encodeSetAutoRetryParams params)
  | .abort_retry id => encodeCommandFrame "abort_retry" id []
  | .set_thinking_level id params =>
      encodeCommandFrame "set_thinking_level" id (encodeSetThinkingLevelParams params)
  | .cycle_thinking_level id => encodeCommandFrame "cycle_thinking_level" id []
  | .get_available_thinking_levels id =>
      encodeCommandFrame "get_available_thinking_levels" id []
  | .set_ask_dialog id params =>
      encodeCommandFrame "set_ask_dialog" id (encodeSetAskDialogParams params)
  | .new_session id params =>
      encodeCommandFrame "new_session" id (encodeNewSessionParams params)
  | .open_session id params =>
      encodeCommandFrame "open_session" id (encodeOpenSessionParams params)
  | .switch_session id params =>
      encodeCommandFrame "switch_session" id (encodeSwitchSessionParams params)
  | .clear_context id => encodeCommandFrame "clear_context" id []
  | .set_session_name id params =>
      encodeCommandFrame "set_session_name" id (encodeSetSessionNameParams params)
  | .get_session_lease id params =>
      encodeCommandFrame "get_session_lease" id (encodeGetSessionLeaseParams params)
  | .get_subagents id => encodeCommandFrame "get_subagents" id []
  | .steer_subagent id params =>
      encodeCommandFrame "steer_subagent" id (encodeSteerSubagentParams params)
  | .cancel_subagent id params =>
      encodeCommandFrame "cancel_subagent" id (encodeCancelSubagentParams params)
  | .goal id params => encodeCommandFrame "goal" id (encodeGoalParams params)
  | .set_todos id params => encodeCommandFrame "set_todos" id (encodeSetTodosParams params)
  | .set_label id params => encodeCommandFrame "set_label" id (encodeSetLabelParams params)
  | .set_event_filter id params =>
      encodeCommandFrame "set_event_filter" id (encodeSetEventFilterParams params)
  | .set_host_tools id params =>
      encodeCommandFrame "set_host_tools" id (encodeSetHostToolsParams params)
  | .set_host_uri_schemes id params =>
      encodeCommandFrame "set_host_uri_schemes" id (encodeSetHostUriSchemesParams params)
  | .set_subagent_subscription id params =>
      encodeCommandFrame "set_subagent_subscription" id
        (encodeSetSubagentSubscriptionParams params)
  | .set_model id params =>
      encodeCommandFrame "set_model" id (encodeSetModelParams params)
  | .cycle_model id => encodeCommandFrame "cycle_model" id []
  | .get_available_models id => encodeCommandFrame "get_available_models" id []
  | .get_model_picker id params =>
      encodeCommandFrame "get_model_picker" id (encodeGetModelPickerParams params)
  | .get_available_commands id => encodeCommandFrame "get_available_commands" id []
  | .get_session_stats id => encodeCommandFrame "get_session_stats" id []
  | .rpc_chunk raw => raw
  | .unknown_frame raw => raw

/-- Encode a frame as one compact JSON line with no trailing newline. The caller owns the
line terminator. -/
def encodeFrame (frame : Frame) : String :=
  Lean.Json.compress (encodeFrameJson frame)

private def decodeResponseData (ctx : String) (command : String) (o : JObject) :
    Except String ResponseData := do
  match o.get? "data" with
  | none => pure .noData
  | some data =>
    match command with
    | "negotiate_protocol" => do
        let o ← decodeObj ctx data
        let protocolVersion ← reqField ctx o "protocolVersion" decInt
        pure (.negotiateProtocol protocolVersion)
    | "prompt" => do
        pure (.promptAck (← decodePromptAck ctx data))
    | "remove_queued_message" => do
        pure (.removeQueuedMessage (← decodeRemoveQueuedMessageResult ctx data))
    | "promote_queued_message" => do
        pure (.promoteQueuedMessage (← decodePromoteQueuedMessageResult ctx data))
    | "abort_and_restore_queue" => do
        pure (.abortAndRestoreQueue (← decodeAbortAndRestoreQueueResult ctx data))
    | "abort_and_deliver_queue" => do
        let o ← decodeObj ctx data
        let aborted ← reqField ctx o "aborted" decBool
        pure (.abortAndDeliverQueue aborted)
    | "bash" => do
        pure (.bashResult (← decodeBashResult ctx data))
    | "get_state" => do
        pure (.sessionState (← decodeSessionState ctx data))
    | "set_fast_mode" => do
        pure (.fastMode (← decodeFastModeResult ctx data))
    | "set_slow_mode" => do
        let o ← decodeObj ctx data
        let enabled ← reqField ctx o "enabled" decBool
        pure (.enabled enabled)
    | "set_cache_warming" => do
        let o ← decodeObj ctx data
        let mode ← reqField ctx o "mode" decodeCacheWarmingMode
        pure (.cacheWarmingMode mode)
    | "cycle_thinking_level" => do
        match data with
        | .null => pure (.thinkingLevelCycle none)
        | _ => pure (.thinkingLevelCycle
            (some (← decodeThinkingLevelCycleResult ctx data)))
    | "get_available_thinking_levels" => do
        let o ← decodeObj ctx data
        let levels ← reqField ctx o "levels" (decList decodeThinkingLevel)
        pure (.availableThinkingLevels levels)
    | "set_ask_dialog" => do
        let o ← decodeObj ctx data
        let enabled ← reqField ctx o "enabled" decBool
        pure (.enabled enabled)
    | "new_session" | "switch_session" | "cancel_subagent" => do
        pure (.cancellation (← decodeCancellationResult ctx data))
    | "open_session" => do
        pure (.openSession (← decodeOpenSessionResult ctx data))
    | "clear_context" => do
        let o ← decodeObj ctx data
        let droppedCount ← reqField ctx o "droppedCount" decFloat
        pure (.clearContext droppedCount)
    | "get_session_lease" => do
        let o ← decodeObj ctx data
        let held ← reqField ctx o "held" (decList decStr)
        let unknown ← reqField ctx o "unknown" (decList decStr)
        pure (.sessionLease held unknown)
    | "get_subagents" => do
        let o ← decodeObj ctx data
        let subagents ← reqField ctx o "subagents" (decList decodeSubagentSnapshot)
        pure (.subagents subagents)
    | "goal" => do
        pure (.goal (← decodeGoalResult ctx data))
    | "set_todos" => do
        let o ← decodeObj ctx data
        let phases ← reqField ctx o "todoPhases" (decList decodeTodoPhase)
        pure (.todos phases)
    | "set_event_filter" => do
        let o ← decodeObj ctx data
        let events ← nullableReqField ctx o "events" (decList decStr)
        let messageUpdates ← optField ctx o "messageUpdates" decodeMessageUpdates
        pure (.eventFilter events messageUpdates)
    | "set_host_tools" => do
        let o ← decodeObj ctx data
        let toolNames ← reqField ctx o "toolNames" (decList decStr)
        pure (.hostTools toolNames)
    | "set_host_uri_schemes" => do
        let o ← decodeObj ctx data
        let schemes ← reqField ctx o "schemes" (decList decStr)
        pure (.uriSchemes schemes)
    | "set_subagent_subscription" => do
        let o ← decodeObj ctx data
        let level ← reqField ctx o "level" decodeSubagentSubscriptionLevel
        pure (.subagentSubscription level)
    | "set_model" => do
        pure (.model (← decodeModelInfo ctx data))
    | "cycle_model" => do
        match data with
        | .null => pure (.modelCycle none)
        | _ => pure (.modelCycle (some (← decodeModelCycleResult ctx data)))
    | "get_available_models" => do
        let o ← decodeObj ctx data
        let models ← reqField ctx o "models" (decList decodeModelInfo)
        pure (.models models)
    | "get_model_picker" => do
        pure (.modelPicker (← decodeModelPickerResult ctx data))
    | "get_available_commands" => do
        let o ← decodeObj ctx data
        let commands ← reqField ctx o "commands" (decList decodeAvailableSlashCommand)
        pure (.slashCommands commands)
    | "get_session_stats" => do
        pure (.sessionStats (← decodeSessionStats ctx data))
    | "steer" | "follow_up" | "abort" | "abort_and_prompt" | "resume" | "abort_bash"
    | "set_steering_mode" | "set_follow_up_mode" | "set_interrupt_mode"
    | "set_auto_compaction" | "set_auto_retry" | "abort_retry" | "set_thinking_level"
    | "set_session_name" | "steer_subagent" | "set_label" =>
        throw s!"{ctx}: command '{command}' declares no response data"
    | _ => pure (.raw data)

private def decodeFrameJson (j : Lean.Json) : Except String Frame := do
  let o ← decodeObj "frame" j
  let typ ← reqField "frame" o "type" decStr
  match typ with
  | "ready" => do
      let protocolVersion ← optField "ready" o "protocolVersion" decInt
      let supportedProtocolVersions ← optField "ready" o "supportedProtocolVersions"
        (decList decInt)
      let maxFrameBytes ← optField "ready" o "maxFrameBytes" decInt
      let maxReassembledFrameBytes ← optField "ready" o "maxReassembledFrameBytes" decInt
      let supportsBashExcludeFromContext ← optField "ready" o
        "supportsBashExcludeFromContext" decBool
      pure (.ready protocolVersion supportedProtocolVersions maxFrameBytes
        maxReassembledFrameBytes supportsBashExcludeFromContext)
  | "response" => do
      let id ← optField "response" o "id" decStr
      let command ← reqField "response" o "command" decStr
      let success ← reqField "response" o "success" decBool
      let data ← decodeResponseData "response.data" command o
      let error ← optField "response" o "error" decStr
      let code ← optField "response" o "code" decStr
      pure (.response id command success data error code)
  | "prompt_result" => do
      let id ← optField "prompt_result" o "id" decStr
      let agentInvoked ← reqField "prompt_result" o "agentInvoked" decBool
      let status ← reqField "prompt_result" o "status" decodePromptStatus
      let error ← optField "prompt_result" o "error" decodePromptError
      let sessionSettled ← reqField "prompt_result" o "sessionSettled" decBool
      pure (.prompt_result id agentInvoked status error sessionSettled)
  | "agent_start" => do
      let resumedToolCallIds ← optField "agent_start" o "resumedToolCallIds"
        (decList decStr)
      pure (.agent_start resumedToolCallIds)
  | "agent_end" => do
      let messages ← reqField "agent_end" o "messages" decJson
      let messageCount ← optField "agent_end" o "messageCount" decInt
      let isTerminal ← optField "agent_end" o "isTerminal" decBool
      let yielded ← optField "agent_end" o "yielded" decBool
      let awaitingAsyncWork ← optField "agent_end" o "awaitingAsyncWork" decBool
      let telemetry ← optField "agent_end" o "telemetry" decJson
      let coverage ← optField "agent_end" o "coverage" decJson
      pure (.agent_end messages messageCount isTerminal yielded awaitingAsyncWork
        telemetry coverage)
  | "turn_start" => pure .turn_start
  | "turn_end" => do
      let message ← reqField "turn_end" o "message" decJson
      let toolResults ← reqField "turn_end" o "toolResults" decJson
      pure (.turn_end message toolResults)
  | "session_settled" => pure .session_settled
  | "negotiate_protocol" => do
      let id ← optField "negotiate_protocol" o "id" decStr
      let params ← decodeNegotiateProtocolParams "negotiate_protocol" o
      pure (.negotiate_protocol id params)
  | "prompt" => do
      let id ← optField "prompt" o "id" decStr
      let params ← decodePromptParams "prompt" o
      pure (.prompt id params)
  | "steer" => do
      let id ← optField "steer" o "id" decStr
      let params ← decodeSteerParams "steer" o
      pure (.steer id params)
  | "follow_up" => do
      let id ← optField "follow_up" o "id" decStr
      let params ← decodeFollowUpParams "follow_up" o
      pure (.follow_up id params)
  | "remove_queued_message" => do
      let id ← optField "remove_queued_message" o "id" decStr
      let params ← decodeRemoveQueuedMessageParams "remove_queued_message" o
      pure (.remove_queued_message id params)
  | "promote_queued_message" => do
      let id ← optField "promote_queued_message" o "id" decStr
      let params ← decodePromoteQueuedMessageParams "promote_queued_message" o
      pure (.promote_queued_message id params)
  | "abort" => do
      let id ← optField "abort" o "id" decStr
      pure (.abort id)
  | "abort_and_prompt" => do
      let id ← optField "abort_and_prompt" o "id" decStr
      let params ← decodeAbortAndPromptParams "abort_and_prompt" o
      pure (.abort_and_prompt id params)
  | "abort_and_restore_queue" => do
      let id ← optField "abort_and_restore_queue" o "id" decStr
      pure (.abort_and_restore_queue id)
  | "abort_and_deliver_queue" => do
      let id ← optField "abort_and_deliver_queue" o "id" decStr
      pure (.abort_and_deliver_queue id)
  | "resume" => do
      let id ← optField "resume" o "id" decStr
      pure (.resume id)
  | "bash" => do
      let id ← optField "bash" o "id" decStr
      let params ← decodeBashParams "bash" o
      pure (.bash id params)
  | "abort_bash" => do
      let id ← optField "abort_bash" o "id" decStr
      pure (.abort_bash id)
  | "get_state" => do
      let id ← optField "get_state" o "id" decStr
      pure (.get_state id)
  | "set_fast_mode" => do
      let id ← optField "set_fast_mode" o "id" decStr
      let params ← decodeSetFastModeParams "set_fast_mode" o
      pure (.set_fast_mode id params)
  | "set_slow_mode" => do
      let id ← optField "set_slow_mode" o "id" decStr
      let params ← decodeSetSlowModeParams "set_slow_mode" o
      pure (.set_slow_mode id params)
  | "set_steering_mode" => do
      let id ← optField "set_steering_mode" o "id" decStr
      let params ← decodeSetSteeringModeParams "set_steering_mode" o
      pure (.set_steering_mode id params)
  | "set_follow_up_mode" => do
      let id ← optField "set_follow_up_mode" o "id" decStr
      let params ← decodeSetFollowUpModeParams "set_follow_up_mode" o
      pure (.set_follow_up_mode id params)
  | "set_interrupt_mode" => do
      let id ← optField "set_interrupt_mode" o "id" decStr
      let params ← decodeSetInterruptModeParams "set_interrupt_mode" o
      pure (.set_interrupt_mode id params)
  | "set_auto_compaction" => do
      let id ← optField "set_auto_compaction" o "id" decStr
      let params ← decodeSetAutoCompactionParams "set_auto_compaction" o
      pure (.set_auto_compaction id params)
  | "set_cache_warming" => do
      let id ← optField "set_cache_warming" o "id" decStr
      let params ← decodeSetCacheWarmingParams "set_cache_warming" o
      pure (.set_cache_warming id params)
  | "set_auto_retry" => do
      let id ← optField "set_auto_retry" o "id" decStr
      let params ← decodeSetAutoRetryParams "set_auto_retry" o
      pure (.set_auto_retry id params)
  | "abort_retry" => do
      let id ← optField "abort_retry" o "id" decStr
      pure (.abort_retry id)
  | "set_thinking_level" => do
      let id ← optField "set_thinking_level" o "id" decStr
      let params ← decodeSetThinkingLevelParams "set_thinking_level" o
      pure (.set_thinking_level id params)
  | "cycle_thinking_level" => do
      let id ← optField "cycle_thinking_level" o "id" decStr
      pure (.cycle_thinking_level id)
  | "get_available_thinking_levels" => do
      let id ← optField "get_available_thinking_levels" o "id" decStr
      pure (.get_available_thinking_levels id)
  | "set_ask_dialog" => do
      let id ← optField "set_ask_dialog" o "id" decStr
      let params ← decodeSetAskDialogParams "set_ask_dialog" o
      pure (.set_ask_dialog id params)
  | "new_session" => do
      let id ← optField "new_session" o "id" decStr
      let params ← decodeNewSessionParams "new_session" o
      pure (.new_session id params)
  | "open_session" => do
      let id ← optField "open_session" o "id" decStr
      let params ← decodeOpenSessionParams "open_session" o
      pure (.open_session id params)
  | "switch_session" => do
      let id ← optField "switch_session" o "id" decStr
      let params ← decodeSwitchSessionParams "switch_session" o
      pure (.switch_session id params)
  | "clear_context" => do
      let id ← optField "clear_context" o "id" decStr
      pure (.clear_context id)
  | "set_session_name" => do
      let id ← optField "set_session_name" o "id" decStr
      let params ← decodeSetSessionNameParams "set_session_name" o
      pure (.set_session_name id params)
  | "get_session_lease" => do
      let id ← optField "get_session_lease" o "id" decStr
      let params ← decodeGetSessionLeaseParams "get_session_lease" o
      pure (.get_session_lease id params)
  | "get_subagents" => do
      let id ← optField "get_subagents" o "id" decStr
      pure (.get_subagents id)
  | "steer_subagent" => do
      let id ← optField "steer_subagent" o "id" decStr
      let params ← decodeSteerSubagentParams "steer_subagent" o
      pure (.steer_subagent id params)
  | "cancel_subagent" => do
      let id ← optField "cancel_subagent" o "id" decStr
      let params ← decodeCancelSubagentParams "cancel_subagent" o
      pure (.cancel_subagent id params)
  | "goal" => do
      let id ← optField "goal" o "id" decStr
      let params ← decodeGoalParams "goal" o
      pure (.goal id params)
  | "set_todos" => do
      let id ← optField "set_todos" o "id" decStr
      let params ← decodeSetTodosParams "set_todos" o
      pure (.set_todos id params)
  | "set_label" => do
      let id ← optField "set_label" o "id" decStr
      let params ← decodeSetLabelParams "set_label" o
      pure (.set_label id params)
  | "set_event_filter" => do
      let id ← optField "set_event_filter" o "id" decStr
      let params ← decodeSetEventFilterParams "set_event_filter" o
      pure (.set_event_filter id params)
  | "set_host_tools" => do
      let id ← optField "set_host_tools" o "id" decStr
      let params ← decodeSetHostToolsParams "set_host_tools" o
      pure (.set_host_tools id params)
  | "set_host_uri_schemes" => do
      let id ← optField "set_host_uri_schemes" o "id" decStr
      let params ← decodeSetHostUriSchemesParams "set_host_uri_schemes" o
      pure (.set_host_uri_schemes id params)
  | "set_subagent_subscription" => do
      let id ← optField "set_subagent_subscription" o "id" decStr
      let params ← decodeSetSubagentSubscriptionParams "set_subagent_subscription" o
      pure (.set_subagent_subscription id params)
  | "set_model" => do
      let id ← optField "set_model" o "id" decStr
      let params ← decodeSetModelParams "set_model" o
      pure (.set_model id params)
  | "cycle_model" => do
      let id ← optField "cycle_model" o "id" decStr
      pure (.cycle_model id)
  | "get_available_models" => do
      let id ← optField "get_available_models" o "id" decStr
      pure (.get_available_models id)
  | "get_model_picker" => do
      let id ← optField "get_model_picker" o "id" decStr
      let params ← decodeGetModelPickerParams "get_model_picker" o
      pure (.get_model_picker id params)
  | "get_available_commands" => do
      let id ← optField "get_available_commands" o "id" decStr
      pure (.get_available_commands id)
  | "get_session_stats" => do
      let id ← optField "get_session_stats" o "id" decStr
      pure (.get_session_stats id)
  | "rpc_chunk" => pure (.rpc_chunk j)
  | _ => pure (.unknown_frame j)

/-- Decode one frame's bytes under an advertised maximum frame size.

The checks run in fixed order: byte length against `limit`, UTF-8 validity, JSON parse,
then frame shape. A missing `type` field or a known `type` with malformed fields is
`badFrameShape`; an unknown `type` decodes to `unknown_frame` carrying the raw JSON. -/
def decodeFrame (limit : Nat) (bytes : ByteArray) : Except WireError Frame :=
  if bytes.size > limit then
    .error (.frameTooLarge bytes.size limit)
  else
    match String.fromUTF8? bytes with
    | none => .error .invalidUtf8
    | some text =>
      match Lean.Json.parse text with
      | .error detail => .error (.malformedJson detail)
      | .ok json =>
        match decodeFrameJson json with
        | .ok frame => .ok frame
        | .error detail => .error (.badFrameShape detail)
