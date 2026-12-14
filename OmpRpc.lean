/-!
# `OmpRpc`

The root module of the omp RPC package. It defines no values yet: the protocol values and
wire codecs arrive with the model work, the session engine after them, and the concrete
implementation over a spawned `omp` child ships in its own package under `packages/`.

This module imports nothing, so a consumer that needs only the protocol types takes no
codec, engine, or runtime adapter with them.
-/
