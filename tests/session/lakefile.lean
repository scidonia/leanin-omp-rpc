import Lake
open Lake DSL

package «session-checks» where
  version := v!"0.0.0"

require «omp-rpc» from "../.."

@[default_target]
lean_exe session_check where
  root := `SessionCheck
