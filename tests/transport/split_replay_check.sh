#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
lake build split_replay fake_child
if ! .lake/build/bin/split_replay \
    records/p36-line-behaviour.trace \
    fixtures/canonical_stream.jsonl \
    fixtures/split_pipe_stream.jsonl \
    .lake/build/bin/fake_child; then
  echo "split-replay: FAILED (split_replay exited nonzero)" >&2
  exit 1
fi
echo "split-replay: ok"
