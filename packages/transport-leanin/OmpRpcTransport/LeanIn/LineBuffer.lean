/-!
# JSONL line assembly

The transport assembles JSONL lines from arbitrary chunk reads itself (LeanIn ships no
line reader). `feed` appends a chunk to the retained remainder and returns every
complete line in order without its trailing newline byte, keeping the bytes after the
last newline as the new remainder. Fragmented and coalesced chunks assemble identically.
The wire framing is `\n`-terminated JSONL only (see `OmpRpc.Session`); carriage returns
are ordinary line content.

## EOF remainder policy

A nonempty remainder at end of stream is surfaced as one final line before the next read
reports EOF (lenient): `drain` returns that remainder as a single-element list, or the
empty list when nothing is retained. `drain` does not modify the buffer; the caller
discards the buffer once EOF has been reported. A malformed final line reaches the
session driver's recoverable decode-error path instead of inventing a second one.
-/

/-- The retained bytes after the last complete line seen so far. -/
structure LineBuffer where
  /-- Bytes received after the last newline, not yet terminated. -/
  remainder : ByteArray := ByteArray.empty
  deriving BEq, Inhabited

namespace LineBuffer

/-- The empty line buffer. -/
def empty : LineBuffer := {}

end LineBuffer

/-- Scan `data` from `lineStart` for newline bytes, collecting complete lines (newline
excluded, in order) and the remainder after the last newline. `fuel` is `data.size - i`,
so recursion terminates structurally. -/
private def scanLines (data : ByteArray) (lineStart i fuel : Nat)
    (revLines : List ByteArray) : List ByteArray × ByteArray :=
  match fuel with
  | 0 => (revLines.reverse, data.extract lineStart data.size)
  | fuel + 1 =>
      if i < data.size then
        if data.get! i == 10 then
          scanLines data (i + 1) (i + 1) fuel
            (data.extract lineStart i :: revLines)
        else
          scanLines data lineStart (i + 1) fuel revLines
      else
        (revLines.reverse, data.extract lineStart data.size)

/-- Feed one chunk into the buffer. Returns the complete lines in order, each without
its trailing newline byte, and the buffer holding the remainder after the last newline.
Pure and total. -/
def feed (buffer : LineBuffer) (chunk : ByteArray) : LineBuffer × List ByteArray :=
  let data := buffer.remainder ++ chunk
  let (lines, remainder) := scanLines data 0 0 data.size []
  ({ remainder := remainder }, lines)

/-- The lenient EOF remainder policy: a nonempty retained remainder is surfaced as one
final line; an empty remainder yields no line. Pure and total. -/
def drain (buffer : LineBuffer) : List ByteArray :=
  if buffer.remainder.isEmpty then [] else [buffer.remainder]
