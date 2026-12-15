import OmpRpcTransport.LeanIn

/-! Executed behavior checks for the `OmpRpcTransport.LeanIn.Env` and
`OmpRpcTransport.LeanIn.LineBuffer` surfaces: environment merging, parent-environment
parsing, child-environment assembly over the real parent environment, and JSONL line
assembly. Every scenario drives a public entry point with inline byte literals and exits
nonzero on any mismatch. No child process, network, model, or clock is used; the only IO
is TX4's read of `/proc/self/environ` and diagnostic printing. -/

private def utf8 (s : String) : ByteArray := String.toUTF8 s

private def bytesStr (bytes : ByteArray) : String :=
  match String.fromUTF8? bytes with
  | some text => reprStr text
  | none => s!"<{bytes.size} bytes: {reprStr bytes.toList}>"

private def lineListStr (lines : List ByteArray) : String :=
  "[" ++ String.intercalate ", " (lines.map bytesStr) ++ "]"

private def envListStr (entries : List (String × String)) : String :=
  reprStr entries

private def exceptEnvStr (result : Except EnvError (List (String × String))) : String :=
  match result with
  | .ok entries => s!"ok({envListStr entries})"
  | .error err => s!"error({reprStr err})"

private def exceptArrayStr (result : Except EnvError (Array (String × String))) : String :=
  match result with
  | .ok entries => s!"ok({reprStr entries.toList})"
  | .error err => s!"error({reprStr err})"

private structure Assertion where
  label : String
  ok : Bool
  detail : String

private def checkEq [BEq α] (label : String) (actual expected : α)
    (render : α → String) : Assertion :=
  { label := label
    ok := actual == expected
    detail := s!"actual={render actual} expected={render expected}" }

private def checkBool (label : String) (ok : Bool) (detail : String) : Assertion :=
  { label := label, ok := ok, detail := detail }

private def checkExcept [BEq ε] [BEq α] (label : String)
    (actual expected : Except ε α) (render : Except ε α → String) : Assertion :=
  let equal :=
    match actual, expected with
    | .ok a, .ok b => a == b
    | .error a, .error b => a == b
    | _, _ => false
  { label := label
    ok := equal
    detail := s!"actual={render actual} expected={render expected}" }

private def report (id : String) (assertions : List Assertion) : IO Nat := do
  let failed := assertions.filter (fun a => !a.ok)
  if failed.isEmpty then
    IO.println s!"PASS {id}"
    pure 0
  else
    for a in failed do
      IO.println s!"FAIL {id} {a.label}: {a.detail}"
    pure failed.length

private def runTX1 : IO Nat := do
  let inherited : List (String × String) := [("A", "1"), ("B", "2"), ("C", "3")]
  let delta : List (String × String) := [("B", "9"), ("D", "4"), ("B", "7")]
  let expected : List (String × String) := [("A", "1"), ("B", "7"), ("C", "3"), ("D", "4")]
  let assertions : List Assertion :=
    [ checkEq "merge updates in place, last wins, appends" (merge inherited delta)
        expected envListStr,
      checkEq "empty delta leaves inherited unchanged" (merge inherited []) inherited
        envListStr,
      checkEq "empty inherited with duplicate delta" (merge [] [("B", "9"), ("B", "7")])
        ([("B", "7")] : List (String × String)) envListStr ]
  report "TX1" assertions

private def runTX2 : IO Nat := do
  let okCase (label input : String) (expected : List (String × String)) : Assertion :=
    checkExcept label (parseEnviron (utf8 input)) (.ok expected) exceptEnvStr
  let errCase (label input expected : String) : Assertion :=
    checkExcept label (parseEnviron (utf8 input)) (.error (.malformedEntry expected))
      exceptEnvStr
  let nonUtf8 : ByteArray := ByteArray.mk #[65, 61, 255]
  let nonUtf8Assertion : Assertion :=
    match parseEnviron nonUtf8 with
    | .error (.malformedEntry detail) =>
        checkBool "non-UTF-8 entry refused with nonempty detail" (detail != "")
          s!"detail={reprStr detail}"
    | other =>
        checkBool "non-UTF-8 entry refused with nonempty detail" false
          s!"got {exceptEnvStr other}"
  let assertions : List Assertion :=
    [ okCase "trailing NUL tolerated, file order" "A=1\u0000B=2\u0000"
        [("A", "1"), ("B", "2")],
      okCase "final segment without trailing NUL" "A=1\u0000B=2"
        [("A", "1"), ("B", "2")],
      okCase "empty input has no entries" "" [],
      okCase "split at first =" "A=b=c\u0000" [("A", "b=c")],
      okCase "file order preserved, not sorted" "B=2\u0000A=1\u0000"
        [("B", "2"), ("A", "1")],
      errCase "entry without = refused" "FOO\u0000" "FOO",
      errCase "interior empty segment refused" "A=1\u0000\u0000B=2\u0000" "",
      errCase "single NUL refused" "\u0000" "",
      nonUtf8Assertion ]
  report "TX2" assertions

private def runTX3 : IO Nat := do
  let empty := LineBuffer.empty
  let (fragBuf1, fragLines1) := feed empty (utf8 "line")
  let (fragBuf2, fragLines2) := feed fragBuf1 (utf8 "\n")
  let (coalBuf, coalLines) := feed empty (utf8 "a\nbb\nccc\n")
  let (splitBuf1, splitLines1) := feed empty (utf8 "a\nb")
  let (splitBuf2, splitLines2) := feed splitBuf1 (utf8 "c\nd\n")
  let (retBuf1, retLines1) := feed empty (utf8 "x")
  let (retBuf2, retLines2) := feed retBuf1 (utf8 "y")
  let (emptyChunkBuf, emptyChunkLines) := feed retBuf2 (utf8 "")
  let (_blankBuf, blankLines) := feed empty (utf8 "a\n\nb\n")
  let (_crBuf, crLines) := feed empty (utf8 "a\r\nb\n")
  let drained : List ByteArray := drain ({ remainder := utf8 "abc" } : LineBuffer)
  let drainedEmpty : List ByteArray := drain LineBuffer.empty
  let assertions : List Assertion :=
    [ checkEq "fragmented step1 no lines" fragLines1 ([] : List ByteArray) lineListStr,
      checkEq "fragmented step1 remainder retained" fragBuf1.remainder (utf8 "line")
        bytesStr,
      checkEq "fragmented step2 line returned" fragLines2 [utf8 "line"] lineListStr,
      checkEq "fragmented step2 remainder empty" fragBuf2.remainder ByteArray.empty
        bytesStr,
      checkEq "coalesced lines in order" coalLines [utf8 "a", utf8 "bb", utf8 "ccc"]
        lineListStr,
      checkEq "coalesced remainder empty" coalBuf.remainder ByteArray.empty bytesStr,
      checkEq "split mid-line first line" splitLines1 [utf8 "a"] lineListStr,
      checkEq "split mid-line first remainder" splitBuf1.remainder (utf8 "b") bytesStr,
      checkEq "split mid-line reassembled lines" splitLines2 [utf8 "bc", utf8 "d"]
        lineListStr,
      checkEq "split mid-line final remainder empty" splitBuf2.remainder ByteArray.empty
        bytesStr,
      checkEq "remainder retained step1 no lines" retLines1 ([] : List ByteArray)
        lineListStr,
      checkEq "remainder retained step1 bytes" retBuf1.remainder (utf8 "x") bytesStr,
      checkEq "remainder retained step2 no lines" retLines2 ([] : List ByteArray)
        lineListStr,
      checkEq "remainder retained step2 bytes" retBuf2.remainder (utf8 "xy") bytesStr,
      checkEq "empty chunk no lines" emptyChunkLines ([] : List ByteArray) lineListStr,
      checkEq "empty chunk buffer unchanged" emptyChunkBuf retBuf2
        (fun b => bytesStr b.remainder),
      checkEq "empty lines are lines" blankLines [utf8 "a", utf8 "", utf8 "b"]
        lineListStr,
      checkEq "CR is content" crLines [utf8 "a\r", utf8 "b"] lineListStr,
      checkEq "drain nonempty remainder" drained [utf8 "abc"] lineListStr,
      checkEq "drain empty remainder" drainedEmpty ([] : List ByteArray) lineListStr ]
  report "TX3" assertions

private def runTX4 : IO Nat := do
  let delta : List (String × String) := [("OMP_RPC_TXCHECK_XYZ", "1")]
  let rendered : RenderedSpawn := { argv := ["omp", "--mode", "rpc"], env := delta }
  let parentBytes ← IO.FS.readBinFile "/proc/self/environ"
  let expected : Except EnvError (Array (String × String)) :=
    match parseEnviron parentBytes with
    | .ok parent => .ok (merge parent delta).toArray
    | .error err => .error err
  let actual ← childEnv rendered
  let assertion : Assertion :=
    checkExcept "childEnv over real parent environment" actual expected exceptArrayStr
  report "TX4" [assertion]

private def run : IO UInt32 := do
  let mut failures := 0
  failures := failures + (← runTX1)
  failures := failures + (← runTX2)
  failures := failures + (← runTX3)
  failures := failures + (← runTX4)
  if failures == 0 then
    IO.println "transport checks: all passed"
    pure 0
  else
    IO.println s!"transport checks: {failures} failure(s)"
    pure 1

def main : IO UInt32 := run
