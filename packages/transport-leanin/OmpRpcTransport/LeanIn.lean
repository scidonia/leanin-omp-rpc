import OmpRpcTransport.LeanIn.Env
import OmpRpcTransport.LeanIn.Child

/-!
# `OmpRpcTransport.LeanIn`

The concrete transport over a LeanIn-spawned `omp --mode rpc` child lives in this
package. The core `OmpRpc` package's import closure stays runtime-free: no module under
`OmpRpc/` imports this package or LeanIn. The transport package uses its own top-level
module namespace `OmpRpcTransport` so that its build tree does not share the `OmpRpc`
module root with the core package.

Implemented modules: `OmpRpcTransport.LeanIn.Env` for parent-environment enumeration,
delta merging, and child environment assembly (Linux only for 0.1.0); and
`OmpRpcTransport.LeanIn.Child` for the real `SessionHooks` over a LeanIn child process
(`makeHooks`) and the top-level session runner
(`runSession : SpawnOptions → SessionRunConfig → IO (Except SessionError SessionDriverState)`),
which drives `Session.handshake`, `Session.send`, `Session.pump`, and `Session.teardown` in
one LeanIn `EAsync IO.Error` program on a single-worker executor. The child's stdout JSONL
is read through leanin's `LeanIn.Net.BufReader.readLine`, which owns JSONL line assembly and
suffix retention under the transport's per-line byte cap: a `\r\n` break is delivered
without the `\r` (leanin strips at most one `\r` immediately before `\n`), while every bare
`\r` is preserved, mid-line and at end of stream.
-/
