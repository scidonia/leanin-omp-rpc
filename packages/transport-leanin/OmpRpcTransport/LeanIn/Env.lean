import OmpRpc.Spawn

/-!
# Child environment assembly

This module builds the complete environment array handed to
`LeanIn.Net.Process.spawn` as `env := some ...`, from the parent process environment and
the env delta carried by a spawn plan: `OmpRpc.Spawn.render`'s overlay for `.omp`, or the
pair list given verbatim for `.custom`.

## Scope

Linux only for 0.1.0: the parent environment is read from `/proc/self/environ`, which is
NUL-separated `KEY=VALUE` entries in file order. The empty trailing segment after the
last NUL is tolerated. An entry without `=` (or an entry whose bytes are not valid
UTF-8) is malformed.

## Merge semantics

`merge` applies the delta left to right over the inherited environment: a key already
present has its value replaced **in place** (position preserved); a new key is appended
at the end in caller order. The last caller pair per key wins. The result is one
complete environment array, passed as `env := some ...` to `Process.spawn`; executable
lookup then follows the merged environment (`PATH` included), matching `render`'s
contract that its `env` is an overlay the caller merges and the `.custom` plan's
same-shaped delta.

## Refusal

If `/proc/self/environ` cannot be read, or an entry carries no `=` or is not valid UTF-8:
the spawn is refused with a typed `EnvError` (`unreadable` or `malformedEntry`), surfaced
through the hooks as the detail string `SessionError.spawnFailed` carries. Never spawn
with a partial environment: a child launched without its inherited `PATH` is a silent
misconfiguration, and refusal is observable and diagnosable.
-/

/-- A typed refusal to assemble a child environment. -/
inductive EnvError where
  /-- The parent environment could not be read; carries the underlying detail. -/
  | unreadable (detail : String)
  /-- A parent-environment entry has no `=` separator or is not valid UTF-8; carries
  the entry's text when it is valid UTF-8, otherwise a placeholder with its byte count. -/
  | malformedEntry (entry : String)
  deriving BEq, DecidableEq, Repr, Inhabited

/-- Find the first index of `target` in a list of bytes. -/
private def findByte (target : UInt8) : List UInt8 → Option Nat
  | [] => none
  | b :: rest =>
      if b == target then
        some 0
      else
        match findByte target rest with
        | none => none
        | some idx => some (idx + 1)

/-- Split NUL-separated bytes into segments, in order, including a final segment after
the last NUL (which is empty when the data ends with NUL). -/
private def collectSegments (data : ByteArray) (start i fuel : Nat)
    (revSegs : List ByteArray) : List ByteArray :=
  match fuel with
  | 0 => (data.extract start data.size :: revSegs).reverse
  | fuel + 1 =>
      if i < data.size then
        if data.get! i == 0 then
          collectSegments data (i + 1) (i + 1) fuel
            (data.extract start i :: revSegs)
        else
          collectSegments data start (i + 1) fuel revSegs
      else
        (data.extract start data.size :: revSegs).reverse

/-- Drop the empty trailing segment produced by a terminating NUL; an empty input is
also treated as having no entries. -/
private def dropTrailingEmpty (segs : List ByteArray) : List ByteArray :=
  match segs.reverse with
  | [] => []
  | last :: rest => if last.isEmpty then rest.reverse else segs

/-- Render a malformed entry's bytes for the error detail. -/
private def renderEntry (seg : ByteArray) : String :=
  match String.fromUTF8? seg with
  | some s => s
  | none => s!"<non-UTF-8 entry of {seg.size} bytes>"

/-- Parse one `KEY=VALUE` entry, splitting at the first `=`. -/
private def decodeEntry (seg : ByteArray) : Except EnvError (String × String) :=
  match findByte 61 seg.toList with
  | none => .error (.malformedEntry (renderEntry seg))
  | some eq =>
      let keyBytes := seg.extract 0 eq
      let valueBytes := seg.extract (eq + 1) seg.size
      match String.fromUTF8? keyBytes, String.fromUTF8? valueBytes with
      | some key, some value => .ok (key, value)
      | _, _ => .error (.malformedEntry (renderEntry seg))

/-- Parse the bytes of `/proc/self/environ` into entries in file order. A trailing
empty segment is tolerated; an entry without `=` or with non-UTF-8 bytes is a typed
`EnvError.malformedEntry`. -/
def parseEnviron (bytes : ByteArray) : Except EnvError (List (String × String)) :=
  let segs := dropTrailingEmpty (collectSegments bytes 0 0 bytes.size [])
  segs.mapM decodeEntry

/-- Read the inherited parent environment from `/proc/self/environ` (Linux only for
0.1.0). An unreadable file is a typed `EnvError.unreadable` carrying the OS error's
detail. -/
def readParent : IO (Except EnvError (List (String × String))) := do
  try
    let bytes ← IO.FS.readBinFile "/proc/self/environ"
    pure (parseEnviron bytes)
  catch e =>
    pure (.error (.unreadable (toString e)))

/-- Apply one delta pair to an environment: replace an existing key's value in place
(position preserved), or append the new key at the end. -/
private def applyPair (key value : String)
    (env : List (String × String)) : List (String × String) :=
  if env.any (fun pair => pair.1 == key) then
    env.map (fun pair => if pair.1 == key then (pair.1, value) else pair)
  else
    env ++ [(key, value)]

/-- Merge a delta over an inherited environment. The delta is applied left to right:
an existing key's value is replaced in place (position preserved); a new key is appended
at the end in caller order; the last caller pair per key wins. -/
def merge (inherited : List (String × String))
    (delta : List (String × String)) : List (String × String) :=
  delta.foldl (fun env pair => applyPair pair.1 pair.2 env) inherited

/-- Assemble the complete child environment for `Process.spawn`'s `env := some ...`: read
the parent environment, refuse with a typed `EnvError` when it cannot be read or is
malformed, and merge the env delta over it. Never produces a partial environment. -/
def childEnv (delta : List (String × String)) :
    IO (Except EnvError (Array (String × String))) := do
  match ← readParent with
  | .error err => pure (.error err)
  | .ok parent => pure (.ok (merge parent delta).toArray)
