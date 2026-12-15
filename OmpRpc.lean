import OmpRpc.Value
import OmpRpc.Message
import OmpRpc.Wire
import OmpRpc.Chunk
import OmpRpc.Spawn
import OmpRpc.Engine
import OmpRpc.Session
import OmpRpc.Converse

/-!
# `OmpRpc`

The root module of the omp RPC package. It re-exports the full library surface:
tier-1 protocol values from `OmpRpc.Value`; tier-2 conversation content, typed message
attachments, message roles, streaming events, and the pure delta reassembler from
`OmpRpc.Message`; the JSONL wire codec from `OmpRpc.Wire`; the v2 chunk reassembler
from `OmpRpc.Chunk`; the spawn-options model from `OmpRpc.Spawn`; the pure session
engine from `OmpRpc.Engine`; the session lifecycle driver from `OmpRpc.Session`; and the
async long-lived session driver core from `OmpRpc.Converse`.

This module imports only the library's own modules, so a consumer of the protocol model
takes no runtime adapter with it. The concrete implementation over a spawned `omp` child
ships in its own package under `packages/`.
-/
