import Lake
open Lake DSL

package «wire-checks» where
  version := v!"0.0.0"

require «omp-rpc» from "../.."

@[default_target]
lean_exe wire_check where
  root := `WireCheck
