import Lake
open Lake DSL

package «chunk-checks» where
  version := v!"0.0.0"

require «omp-rpc» from "../.."

@[default_target]
lean_exe chunk_check where
  root := `ChunkCheck
