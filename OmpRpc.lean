import OmpRpc.Value
import OmpRpc.Wire

/-!
# `OmpRpc`

The root module of the omp RPC package. It re-exports the tier-1 protocol values from
`OmpRpc.Value` and the JSONL wire codec from `OmpRpc.Wire`; the session engine arrives
after them, and the concrete implementation over a spawned `omp` child ships in its own
package under `packages/`.

This module imports only the library's own modules, so a consumer of the protocol model
takes no runtime adapter with it.
-/
