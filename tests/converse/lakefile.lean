import Lake
open Lake DSL

package «converse-checks» where
  version := v!"0.0.0"

require «omp-rpc» from "../.."

@[default_target]
lean_exe converse_check where
  root := `ConverseCheck
