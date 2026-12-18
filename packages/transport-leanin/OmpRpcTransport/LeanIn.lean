import OmpRpcTransport.LeanIn.Env
import OmpRpcTransport.LeanIn.Child
import OmpRpcTransport.LeanIn.Stream
import OmpRpcTransport.LeanIn.Runner

/-!
# `OmpRpcTransport.LeanIn`

The transport backends for the `OmpRpc` protocol model live in this package: the concrete
transport over a LeanIn-spawned `omp --mode rpc` child, and the scripted in-memory stream
hooks. The core `OmpRpc` package's protocol model and `OmpRpc.Session`'s pure core are
runtime-free; its session driver machines depend on LeanIn's compiled-machine layer
(`async def`/`raises`), while the process, pipes, and clock stay in the child transport.
No module under `OmpRpc/` imports this package. The transport package uses its own
top-level module namespace `OmpRpcTransport` so that its build tree does not share the
`OmpRpc` module root with the core package.

Implemented modules: `OmpRpcTransport.LeanIn.Env` for parent-environment enumeration,
delta merging, and child environment assembly (Linux only for 0.1.0);
`OmpRpcTransport.LeanIn.Child` for the real `HookInterface` machine-typed entries over a
LeanIn child process (`makeHooks (push) (plan : SpawnPlan)`) and the top-level session runner
(`runSession (config : SessionRunConfig) : IO (Except SessionError SessionDriverState)`),
which spawns the child from `config.spawn` (a `SpawnPlan`: `.omp` renders its `SpawnOptions`
with `OmpRpc.Spawn.render`, `.custom` passes its argv and env delta verbatim) and drives
`Session.handshake`, `Session.send`, `Session.pump`, and `Session.teardown` in
one LeanIn `EAsync IO.Error` program on a single-worker executor; and
`OmpRpcTransport.LeanIn.Stream` for `makeStreamHooks`, the `HookInterface` over a scripted
in-memory bidirectional stream (no process, executor, or live clock) with a recorded write
log and lifecycle events; like the child transport, its hook yields raw byte chunks and
`OmpRpc.Session` owns line framing, the per-line byte cap, suffix retention, and the
lenient end-of-stream remainder. `OmpRpcTransport.LeanIn.Runner` is the shared
executable scaffold: `runExecutable (plan : SpawnPlan) (drive : HookInterface →
(LeanIn.Task.Item → BaseIO Unit) → LeanIn.Task.EAsync SessionError UInt32) : IO UInt32`
builds the hooks with `makeHooks`, creates the single-worker executor and shared push route,
runs `drive` on the carrier loop with a terminate finalizer awaiting `ops.terminate` on
every exit path (a terminate failure surfaces as an outer `IO.Error` that wins over the body
result), reports a typed `SessionError` or outer `IO.Error` to stderr with exit status 1,
and otherwise returns the exit code `drive` produced unchanged. The child's stdout
JSONL bytes are read as bounded raw chunks from the connected stream, and `OmpRpc.Session`
owns JSONL line assembly, suffix retention and the per-line byte cap: a terminating `\n`
and at most one immediately preceding `\r` are stripped (so a `\r\n` break is delivered
without the `\r`), every bare `\r` is preserved mid-line, and an unterminated
end-of-stream remainder is delivered byte-for-byte.
-/
