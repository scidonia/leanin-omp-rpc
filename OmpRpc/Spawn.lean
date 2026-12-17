/-!
# Spawn options and plans

A pure model of the arguments and environment a host passes when spawning `omp` in
`--mode rpc`. `render` turns a `SpawnOptions` value into a `RenderedSpawn`: the complete
argument vector with the program name first, and an environment overlay the caller merges
over the inherited parent environment. `SpawnPlan` wraps that render as the default
`.omp` plan and adds `.custom argv env`, a pre-rendered command and environment delta
passed through verbatim; `refuseRpcFlags` applies the RPC-mode token refusals to a
wrapper-shaped argument vector without the renderer-owned `duplicateFlag` check.

The renderer performs no I/O: it reads no environment, touches no filesystem, and imports
no other module of this package.

## Render order

The argument vector is fixed in this order: the program name, `--mode rpc`, the session
selection flag (`--session-id`, `--resume`, `--continue`, or `--no-session`; a new session
adds no flag), `--fork`, `--session-dir`, `--profile`, one `--config` per entry of
`configFiles` in list order, `--model`, `--provider`, `--smol`, `--slow`, `--plan`,
`--preset`, `--cwd`, one `--add-dir` per entry of `additionalDirs` in list order, then
`extraArgs` verbatim.

## Validation order

Refusals are checked in a fixed order and the first failure wins: the session identifier
shape (`invalidSessionId`), then the profile shape (`invalidProfile`), then
`forkWithNoSession`, then the `extraArgs` scan from left to right.

## Session identifier and profile

A session identifier must be a lowercase UUID: 8-4-4-4-12 hexadecimal digits separated by
hyphens, using only `0`-`9` and `a`-`f`. A profile name must be 1 to 64 characters,
starting with a lowercase letter or digit and continuing with lowercase letters, digits,
`.` `_` or `-`. The profile name `default` is valid and treated as absent: no `--profile`
flag is rendered and no error is raised.

## Extra arguments

Tokens in `extraArgs` other than refusals pass through verbatim. The scan refuses, in this
order for a given token:

- any token starting with `@` as `atFileArgument`;
- `--goal`, `--restore`, `--output-schema`, `--output-schema-mode`, any `--from-` prefix,
  `--export`, and `--alias` as `rejectedFlag`;
- bare `--resume` (the last token, or followed by a token starting with `-`) as
  `bareResume`;
- any flag the renderer itself emits, including its aliases (`--mode`, `--session-id`,
  `--resume`, `-r`, `--session`, `--continue`, `-c`, `--session-dir`, `--no-session`,
  `--fork`, `--profile`, `--config`, `--model`, `--provider`, `--smol`, `--slow`,
  `--plan`, `--preset`, `--cwd`, `--add-dir`) as `duplicateFlag`.

A `--resume` token followed by a value is refused as `duplicateFlag`, since the renderer
owns that flag; a bare one is `bareResume`. Unknown flags other than these pass through
for `omp` itself to reject at startup.

## Environment

`env` is a delta over the inherited parent environment, not a complete map: it renders
verbatim in the caller's order, and duplicate keys keep the caller's order and are the
caller's merge semantics. The renderer does not read or scrub inherited variables; a
caller needing isolation supplies the relevant overlay pairs (for example
`PI_CONFIG_FILES`).
-/

/-- How the spawned session is selected. The combinations `omp` rejects — a session
identifier with `--continue` or `--resume`, and `--no-session` with `--resume` or
`--continue` — are unrepresentable in this type. -/
inductive SessionSelection where
  /-- Start a new session (the default; renders no selection flag). -/
  | new
  /-- Use a specific session identifier (`--session-id`); resolves an existing session
  or starts a new one under that identifier. -/
  | withId (sessionId : String)
  /-- Resume a session by identifier prefix or path (`--resume`). -/
  | resume (target : String)
  /-- Continue the most recent session for the working directory (`--continue`). -/
  | continueLast
  /-- Run without session persistence (`--no-session`). -/
  | withoutSession
  deriving BEq, DecidableEq, Inhabited

/-- Options for one `omp --mode rpc` spawn. All fields are plain data with defaults; a
caller constructs the value directly. -/
structure SpawnOptions where
  /-- The program name or resolved path rendered as the first argument. -/
  program : String := "omp"
  /-- The session selection. -/
  session : SessionSelection := .new
  /-- Session storage/lookup directory (`--session-dir`). -/
  sessionDir : Option String := none
  /-- Fork from an existing session by path or identifier (`--fork`). -/
  fork : Option String := none
  /-- Profile name (`--profile`); `"default"` is treated as absent. -/
  profile : Option String := none
  /-- Configuration files (`--config`), rendered in list order. -/
  configFiles : List String := []
  /-- Model pattern (`--model`). -/
  model : Option String := none
  /-- Provider name (`--provider`). -/
  provider : Option String := none
  /-- Small-role model override (`--smol`). -/
  smolModel : Option String := none
  /-- Slow-role model override (`--slow`). -/
  slowModel : Option String := none
  /-- Plan-role model override (`--plan`). -/
  planModel : Option String := none
  /-- Preset name (`--preset`). -/
  preset : Option String := none
  /-- Working directory passed as `--cwd`. -/
  workingDir : Option String := none
  /-- Additional directories (`--add-dir`), rendered in list order. -/
  additionalDirs : List String := []
  /-- Environment overlay pairs, merged by the caller over the inherited environment. -/
  env : List (String × String) := []
  /-- Validated extra argument tokens appended verbatim after the modeled flags. -/
  extraArgs : List String := []
  deriving BEq, DecidableEq, Inhabited

/-- A typed refusal from `render` or `refuseRpcFlags`. -/
inductive SpawnError where
  /-- An extra argument starts with `@`, which RPC mode rejects. -/
  | atFileArgument (arg : String)
  /-- An extra argument is a flag that cannot be used in an RPC spawn. -/
  | rejectedFlag (flag : String)
  /-- A bare `--resume` would open the interactive session picker. -/
  | bareResume
  /-- An extra argument repeats a flag the renderer emits itself. -/
  | duplicateFlag (flag : String)
  /-- `--fork` cannot be combined with `--no-session`. -/
  | forkWithNoSession
  /-- The session identifier is not a lowercase UUID. -/
  | invalidSessionId (value : String)
  /-- The profile name does not have a valid profile shape. -/
  | invalidProfile (value : String)
  deriving BEq, Repr, Inhabited

/-- The rendered spawn data: the complete argument vector with the program name first,
and the environment overlay delta the caller merges over the inherited parent
environment. -/
structure RenderedSpawn where
  /-- The complete argument vector, program name first. -/
  argv : List String
  /-- The environment overlay delta, in caller order. -/
  env : List (String × String)
  deriving BEq, DecidableEq, Inhabited

/-- How a child process is spawned. -/
inductive SpawnPlan where
  /-- Render `options` with `render`; the default plan. -/
  | omp (options : SpawnOptions)
  /-- Pass a pre-rendered command verbatim: `argv` is the complete argument vector with
  the program first, and `env` is an environment overlay delta the caller merges over
  the inherited environment, with the same shape and merge semantics as `SpawnOptions.env`.
  The library never interprets `argv`; there is no separate program field. -/
  | custom (argv : List String) (env : List (String × String))
  deriving BEq, DecidableEq

/-- The default plan is `.omp` with all-default `SpawnOptions`. -/
instance : Inhabited SpawnPlan where
  default := .omp ({} : SpawnOptions)

private def isLowerHex (c : Char) : Bool :=
  ('0' ≤ c && c ≤ '9') || ('a' ≤ c && c ≤ 'f')

private def allLowerHex (cs : List Char) : Bool :=
  cs.all isLowerHex

private def splitOnDash : List Char → Option (List Char × List Char)
  | [] => none
  | '-' :: rest => some ([], rest)
  | c :: rest =>
      match splitOnDash rest with
      | none => none
      | some (initial, suffix) => some (c :: initial, suffix)

/-- Whether `s` is a lowercase UUID in 8-4-4-4-12 hexadecimal form, using only `0`-`9` and
`a`-`f`. -/
def isValidSessionId (s : String) : Bool :=
  match splitOnDash s.toList with
  | none => false
  | some (a, r1) =>
      match splitOnDash r1 with
      | none => false
      | some (b, r2) =>
          match splitOnDash r2 with
          | none => false
          | some (c, r3) =>
              match splitOnDash r3 with
              | none => false
              | some (d, e) =>
                  a.length == 8 && b.length == 4 && c.length == 4 && d.length == 4 &&
                    e.length == 12 && allLowerHex a && allLowerHex b && allLowerHex c &&
                    allLowerHex d && allLowerHex e

/-- Whether `s` is a valid profile name: 1 to 64 characters, starting with a lowercase
letter or digit, followed only by lowercase letters, digits, `.`, `_`, or `-`. -/
def isValidProfile (s : String) : Bool :=
  match s.toList with
  | [] => false
  | c :: rest =>
      (('a' ≤ c && c ≤ 'z') || ('0' ≤ c && c ≤ '9')) && rest.length ≤ 63 &&
        rest.all (fun ch =>
          ('a' ≤ ch && ch ≤ 'z') || ('0' ≤ ch && ch ≤ '9') || ch == '.' || ch == '_' ||
            ch == '-')

private def modelledFlags : List String :=
  ["--mode", "--session-id", "--resume", "-r", "--session", "--continue", "-c",
   "--session-dir", "--no-session", "--fork", "--profile", "--config", "--model",
   "--provider", "--smol", "--slow", "--plan", "--preset", "--cwd", "--add-dir"]

private def isModelledFlag (tok : String) : Bool :=
  modelledFlags.contains tok

private def rpcRefusal (tok : String) (rest : List String) : Option SpawnError :=
  if tok.startsWith "@" then
    some (.atFileArgument tok)
  else if tok == "--goal" || tok == "--restore" || tok == "--output-schema" ||
      tok == "--output-schema-mode" || tok.startsWith "--from-" || tok == "--export" ||
      tok == "--alias" then
    some (.rejectedFlag tok)
  else if tok == "--resume" then
    match rest with
    | [] => some .bareResume
    | next :: _ => if next.startsWith "-" then some .bareResume else none
  else
    none

private def checkExtraArg (tok : String) (rest : List String) : Option SpawnError :=
  match rpcRefusal tok rest with
  | some err => some err
  | none => if isModelledFlag tok then some (.duplicateFlag tok) else none

private def checkExtraArgs : List String → Except SpawnError Unit
  | [] => pure ()
  | tok :: rest =>
      match checkExtraArg tok rest with
      | some err => throw err
      | none => checkExtraArgs rest

private def checkRpcFlags : List String → Except SpawnError Unit
  | [] => pure ()
  | tok :: rest =>
      match rpcRefusal tok rest with
      | some err => throw err
      | none => checkRpcFlags rest

private def optionalFlag (flag : String) : Option String → List String
  | none => []
  | some value => [flag, value]

private def sessionArgs : SessionSelection → List String
  | .new => []
  | .withId sessionId => ["--session-id", sessionId]
  | .resume target => ["--resume", target]
  | .continueLast => ["--continue"]
  | .withoutSession => ["--no-session"]

private def profileArgs (profile : Option String) : List String :=
  match profile with
  | some "default" => []
  | some value => ["--profile", value]
  | none => []

private def configArgs (files : List String) : List String :=
  files.flatMap (fun file => ["--config", file])

private def additionalDirArgs (dirs : List String) : List String :=
  dirs.flatMap (fun dir => ["--add-dir", dir])

private def buildArgv (opts : SpawnOptions) : List String :=
  [opts.program, "--mode", "rpc"] ++
    sessionArgs opts.session ++
    optionalFlag "--fork" opts.fork ++
    optionalFlag "--session-dir" opts.sessionDir ++
    profileArgs opts.profile ++
    configArgs opts.configFiles ++
    optionalFlag "--model" opts.model ++
    optionalFlag "--provider" opts.provider ++
    optionalFlag "--smol" opts.smolModel ++
    optionalFlag "--slow" opts.slowModel ++
    optionalFlag "--plan" opts.planModel ++
    optionalFlag "--preset" opts.preset ++
    optionalFlag "--cwd" opts.workingDir ++
    additionalDirArgs opts.additionalDirs ++
    opts.extraArgs

/-- Render spawn options as the exact `omp --mode rpc` argument vector and environment
overlay. Refusals are checked in a fixed order: session identifier, profile, fork with
`--no-session`, then the `extraArgs` scan from left to right; the first failure wins. -/
def render (opts : SpawnOptions) : Except SpawnError RenderedSpawn := do
  match opts.session with
  | .withId sessionId =>
      if !isValidSessionId sessionId then throw (.invalidSessionId sessionId)
  | _ => pure ()
  match opts.profile with
  | some profile =>
      if profile != "default" && !isValidProfile profile then
        throw (.invalidProfile profile)
  | none => pure ()
  match opts.fork, opts.session with
  | some _, .withoutSession => throw .forkWithNoSession
  | _, _ => pure ()
  checkExtraArgs opts.extraArgs
  pure { argv := buildArgv opts, env := opts.env }

/-- Check a token list against the RPC-mode refusals: any token starting with `@`
(`atFileArgument`), the rejected flags (`rejectedFlag`), and bare `--resume`
(`bareResume`), in that order per token and left to right, with the first failure
winning. A wrapper author applies this to the tokens the wrapper will pass through to
`omp` in RPC mode. -/
def refuseRpcFlags (argv : List String) : Except SpawnError Unit :=
  checkRpcFlags argv
