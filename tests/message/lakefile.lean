import Lake
open Lake DSL

package «message-checks» where
  version := v!"0.0.0"

require «omp-rpc» from "../.."

@[default_target]
lean_exe message_check where
  root := `MessageCheck
