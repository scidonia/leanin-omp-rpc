import Lake
open Lake DSL

package «session-checks» where
  version := v!"0.0.0"

require «omp-rpc» from "../.."
require leanin from git "https://github.com/scidonia/leanin"@"v0.18.0"

@[default_target]
lean_exe session_check where
  root := `SessionCheck
