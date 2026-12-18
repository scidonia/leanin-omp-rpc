import Lake
open System Lake DSL

package «transport-checks» where
  version := v!"0.0.0"

require «omp-rpc» from "../.."
require «omp-transport-leanin» from "../../packages/transport-leanin"

/-- The fixture executables' native shims, compiled and archived by Lake so that the package's
executables here link them: `close_stdin.c` lets the fake child's `--close-stdin` mode close its
own stdin read end through a native `close(0)`, and `wrapper_exec.c` lets the fake wrapper
replace itself with its child program through `execve`. -/
extern_lib fixture_shims pkg := do
  let closeSrc ← inputFile (pkg.dir / "close_stdin.c") true
  let closeJob ← buildO (pkg.buildDir / "close_stdin.o") closeSrc
    #["-fPIC", s!"-I{← getLeanIncludeDir}"] #["-O2"]
  let execSrc ← inputFile (pkg.dir / "wrapper_exec.c") true
  let execJob ← buildO (pkg.buildDir / "wrapper_exec.o") execSrc
    #["-fPIC", s!"-I{← getLeanIncludeDir}"] #["-O2"]
  buildStaticLib (pkg.buildDir / "lib" / nameToStaticLib "fixture_shims") #[closeJob, execJob]

@[default_target]
lean_exe transport_check where
  root := `TransportCheck

lean_exe fake_child where
  root := `FakeChild

lean_exe fake_wrapper where
  root := `FakeWrapper

lean_exe transport_trace where
  root := `TraceDriver

lean_exe transport_race_trace where
  root := `RaceTraceDriver

lean_exe hook_trace where
  root := `HookTraceDriver

lean_exe split_trace where
  root := `SplitTraceDriver

lean_exe split_replay where
  root := `SplitReplayDriver
