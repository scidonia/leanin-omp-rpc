import OmpRpcTransport.LeanIn.Env
import OmpRpcTransport.LeanIn.LineBuffer

/-!
# `OmpRpcTransport.LeanIn`

The concrete transport over a LeanIn-spawned `omp --mode rpc` child lives in this
package. The core `OmpRpc` package's import closure stays runtime-free: no module under
`OmpRpc/` imports this package or LeanIn. The transport package uses its own top-level
module namespace `OmpRpcTransport` so that its build tree does not share the `OmpRpc`
module root with the core package.

Implemented modules: `OmpRpcTransport.LeanIn.Env` for parent-environment enumeration,
delta merging, and child environment assembly (Linux only for 0.1.0), and
`OmpRpcTransport.LeanIn.LineBuffer` for JSONL line assembly over chunk reads with the
lenient EOF remainder policy. `OmpRpcTransport.LeanIn.Child`, the `SessionHooks` over a
LeanIn child process, is not implemented yet.
-/
