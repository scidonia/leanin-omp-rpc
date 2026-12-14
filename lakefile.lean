import Lake
open Lake DSL

/-!
The `omp-rpc` package: a runtime-free model of the omp session RPC protocol for Lean 4.

The `OmpRpc` library is the only default target. Its root module `OmpRpc` re-exports the
modules under `OmpRpc/`: the tier-1 protocol values live in `OmpRpc.Value`, and the wire
codecs and engine arrive with the model work. The submodule glob picks each module up as
it lands. The concrete implementation ships as separate Lake packages under `packages/`,
so this package's import closure stays free of any runtime.

The library uses the `.submodules` glob now that the first module under `OmpRpc/` has
landed.
-/

package «omp-rpc» where
  version := v!"0.1.0"
  description := "A runtime-free model of the omp session RPC protocol for Lean 4."
  keywords := #["omp", "rpc", "sessions"]
  license := "Apache-2.0"
  licenseFiles := #["LICENSE", "NOTICE"]
  fixedToolchain := true

/-- The `OmpRpc` library. Its root module is `OmpRpc`; the submodule glob joins the modules
under `OmpRpc/`, and test modules stay out of this target. -/
@[default_target]
lean_lib OmpRpc where
  globs := #[.submodules `OmpRpc]
