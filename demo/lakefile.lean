import Lake
open Lake DSL

/-!
The `omp-rpc-demo` package: a self-contained runnable demo that drives a live `omp` session
through the `OmpRpc` library and the LeanIn child transport. It spawns one `omp` child,
keeps one long-lived session, and asks questions in sequence, printing each answer as it
arrives.

Running the executable drives a live model, so this package is deliberately not a gate
member: it lives outside `tests/` and outside the repository's default build target. Its
build is checked; its execution is not.
-/

package «omp-rpc-demo» where
  version := v!"0.0.0"

require «omp-rpc» from ".."
require «omp-transport-leanin» from "../packages/transport-leanin"

/-- The demo executable: one child, one long-lived session, prompts in sequence. -/
@[default_target]
lean_exe session_demo where
  root := `SessionDemo

/-- The stdio REPL demo: questions from the program's own stdio, one live session. -/
@[default_target]
lean_exe repl where
  root := `Repl
