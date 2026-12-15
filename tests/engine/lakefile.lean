import Lake
open Lake DSL

package «engine-checks» where
  version := v!"0.0.0"

require «omp-rpc» from "../.."

@[default_target]
lean_exe engine_check where
  root := `EngineCheck
