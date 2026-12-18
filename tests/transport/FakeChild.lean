import Std

/-!
# Fake `omp --mode rpc` child

A deterministic child process standing in for `omp --mode rpc` in transport behavior checks.
It speaks JSONL on stdin/stdout and uses no clock, network, or model.

## Arguments and fixture contract

The fixture path is the first argument that does not start with `-`, skipping the rendered
`--mode rpc` flag and its value as a pair; every other argument is ignored. Flags select
the end-of-file behavior, an oversized first line, and a deterministic mid-session write
failure for the transport checks:

- default (no mode flag): each line of the fixture file, with its trailing newline
  excluded, is one frame's exact bytes. The first scripted frame is written to stdout
  immediately on startup, followed by a newline and flushed. Then, for each line read from
  stdin, the next scripted frame is written to stdout with a trailing newline and flushed
  before the next stdin read. When stdin reaches end of file, the process exits 0. A single
  trailing newline at the end of the fixture file does not denote an extra empty frame; any
  unused scripted frames are ignored at EOF.
- `--hold`: the same serving behavior until stdin reaches end of file; then the process
  blocks forever with no further stdout writes and never exits (the transport's terminate
  kills it).
- `--drain-eof`: the same serving behavior until stdin reaches end of file; then every
  remaining scripted frame is written to stdout in order (each with its trailing newline
  and flushed) and the process exits 0.
- `--tail-no-newline`: the same serving behavior until stdin reaches end of file; then every
  remaining scripted frame except the last is written to stdout in order (each with its
  trailing newline and flushed), the last remaining frame is written without its trailing
  newline and flushed, and the process exits 0.
- `--oversize`: the same serving behavior as the default, but the very first stdout output is
  one deterministic oversized line — 2097152 `'a'` bytes with a trailing newline, flushed —
  before the first scripted frame and the rest of the serving behavior.
- `--close-stdin`: close the child's own stdin read end, then emit the first scripted frame
  immediately, then block forever with no further stdout writes and no exit — a deterministic
  mid-session write failure for the transport checks.
- `--split`: the same fixture-line serving as the default mode, but every emitted frame's bytes
  are written in multiple explicit stdout writes using cycling chunk sizes `1, 2, 3, 5, 8` and a
  separate write for its terminator, splitting a CRLF terminator between `\r` and `\n`, flushing
  after each write. It exercises byte-split pipe delivery without any clock, randomness, network,
  or model.

Errors are loud and exit nonzero: a missing fixture path argument, an unreadable fixture, an
empty fixture (no first frame to emit), both `--hold` and `--drain-eof` together, combining
`--split` with `--hold`, `--drain-eof`, `--tail-no-newline`, `--close-stdin`, or `--oversize`,
combining `--close-stdin` with `--hold` or `--drain-eof`, combining `--oversize` or
`--tail-no-newline` with `--hold`, `--drain-eof`, or `--close-stdin`, a failed close of the stdin
read end, or a stdin line arriving after the script has no frame left all report to stderr and
exit nonzero.
-/

/-- What happens when stdin reaches end of file. -/
private inductive EofMode where
  /-- Exit 0 leaving unused scripted frames unemitted. -/
  | normal
  /-- Block forever without writing more or exiting. -/
  | hold
  /-- Write every remaining scripted frame, then exit 0. -/
  | drainEof
  /-- Write every remaining scripted frame except the last normally, then the last without a
  trailing newline, then exit 0. -/
  | tailNoNewline
  deriving BEq

/-- The parsed command-line configuration. -/
private structure Options where
  fixture : Option String := none
  hold : Bool := false
  drainEof : Bool := false
  closeStdin : Bool := false
  oversize : Bool := false
  tailNoNewline : Bool := false
  split : Bool := false

/-- The oversized line's payload length in bytes (2 MiB of `'a'`). -/
private def oversizeLineBytes : Nat := 2097152

/-- Split fixture text into frame lines, dropping only the empty segment produced by a
single trailing newline. -/
private def fixtureLines (text : String) : List String :=
  let parts := text.splitOn "\n"
  match parts.reverse with
  | "" :: rest => rest.reverse
  | _ => parts

/-- Chunk widths cycled by `--split` emission, in bytes. -/
private def splitChunkSizes : List Nat := [1, 2, 3, 5, 8]

/-- Write `bytes` from `offset` in explicit chunks cycling through `sizes`, flushing after
each write. -/
private partial def emitChunkedBytes (stdout : IO.FS.Stream) (bytes : ByteArray)
    (offset : Nat) (sizes : List Nat) : IO Unit := do
  if offset >= bytes.size then
    pure ()
  else
    match sizes with
    | [] => emitChunkedBytes stdout bytes offset splitChunkSizes
    | size :: rest =>
        let count := min size (bytes.size - offset)
        stdout.write (bytes.extract offset (offset + count))
        stdout.flush
        emitChunkedBytes stdout bytes (offset + count) rest

/-- Emit one frame in byte-split writes: the frame body in cycling chunk lengths and the
terminator in its own write, with a CRLF terminator split between `\r` and `\n`. -/
private def emitSplitFrame (stdout : IO.FS.Stream) (frame : String) : IO Unit := do
  let bytes := String.toUTF8 frame
  if bytes.size > 0 && bytes.get! (bytes.size - 1) == 0x0D then
    emitChunkedBytes stdout (bytes.extract 0 (bytes.size - 1)) 0 splitChunkSizes
    stdout.write (ByteArray.mk #[0x0D])
    stdout.flush
    stdout.write (ByteArray.mk #[0x0A])
    stdout.flush
  else
    emitChunkedBytes stdout bytes 0 splitChunkSizes
    stdout.write (ByteArray.mk #[0x0A])
    stdout.flush

/-- Emit one frame with its trailing newline and flush stdout, either in one write or in the
`--split` byte-chunk emission form. -/
private def emitFrame (split : Bool) (stdout : IO.FS.Stream) (frame : String) : IO Unit := do
  if split then
    emitSplitFrame stdout frame
  else
    stdout.putStr (frame ++ "\n")
    stdout.flush

/-- Emit every remaining scripted frame except the last with its trailing newline and flush
after each write, then emit the last frame without its trailing newline and flush. -/
private partial def emitTail (stdout : IO.FS.Stream) : List String → IO Unit
  | [] => pure ()
  | [last] => do
      stdout.putStr last
      stdout.flush
  | frame :: rest => do
      emitFrame false stdout frame
      emitTail stdout rest

/-- Sleep forever, keeping the process alive without busy spinning until it is killed. -/
private partial def blockForever : IO Unit := do
  IO.sleep 3600000
  blockForever

/-- Close this process's own stdin read end (`close(0)`) through the native shim; `true` when
the descriptor was closed. -/
@[extern "np_fake_child_close_stdin"]
private opaque closeStdinFd : IO Bool

/-- Parse arguments: the first non-flag token is the fixture path, flags select EOF mode,
and `--mode <value>` (the rendered spawn's mode flag) is consumed as a flag-value pair.
Remaining arguments are ignored. -/
private partial def parseArgs (args : List String) (opts : Options) :
    Except String Options :=
  match args with
  | [] => .ok opts
  | "--hold" :: rest => parseArgs rest { opts with hold := true }
  | "--drain-eof" :: rest => parseArgs rest { opts with drainEof := true }
  | "--close-stdin" :: rest => parseArgs rest { opts with closeStdin := true }
  | "--oversize" :: rest => parseArgs rest { opts with oversize := true }
  | "--tail-no-newline" :: rest => parseArgs rest { opts with tailNoNewline := true }
  | "--split" :: rest => parseArgs rest { opts with split := true }
  | "--mode" :: value :: rest =>
      if value.startsWith "-" then parseArgs (value :: rest) opts
      else parseArgs rest opts
  | "--mode" :: [] => .ok opts
  | flag :: rest =>
      if flag.startsWith "-" then
        parseArgs rest opts
      else
        match opts.fixture with
        | none => parseArgs rest { opts with fixture := some flag }
        | some _ => parseArgs rest opts

/-- Read stdin line by line; emit one scripted frame per line, then apply the EOF mode. -/
private partial def serve (stdin stdout : IO.FS.Stream) (mode : EofMode)
    (split : Bool) : List String → IO Unit
  | [] => do
      let line ← stdin.getLine
      if line.isEmpty then
        match mode with
        | .normal => pure ()
        | .hold => blockForever
        | .drainEof => pure ()
        | .tailNoNewline => pure ()
      else
        throw (IO.userError
          "fake_child: stdin delivered a line with no scripted frame remaining")
  | frame :: rest => do
      let line ← stdin.getLine
      if line.isEmpty then
        match mode with
        | .normal => pure ()
        | .hold => blockForever
        | .drainEof => do
            emitFrame split stdout frame
            for remaining in rest do
              emitFrame split stdout remaining
        | .tailNoNewline => emitTail stdout (frame :: rest)
      else do
        emitFrame split stdout frame
        serve stdin stdout mode split rest

def main (args : List String) : IO UInt32 := do
  match parseArgs args {} with
  | .error err => do
      IO.eprintln s!"fake_child: {err}"
      pure 2
  | .ok opts =>
      match opts.fixture with
      | none => do
          IO.eprintln "fake_child: missing fixture path argument"
          pure 2
      | some path =>
          if opts.split && (opts.hold || opts.drainEof || opts.tailNoNewline ||
              opts.closeStdin || opts.oversize) then do
            IO.eprintln
              "fake_child: --split cannot be combined with --hold, --drain-eof, --tail-no-newline, --close-stdin, or --oversize"
            pure 2
          else if opts.hold && opts.drainEof then do
            IO.eprintln "fake_child: --hold and --drain-eof cannot be combined"
            pure 2
          else if opts.closeStdin && (opts.hold || opts.drainEof) then do
            IO.eprintln "fake_child: --close-stdin cannot be combined with --hold or --drain-eof"
            pure 2
          else if opts.oversize && (opts.hold || opts.drainEof || opts.closeStdin) then do
            IO.eprintln
              "fake_child: --oversize cannot be combined with --hold, --drain-eof, or --close-stdin"
            pure 2
          else if opts.tailNoNewline && (opts.hold || opts.drainEof || opts.closeStdin) then do
            IO.eprintln
              "fake_child: --tail-no-newline cannot be combined with --hold, --drain-eof, or --close-stdin"
            pure 2
          else do
            let mode : EofMode :=
              if opts.hold then .hold
              else if opts.drainEof then .drainEof
              else if opts.tailNoNewline then .tailNoNewline
              else .normal
            let text ← IO.FS.readFile path
            match fixtureLines text with
            | [] => do
                IO.eprintln s!"fake_child: fixture '{path}' has no frames"
                pure 2
            | first :: rest => do
                let stdout ← IO.getStdout
                if opts.closeStdin then do
                  if ← closeStdinFd then do
                    emitFrame false stdout first
                    blockForever
                    pure 0
                  else do
                    IO.eprintln "fake_child: failed to close its own stdin read end"
                    pure 2
                else do
                  if opts.oversize then
                    emitFrame false stdout (String.mk (List.replicate oversizeLineBytes 'a'))
                  emitFrame opts.split stdout first
                  let stdin ← IO.getStdin
                  serve stdin stdout mode opts.split rest
                  pure 0
