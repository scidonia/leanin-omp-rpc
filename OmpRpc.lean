import OmpRpc.Value
import OmpRpc.Message
import OmpRpc.Wire
import OmpRpc.Chunk
import OmpRpc.Spawn
import OmpRpc.Engine
import OmpRpc.Session

/-!
# `OmpRpc`

The root module of the omp RPC package. It re-exports the full library surface:
tier-1 protocol values from `OmpRpc.Value`; tier-2 conversation content, typed message
attachments, message roles, streaming events, and the pure delta reassembler from
`OmpRpc.Message`; the JSONL wire codec from `OmpRpc.Wire`; the v2 chunk reassembler
from `OmpRpc.Chunk`; the spawn-options model, spawn plans and the RPC-mode refusal utility from
`OmpRpc.Spawn`; the pure session
engine from `OmpRpc.Engine`; and the session lifecycle driver from `OmpRpc.Session`.

The protocol model (`OmpRpc.Value`, `OmpRpc.Message`, `OmpRpc.Wire`, `OmpRpc.Chunk`,
`OmpRpc.Spawn`, `OmpRpc.Engine`) and `OmpRpc.Session`'s pure core are runtime-free. The
`OmpRpc.Session` driver machines depend on LeanIn's compiled-machine layer
(`async def`/`raises`) over an injected hook interface; the concrete process, pipes, and
clock over a spawned `omp` child stay in their own package under `packages/`.
-/
