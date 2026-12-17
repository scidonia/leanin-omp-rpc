import Lake
open Lake DSL

/-!
The `omp-transport-leanin` package: the LeanIn transport backends for the `omp-rpc`
protocol model — the concrete transport over a LeanIn-spawned `omp --mode rpc` child and
the scripted in-memory stream hooks. The protocol model and the pure session core stay
runtime-free; the child transport owns the process, the pipes and the clock, while the
stream hooks own only a scripted transcript and their recorded outcomes.

The `transport_leanin` library's root module is `OmpRpcTransport.LeanIn`, with every
submodule under `OmpRpcTransport/LeanIn/` included by the library's globs.
-/

package «omp-transport-leanin» where
  version := v!"0.1.0"
  description := "The LeanIn transport backends for the omp session RPC protocol package: the child-process transport and the scripted stream hooks."
  keywords := #["omp", "rpc", "sessions", "transport", "leanin"]
  license := "Apache-2.0"
  licenseFiles := #["LICENSE", "NOTICE"]
  fixedToolchain := true

require «omp-rpc» from "../.."
require leanin from git "https://github.com/scidonia/leanin"@"v0.21.0"

/-- The `transport_leanin` library. Its root module is `OmpRpcTransport.LeanIn`. -/
@[default_target]
lean_lib «transport_leanin» where
  roots := #[`OmpRpcTransport.LeanIn]
  globs := #[.one `OmpRpcTransport.LeanIn, .submodules `OmpRpcTransport.LeanIn]
  -- Match the shared library's plugin initializer symbol to the root module's
  -- initialization function (`initialize_<pkg>_<root>`), so Lake loads this
  -- library's shared image as a plugin after its LeanIn and OmpRpc dependencies.
  libName := "omp_x2dtransport_x2dleanin_OmpRpcTransport_LeanIn"
  -- LeanIn is a module-system library whose runtime initializers call native
  -- `@[extern]` declarations. These transport modules are plain (non-`module`)
  -- files so they can import the plain `OmpRpc` core modules; loading LeanIn's
  -- precompiled shared libraries while elaborating them makes those native
  -- initializers available instead of requiring the interpreter to run the
  -- extern declarations. Building this library as a shared library extends the
  -- same availability to importers such as the test checks.
  precompileLibrary := true
  precompileImports := true
