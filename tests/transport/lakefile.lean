import Lake
open System Lake DSL

package «transport-checks» where
  version := v!"0.0.0"

require «omp-rpc» from "../.."
require «omp-transport-leanin» from "../../packages/transport-leanin"

/-- The fake child's stdin-close shim: `close_stdin.c` compiled and archived by Lake so that the
`--close-stdin` mode closes its own stdin read end through a native `close(0)`. Lake links the
package's extern archives into the executables built here. -/
extern_lib fake_child_shim pkg := do
  let srcJob ← inputFile (pkg.dir / "close_stdin.c") true
  let oJob ← buildO (pkg.buildDir / "close_stdin.o") srcJob
    #["-fPIC", s!"-I{← getLeanIncludeDir}"] #["-O2"]
  buildStaticLib (pkg.buildDir / "lib" / nameToStaticLib "fake_child_shim") #[oJob]

@[default_target]
lean_exe transport_check where
  root := `TransportCheck

lean_exe fake_child where
  root := `FakeChild
