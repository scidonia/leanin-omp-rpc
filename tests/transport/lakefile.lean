import Lake
open Lake DSL

package «transport-checks» where
  version := v!"0.0.0"

require «omp-rpc» from "../.."
require «omp-transport-leanin» from "../../packages/transport-leanin"

@[default_target]
lean_exe transport_check where
  root := `TransportCheck

lean_exe fake_child where
  root := `FakeChild
