# sc-omp-rpc-lean

A Lean 4 library for driving omp sessions over `omp --mode rpc`: a pure model of the
protocol — the frame values, the wire codecs, and the session engine — and a concrete
implementation that spawns `omp` as a subprocess and carries the protocol over its stdio
with [LeanIn](https://github.com/scidonia/leanin).

The core package models the protocol as a pure state machine. It imports no runtime,
invokes no `IO` action in its pure modules, and opens no process. Commands, responses and
events reach it as JSON values and leave it as a typed refusal or a state transition.
Correlation by `id`, protocol negotiation, oversized-frame reassembly, and the
yield-versus-settled session lifecycle are decisions the model makes, not behaviors a
caller assembles.

The concrete implementation ships separately under `packages/`. It spawns `omp` with the
flags and environment a session needs, and carries the engine's emitted actions over the
child's stdin and stdout. Choosing it changes who owns the process, the pipes and the
clock, not what the library sends or accepts.

## Status

The repository currently holds the package skeleton. The protocol model, the transport
package, and their checks arrive with the 0.1.0 work.

## Build

```sh
nix develop "path:$PWD" -c lake build
```

## License

Apache License 2.0. Copyright 2026 Scidonia Limited. See [LICENSE](LICENSE) and
[NOTICE](NOTICE).
