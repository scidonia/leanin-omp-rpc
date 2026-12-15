import Lake
open Lake DSL

/-!
The `omp-transport-leanin` package: the concrete transport over a LeanIn-spawned
`omp --mode rpc` child for the `omp-rpc` protocol model. The core model stays runtime-free;
this package owns the process, the pipes and the clock.

The `transport_leanin` library's root module is `OmpRpc.Transport.LeanIn`. Until the
submodules under `OmpRpc/Transport/LeanIn/` exist, the library declares that root alone.
-/

package «omp-transport-leanin» where
  version := v!"0.1.0"
  description := "The LeanIn transport for the omp session RPC protocol package."
  keywords := #["omp", "rpc", "sessions", "transport", "leanin"]
  license := "Apache-2.0"
  licenseFiles := #["LICENSE", "NOTICE"]
  fixedToolchain := true

require «omp-rpc» from "../.."
require leanin from git "https://github.com/scidonia/leanin"@"v0.14.0"

/-- The `transport_leanin` library. Its root module is `OmpRpc.Transport.LeanIn`. -/
@[default_target]
lean_lib «transport_leanin» where
  roots := #[`OmpRpc.Transport.LeanIn]
