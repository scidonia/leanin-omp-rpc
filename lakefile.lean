import Lake
open Lake DSL

/-!
The `omp-rpc` package: a runtime-free model of the omp session RPC protocol for Lean 4.

The `OmpRpc` library is the only default target. Its root module `OmpRpc` imports nothing
today, so a plain `lake build` compiles the library and nothing else. The protocol values,
wire codecs and engine arrive under `OmpRpc/` with the model work, and the submodule glob
picks each module up as it lands. The concrete implementation ships as separate Lake
packages under `packages/`, so this package's import closure stays free of any runtime.

Lake's `.submodules` glob requires `OmpRpc/` to exist, and an empty directory cannot be
committed, so the library declares only its root module until the first module under
`OmpRpc/` lands; that change adds the glob alongside it.
-/

package «omp-rpc» where
  version := v!"0.1.0"
  description := "A runtime-free model of the omp session RPC protocol for Lean 4."
  keywords := #["omp", "rpc", "sessions"]
  license := "Apache-2.0"
  licenseFiles := #["LICENSE", "NOTICE"]
  fixedToolchain := true

/-- The `OmpRpc` library. Its root module is `OmpRpc`; the submodule glob joins it when the
first module under `OmpRpc/` lands, and test modules stay out of this target. -/
@[default_target]
lean_lib OmpRpc where
  globs := #[.one `OmpRpc]
