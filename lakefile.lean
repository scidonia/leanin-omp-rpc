import Lake
open Lake DSL

/-!
The `omp-rpc` package: a runtime-free model of the omp session RPC protocol for Lean 4.

The `OmpRpc` library is the only default target. Its root module `OmpRpc` re-exports the
modules under `OmpRpc/`: tier-1 protocol values (`OmpRpc.Value`), tier-2 conversation
content (`OmpRpc.Message`), the JSONL wire codec (`OmpRpc.Wire`), the v2 chunk reassembler
(`OmpRpc.Chunk`), the spawn-options model (`OmpRpc.Spawn`), the pure session engine
(`OmpRpc.Engine`), and the session lifecycle driver (`OmpRpc.Session`). The submodule
glob picks up every module under `OmpRpc/`. The concrete implementation ships as
separate Lake packages under `packages/`, so this package's import closure stays free of
any runtime.

The library selects the root module with `.one` and joins the modules under `OmpRpc/`
with `.submodules`, so `OmpRpc.lean` and its submodules build with the default target.
-/

package «omp-rpc» where
  version := v!"0.1.0"
  description := "A runtime-free model of the omp session RPC protocol for Lean 4."
  keywords := #["omp", "rpc", "sessions"]
  license := "Apache-2.0"
  licenseFiles := #["LICENSE", "NOTICE"]
  fixedToolchain := true

require leanin from git "https://github.com/scidonia/leanin"@"v0.18.0"

/-- The `OmpRpc` library. Its root module `OmpRpc` is selected with `.one` and the
submodules under `OmpRpc/` with `.submodules`; test modules stay out of this target. -/
@[default_target]
lean_lib OmpRpc where
  globs := #[.one `OmpRpc, .submodules `OmpRpc]
  precompileLibrary := true
  precompileImports := true
