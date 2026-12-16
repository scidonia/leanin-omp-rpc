import Lake
open Lake DSL

package «spawn-checks» where
  version := v!"0.0.0"

require «omp-rpc» from "../.."

@[default_target]
lean_exe spawn_check where
  root := `SpawnCheck

lean_exe spawn_plan_check where
  root := `SpawnPlanRefusalCheck
