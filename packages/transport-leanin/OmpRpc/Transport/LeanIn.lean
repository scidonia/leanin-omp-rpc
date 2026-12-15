/-!
# `OmpRpc.Transport.LeanIn`

The concrete transport over a LeanIn-spawned `omp --mode rpc` child lives in this
package. The core `OmpRpc` package's import closure stays runtime-free: no module under
`OmpRpc/` imports this package or LeanIn.

The transport surface is under construction in this package, and this module currently
advertises no working route. The modules that will carry the transport are
`OmpRpc.Transport.LeanIn.Env` for parent-environment enumeration and delta merging,
`OmpRpc.Transport.LeanIn.LineBuffer` for JSONL line assembly over chunk reads, and
`OmpRpc.Transport.LeanIn.Child` for the `SessionHooks` over a LeanIn child process.
-/
