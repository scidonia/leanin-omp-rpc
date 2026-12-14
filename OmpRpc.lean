import OmpRpc.Value

/-!
# `OmpRpc`

The root module of the omp RPC package. It re-exports the tier-1 protocol values from
`OmpRpc.Value`; the wire codecs arrive with the model work, the session engine after
them, and the concrete implementation over a spawned `omp` child ships in its own package
under `packages/`.

This module imports only the library's own modules, so a consumer that needs only the
protocol types takes no codec, engine, or runtime adapter with them.
-/
