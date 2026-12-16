import Std

/-!
# Fake sandbox wrapper

A deterministic stand-in for a sandbox launcher wrapping the fake `omp` child in transport
behavior checks. It records the exact argument vector and environment it received, then
replaces itself with the child program using the remaining arguments.

## Arguments and record contract

The first argument is the child executable path; every remaining argument is passed to the
child untouched. The environment variable `OMP_RPC_TXCHECK_RECORD` names a path prefix under
which the wrapper records:

- `<prefix>.argv`: the verbatim bytes of `/proc/self/cmdline`, the exact argument vector
  the process received, program position included;
- `<prefix>.env`: the verbatim bytes of `/proc/self/environ`, the exact environment the
  process received.

Recording happens before the exec, so the record is complete by the time the child serves
its frames. The child inherits the wrapper's environment and standard descriptors, with the
child executable path as its own program position.

Errors are loud and exit nonzero: a missing child path argument, a missing
`OMP_RPC_TXCHECK_RECORD` variable, an unreadable proc file, a failed record write, or a
failed exec report to stderr and exit 2.
-/

/-- Replace this process with `path` and arguments `argv`, inheriting the environment and
standard descriptors. Returns the exec error number on failure; never returns on success. -/
@[extern "np_fake_wrapper_exec"]
private opaque execChild (path : String) (argv : Array String) : IO UInt32

private def fail (message : String) : IO UInt32 := do
  IO.eprintln s!"fake_wrapper: {message}"
  pure 2

def main (args : List String) : IO UInt32 := do
  match args with
  | child :: childArgs =>
      match ← IO.getEnv "OMP_RPC_TXCHECK_RECORD" with
      | none => fail "missing OMP_RPC_TXCHECK_RECORD environment variable"
      | some recordBase =>
          let recorded ←
            try
              let cmdline ← IO.FS.readBinFile "/proc/self/cmdline"
              let environ ← IO.FS.readBinFile "/proc/self/environ"
              IO.FS.writeBinFile s!"{recordBase}.argv" cmdline
              IO.FS.writeBinFile s!"{recordBase}.env" environ
              pure (Except.ok ())
            catch e =>
              pure (.error (toString e))
          match recorded with
          | .error detail =>
              fail s!"cannot record argv/environment: {detail}"
          | .ok () =>
              let status ← execChild child (child :: childArgs).toArray
              fail s!"exec of '{child}' failed (errno {status})"
  | [] => fail "missing child program argument"
